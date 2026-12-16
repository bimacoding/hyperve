test_dependent_volumes() {
    ensure_import_testimage

    # shellcheck disable=2039,3043
    local storage_pool storage_volume
    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    storage_volume="${storage_pool}-vol1"
    storage_volume2="${storage_pool}-vol2"

    hyperve init testimage c1
    hyperve storage volume create "${storage_pool}" "${storage_volume}"

    # Verify that setting a disk as dependent also marks the volume as dependent
    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 vol1 /mnt/disk
    hyperve config device set c1 vol1 dependent=true
    hyperve storage volume get "${storage_pool}" "${storage_volume}" dependent | grep -Fx 'true'

    # Verify that removing the dependent flag from a disk also unmarks the volume as dependent
    hyperve config device unset c1 vol1 dependent
    ! hyperve storage volume get "${storage_pool}" "${storage_volume}" dependent | grep . || false
    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1

    # Attaching a volume with snapshots as dependent is not allowed
    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}" snap0
    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 vol1 /mnt/disk
    ! hyperve config device set c1 vol1 dependent=true || false
    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1
    hyperve storage volume snapshot rm "${storage_pool}" "${storage_volume}" snap0

    # Create a blank snapshot on the volume if the instance already has a snapshot
    hyperve snapshot create c1 snap-test --expiry 1d
    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 vol1 /mnt/disk
    hyperve config device set c1 vol1 dependent=true
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 1')" = "true" ]
    snap_name=$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq -r '.[0].name')
    [ "${snap_name}" = "${storage_volume}/snap-test" ]

    # The instance snapshot expiry isn't copied onto the volume snapshot
    hyperve query "/1.0/storage-pools/${storage_pool}/volumes/custom/${storage_volume}/snapshots/snap-test" | jq -r .expires_at | grep -q '^0001-01-01'

    # Creating snapshots on an instance creates snapshots on dependent volumes
    hyperve snapshot create c1 snap-test2
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 2')" = "true" ]
    snap_name=$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq -r '.[1].name')
    [ "${snap_name}" = "${storage_volume}/snap-test2" ]

    # Creating snapshots on a dependent volume is not allowed
    ! hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}" || false

    # Deleting snapshots on a dependent volume is not allowed
    ! hyperve storage volume snapshot delete "${storage_pool}" "${storage_volume}" snap-test2 || false

    # Renaming snapshots on a dependent volume is not allowed
    ! hyperve storage volume snapshot rename "${storage_pool}" "${storage_volume}" snap-test2 snap-test3 || false

    # Renaming an instance snapshot renames the volume snapshot
    hyperve snapshot rename c1 snap-test2 snap-test3
    snap_name=$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq -r '.[1].name')
    [ "${snap_name}" = "${storage_volume}/snap-test3" ]
    hyperve snapshot rename c1 snap-test3 snap-test2

    vol_id="(SELECT id FROM storage_volumes WHERE name='${storage_volume}' AND type=2)"

    # Expired dependent volume snapshots are left for their instance snapshot to remove
    hyperve admin sql global "UPDATE storage_volumes_snapshots SET expiry_date='$(date --rfc-3339=seconds -u -d "1 hour ago")' WHERE name='snap-test2' AND storage_volume_id=${vol_id}" | grep -qxF "Rows affected: 1"
    sleep 75
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap-test2

    # A missing dependent volume snapshot doesn't block deleting the instance snapshot
    hyperve admin sql global "UPDATE storage_volumes_config SET value='false' WHERE key='dependent' AND storage_volume_id=${vol_id}" | grep -qxF "Rows affected: 1"
    hyperve storage volume snapshot delete "${storage_pool}" "${storage_volume}" snap-test2
    hyperve admin sql global "UPDATE storage_volumes_config SET value='true' WHERE key='dependent' AND storage_volume_id=${vol_id}" | grep -qxF "Rows affected: 1"
    hyperve snapshot delete c1 snap-test2
    hyperve snapshot create c1 snap-test2

    # Deleting an instance snapshot deletes the volume snapshot
    hyperve snapshot delete c1 snap-test2
    hyperve snapshot delete c1 snap-test
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 0')" = "true" ]

    # Attaching a dependent volume to another instance is not allowed
    hyperve init testimage c2
    ! hyperve storage volume attach "${storage_pool}" "${storage_volume}" c2 vol1 /mnt/disk || false

    # Disallow creating volumes with the 'dependent' flag
    ! hyperve storage volume create "${storage_pool}" "${storage_volume2}" dependent=true || false

    # Adding a volume as dependent using 'hyperve config device add' should also mark the volume as dependent
    hyperve storage volume create "${storage_pool}" "${storage_volume2}"
    hyperve config device add c1 vol2 disk pool="${storage_pool}" source="${storage_volume2}" dependent=true path=/extra
    hyperve storage volume get "${storage_pool}" "${storage_volume2}" dependent | grep -Fx 'true'

    # Renaming and moving a dependent volume updates the instance device
    hyperve storage volume rename "${storage_pool}" "${storage_volume2}" "${storage_volume2}-renamed"
    hyperve config device get c1 vol2 source | grep -Fx "${storage_volume2}-renamed"
    hyperve storage create "${storage_pool}-move" dir
    hyperve storage volume move "${storage_pool}/${storage_volume2}-renamed" "${storage_pool}-move/${storage_volume2}"
    hyperve config device get c1 vol2 pool | grep -Fx "${storage_pool}-move"
    hyperve storage volume move "${storage_pool}-move/${storage_volume2}" "${storage_pool}/${storage_volume2}"
    hyperve config device get c1 vol2 pool | grep -Fx "${storage_pool}"
    hyperve config device get c1 vol2 source | grep -Fx "${storage_volume2}"
    hyperve storage volume get "${storage_pool}" "${storage_volume2}" dependent | grep -Fx 'true'
    hyperve storage delete "${storage_pool}-move"

    # Snapshots on the instance and dependent volumes must survive export and import.
    hyperve snapshot create c1 snap-export
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 1')" = "true" ]
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume2}" --format json | jq 'length == 1')" = "true" ]

    # Export the instance and dependent volumes.
    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
    hyperve delete -f c1

    # Import the instance from tarball.
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"
    [ "$(hyperve query /1.0/instances/c1/snapshots | jq 'length == 1')" = "true" ]
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 1')" = "true" ]
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume2}" --format json | jq 'length == 1')" = "true" ]
    hyperve storage volume get "${storage_pool}" "${storage_volume}" dependent | grep -Fx 'true'
    hyperve storage volume get "${storage_pool}" "${storage_volume2}" dependent | grep -Fx 'true'
    hyperve snapshot delete c1 snap-export

    # Detaching the volume removes the 'dependent' flag
    hyperve storage volume detach "${storage_pool}" "${storage_volume2}" c1
    ! hyperve storage volume get "${storage_pool}" "${storage_volume2}" dependent | grep . || false

    # Deleting an instance deletes the volume
    hyperve delete --force c1
    [ "$(hyperve storage volume ls "${storage_pool}" "${storage_volume}" --format json | jq 'length == 0')" = "true" ]

    # Copying from an instance snapshot takes the dependent volumes from that snapshot
    storage_volume4="${storage_pool}-vol4"
    storage_volume5="${storage_pool}-vol5"
    hyperve launch testimage c4
    hyperve storage volume create "${storage_pool}" "${storage_volume4}"
    hyperve config device add c4 vol4 disk pool="${storage_pool}" source="${storage_volume4}" path=/mnt dependent=true
    hyperve exec c4 -- touch /mnt/before
    hyperve snapshot create c4 snap0
    hyperve exec c4 -- touch /mnt/after
    hyperve copy c4/snap0 c5 --device "vol4,source=${storage_volume5}"
    hyperve start c5
    hyperve exec c5 -- test -e /mnt/before
    ! hyperve exec c5 -- test -e /mnt/after || false
    hyperve delete --force c4 c5

    # Dependent volumes work in a project using the default project's storage volumes
    storage_volume3="${storage_pool}-vol3"
    hyperve project create depvols -c features.storage.volumes=false -c features.images=false -c features.profiles=false
    hyperve init testimage c3 --project depvols
    hyperve storage volume create "${storage_pool}" "${storage_volume3}" --project depvols
    hyperve config device add c3 vol3 disk pool="${storage_pool}" source="${storage_volume3}" path=/mnt dependent=true --project depvols
    hyperve snapshot create c3 snap0 --project depvols
    [ "$(hyperve storage volume snapshot ls "${storage_pool}" "${storage_volume3}" --format json | jq 'length == 1')" = "true" ]
    hyperve delete --force c3 --project depvols
    [ "$(hyperve storage volume ls "${storage_pool}" "${storage_volume3}" --format json | jq 'length == 0')" = "true" ]
    hyperve project delete depvols

    # Copying an instance from a snapshot takes the dependent volume from the matching snapshot
    storage_volume4="${storage_pool}-vol4"
    hyperve init testimage c4
    hyperve storage volume create "${storage_pool}" "${storage_volume4}"
    hyperve config device add c4 vol4 disk pool="${storage_pool}" source="${storage_volume4}" path=/mnt/vol4 dependent=true
    hyperve start c4
    hyperve exec c4 -- sh -c 'echo before > /root/f; echo before > /mnt/vol4/f'
    hyperve snapshot create c4 snap-copy
    hyperve exec c4 -- sh -c 'echo after > /root/f; echo after > /mnt/vol4/f'
    hyperve copy c4/snap-copy c5 -d vol4,source="${storage_volume4}-copy"
    hyperve start c5
    [ "$(hyperve exec c5 -- cat /root/f)" = "before" ]
    [ "$(hyperve exec c5 -- cat /mnt/vol4/f)" = "before" ]

    # Refreshing from the instance keeps the copy's own volume and brings in the snapshot
    hyperve stop --force c5
    hyperve copy c4 c5 --refresh
    hyperve start c5
    [ "$(hyperve exec c5 -- cat /root/f)" = "after" ]
    [ "$(hyperve exec c5 -- cat /mnt/vol4/f)" = "after" ]
    hyperve config device get c5 vol4 source | grep -Fx "${storage_volume4}-copy"

    # The copied snapshot refers to the copied volume and restores it
    hyperve stop --force c5
    hyperve snapshot restore c5 snap-copy
    hyperve start c5
    [ "$(hyperve exec c5 -- cat /root/f)" = "before" ]
    [ "$(hyperve exec c5 -- cat /mnt/vol4/f)" = "before" ]
    hyperve delete --force c5
    [ "$(hyperve storage volume ls "${storage_pool}" "${storage_volume4}-copy" --format json | jq 'length == 0')" = "true" ]

    # Same when copying across pools
    hyperve storage create "${storage_pool}-dir" dir
    hyperve copy c4/snap-copy c6 -s "${storage_pool}-dir" -d vol4,pool="${storage_pool}-dir" -d vol4,source="${storage_volume4}-copy"
    hyperve start c6
    [ "$(hyperve exec c6 -- cat /root/f)" = "before" ]
    [ "$(hyperve exec c6 -- cat /mnt/vol4/f)" = "before" ]
    hyperve stop --force c6
    hyperve copy c4 c6 --refresh
    hyperve start c6
    [ "$(hyperve exec c6 -- cat /root/f)" = "after" ]
    [ "$(hyperve exec c6 -- cat /mnt/vol4/f)" = "after" ]
    hyperve config device get c6 vol4 pool | grep -Fx "${storage_pool}-dir"
    hyperve delete --force c6
    [ "$(hyperve storage volume ls "${storage_pool}-dir" "${storage_volume4}-copy" --format json | jq 'length == 0')" = "true" ]
    hyperve storage delete "${storage_pool}-dir"
    hyperve delete --force c4

    # Cleanup
    rm "${HYPERVE_DIR}/c1.tar.gz"
    hyperve storage volume delete "${storage_pool}" "${storage_volume2}"
    hyperve delete --force c2
}
