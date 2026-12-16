test_storage_driver_zfs() {
    do_storage_driver_zfs ext4
    do_storage_driver_zfs xfs
    do_storage_driver_zfs btrfs

    do_zfs_cross_pool_copy
    do_zfs_delegate

    do_zfs_encryption

    do_zfs_export_with_dependent_volumes

    do_zfs_resize_limits
}

do_zfs_delegate() {
    # shellcheck disable=2039,3043
    local hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    if ! zfs --help | grep -q '^\s\+zone\b'; then
        echo "==> SKIP: Skipping ZFS delegation tests due as installed version doesn't support it"
        return
    fi

    # Import image into default storage pool.
    ensure_import_testimage

    # Test enabling delegation.
    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    hyperve init testimage c1
    hyperve storage volume set "${storage_pool}" container/c1 zfs.delegate=true
    hyperve start c1

    PID=$(hyperve info c1 | awk '/^PID:/ {print $2}')
    nsenter -t "${PID}" -U -- zfs list | grep -q containers/c1

    # Confirm the host-side protection properties are set.
    zfs_pool=$(hyperve storage get "${storage_pool}" zfs.pool_name)
    [ "$(zfs get -H -o value zoned "${zfs_pool}/containers/c1")" = "on" ]
    [ "$(zfs get -H -o value org.openzfs.systemd:ignore "${zfs_pool}/containers/c1")" = "on" ]

    # Confirm the properties are restored after being changed from inside the container, including on children.
    nsenter -t "${PID}" -U -- zfs set org.openzfs.systemd:ignore=off "${zfs_pool}/containers/c1"
    nsenter -t "${PID}" -U -- zfs create -o org.openzfs.systemd:ignore=off "${zfs_pool}/containers/c1/child"
    nsenter -t "${PID}" -U -- zfs snapshot "${zfs_pool}/containers/c1/child@snap"
    [ "$(zfs get -H -o value org.openzfs.systemd:ignore "${zfs_pool}/containers/c1")" = "off" ]
    [ "$(zfs get -H -o value org.openzfs.systemd:ignore "${zfs_pool}/containers/c1/child")" = "off" ]
    hyperve stop -f c1
    [ "$(zfs get -H -o value zoned "${zfs_pool}/containers/c1")" = "off" ]
    [ "$(zfs get -H -o value org.openzfs.systemd:ignore "${zfs_pool}/containers/c1")" = "on" ]
    [ "$(zfs get -H -o value org.openzfs.systemd:ignore "${zfs_pool}/containers/c1/child")" = "on" ]
    zfs destroy -r "${zfs_pool}/containers/c1/child"

    # Confirm that ZFS dataset is empty when off.
    hyperve storage volume unset "${storage_pool}" container/c1 zfs.delegate
    hyperve start c1

    PID=$(hyperve info c1 | awk '/^PID:/ {print $2}')
    ! nsenter -t "${PID}" -U -- zfs list | grep -q containers/c1

    hyperve delete -f c1
}

do_zfs_encryption() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    if ! zfs --help | grep -q '^\s\+load-key\b'; then
        echo "==> SKIP: Skipping ZFS encryption tests as installed version doesn't support it"
        return
    fi

    HYPERVE_STORAGE_DIR="$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)"
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    # shellcheck disable=3043
    local zpool_name zpool_keyfile zpool_vdev
    # Create a new pool. hyperve storage create doesn't support setting up
    # encrypted datasets, so we need to create the pool ourselves.
    configure_loop_device zpool_file zpool_vdev
    zpool_name="$(mktemp -u hyperve-zpool-XXXXXXXXX)"
    zpool_keyfile="$(mktemp -p "${TEST_DIR}" hyperve-zpool-keyfile.XXXXXXXXX)"
    echo "dummy-passphrase" > "$zpool_keyfile"

    zpool create \
        -O encryption=on \
        -O keyformat=passphrase \
        -O keylocation="file://$zpool_keyfile" \
        "$zpool_name" "$zpool_vdev"

    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage create zpool_encrypted zfs source="$zpool_name"

    # Make sure that hyperve sees that the pool is imported.
    zfs get -H -o name,property,value keystatus "$zpool_name" | grep -Eq "$zpool_name\s+keystatus\s+available"
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage list -f csv -c nDs | grep -q "zpool_encrypted,zfs,CREATED"

    # Regression test for copying non-clone datasets with snapshots inside an
    # encrypted ZFS pool. This used to receive a raw replication stream, creating
    # a new encryption root with an unavailable key and making the final mount fail.
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" ensure_import_testimage
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage create zfs-encryption-dir dir
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve init testimage zfs-encryption-dir-source -s zfs-encryption-dir
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve copy zfs-encryption-dir-source zfs-encryption-copy-source -s zpool_encrypted
    [ "$(zfs get -H -o value origin "$zpool_name/containers/zfs-encryption-copy-source")" = "-" ]
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve snapshot create zfs-encryption-copy-source snap0
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve copy zfs-encryption-copy-source zfs-encryption-copy-target
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve info zfs-encryption-copy-target | grep -q "snap0"
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve delete -f zfs-encryption-dir-source zfs-encryption-copy-source zfs-encryption-copy-target
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage delete zfs-encryption-dir

    # Shut down HyperVE to force the pool to get exported.
    shutdown_hyperve "${HYPERVE_STORAGE_DIR}"

    # The pool should be exported now.
    ! zpool status "$zpool_name" 2> /dev/null || false

    # Restart HyperVE.
    respawn_hyperve "${HYPERVE_STORAGE_DIR}" true

    # The keys should've been re-imported automatically by HyperVE.
    zfs get -H -o name,property,value keystatus "$zpool_name" | grep -Eq "$zpool_name\s+keystatus\s+available"
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage list -f csv -c nDs | grep -q "zpool_encrypted,zfs,CREATED"

    # Now we reconfigure the dataset so that the encryption key is provided via
    # an interactive prompt. HyperVE cannot handle this, so we should expect the
    # pool to remain unimported and the storage pool should be reported as
    # UNAVAILABLE.
    zfs set keylocation=prompt "$zpool_name"

    # Shut down HyperVE to force the pool to get exported.
    shutdown_hyperve "${HYPERVE_STORAGE_DIR}"

    # The pool should be exported now.
    ! zpool status "$zpool_name" 2> /dev/null || false

    # Restart HyperVE.
    respawn_hyperve "${HYPERVE_STORAGE_DIR}" true

    # The pool should still not be imported, and HyperVE should report the storage
    # pool as UNAVAILABLE.
    ! zpool status "$zpool_name" 2> /dev/null || false
    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage list -f csv -c nDs | grep -q "zpool_encrypted,zfs,UNAVAILABLE"

    HYPERVE_DIR="${HYPERVE_STORAGE_DIR}" hyperve storage delete zpool_encrypted

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}

do_zfs_cross_pool_copy() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    # Import image into default storage pool.
    ensure_import_testimage

    hyperve storage create hypervetest-"$(basename "${HYPERVE_DIR}")"-dir dir

    hyperve init testimage c1 -s hypervetest-"$(basename "${HYPERVE_DIR}")"-dir
    hyperve copy c1 c2 -s hypervetest-"$(basename "${HYPERVE_DIR}")"

    # Check created zfs volume
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c2")" = "filesystem" ]

    # Turn on block mode
    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode true

    hyperve copy c1 c3 -s hypervetest-"$(basename "${HYPERVE_DIR}")"

    # Check created zfs volume
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c3")" = "volume" ]

    # Turn off block mode
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode

    hyperve storage create hypervetest-"$(basename "${HYPERVE_DIR}")"-zfs zfs

    hyperve init testimage c4 -s hypervetest-"$(basename "${HYPERVE_DIR}")"-zfs
    hyperve copy c4 c5 -s hypervetest-"$(basename "${HYPERVE_DIR}")"

    # Check created zfs volume
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c5")" = "filesystem" ]

    # Turn on block mode
    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode true

    # Although block mode is turned on on the target storage pool, c6 will be created as a dataset.
    # That is because of optimized transfer which doesn't change the volume type.
    hyperve copy c4 c6 -s hypervetest-"$(basename "${HYPERVE_DIR}")"

    # Check created zfs volume
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c6")" = "filesystem" ]

    # Turn off block mode
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode

    # Clean up
    hyperve rm -f c1 c2 c3 c4 c5 c6
    hyperve storage rm hypervetest-"$(basename "${HYPERVE_DIR}")"-dir
    hyperve storage rm hypervetest-"$(basename "${HYPERVE_DIR}")"-zfs

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}

do_storage_driver_zfs() {
    filesystem="$1"

    if ! command -v "mkfs.${filesystem}" > /dev/null 2>&1; then
        echo "==> SKIP: Skipping block mode test on ${filesystem} due to missing tools."
        return
    fi

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    # Import image into default storage pool.
    ensure_import_testimage

    fingerprint=$(hyperve image info testimage | awk '/^Fingerprint/ {print $2}')

    # Create non-block container
    hyperve launch testimage c1

    # Check created container and image volumes
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c1"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}@readonly"
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c1")" = "filesystem" ]
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}")" = "filesystem" ]

    # Turn on block mode
    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode true

    # Set block filesystem
    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.block.filesystem "${filesystem}"

    # Create container in block mode and check online grow.
    hyperve launch testimage c2
    hyperve config device override c2 root size=11GiB

    # Check created zfs volumes
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c2"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}_${filesystem}"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}_${filesystem}@readonly"
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c2")" = "volume" ]

    # Create container in block mode with smaller size override.
    hyperve init testimage c3 -d root,size=5GiB
    hyperve delete -f c3

    # Delete image volume
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" image/"${fingerprint}"

    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/deleted/images/${fingerprint}_${filesystem}"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/deleted/images/${fingerprint}_${filesystem}@readonly"

    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode

    # Create non-block mode instance
    hyperve launch testimage c6
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}"
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c6")" = "filesystem" ]

    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode true

    # Create block mode instance
    hyperve launch testimage c7

    # Check created zfs volumes
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c7"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}_${filesystem}"
    zfs list hypervetest-"$(basename "${HYPERVE_DIR}")/images/${fingerprint}_${filesystem}@readonly"
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c7")" = "volume" ]

    hyperve stop -f c1 c2

    # Try renaming instance
    hyperve rename c2 c3

    # Create snapshot
    hyperve snapshot create c3 snap0
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c3@snapshot-snap0")" = "snapshot" ]

    # This should create c11 as a dataset, and c21 as a zvol
    hyperve copy c1 c11
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c11")" = "filesystem" ]

    hyperve copy c3 c21
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c21")" = "volume" ]
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c21@snapshot-snap0")" = "snapshot" ]

    # Create storage volumes
    hyperve storage volume create hypervetest-"$(basename "${HYPERVE_DIR}")" vol1
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol1")" = "volume" ]
    [ "$(zfs get -H -o value hyperve:content_type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol1")" = "filesystem" ]

    hyperve storage volume create hypervetest-"$(basename "${HYPERVE_DIR}")" --type=block vol2
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol2")" = "volume" ]
    [ "$(zfs get -H -o value hyperve:content_type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol2")" = "block" ]

    # verify hyperve:content_type is not lost when cloning
    hyperve storage volume copy hypervetest-"$(basename "${HYPERVE_DIR}")"/vol1 hypervetest-"$(basename "${HYPERVE_DIR}")"/vol1-clone
    hyperve storage volume copy hypervetest-"$(basename "${HYPERVE_DIR}")"/vol2 hypervetest-"$(basename "${HYPERVE_DIR}")"/vol2-clone
    [ "$(zfs get -H -o value hyperve:content_type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol1-clone")" = "filesystem" ]
    [ "$(zfs get -H -o value hyperve:content_type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol2-clone")" = "block" ]

    hyperve storage volume create hypervetest-"$(basename "${HYPERVE_DIR}")" vol3 zfs.block_mode=false
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/custom/default_vol3")" = "filesystem" ]

    hyperve storage volume attach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c1 vol1 /mnt
    hyperve storage volume attach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c3 vol1 /mnt
    hyperve storage volume attach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c21 vol1 /mnt

    hyperve start c1
    hyperve start c3
    hyperve start c21

    hyperve exec c3 -- touch /mnt/foo
    hyperve exec c21 -- ls /mnt/foo
    hyperve exec c1 -- ls /mnt/foo

    hyperve storage volume detach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c1
    hyperve storage volume detach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c3
    hyperve storage volume detach hypervetest-"$(basename "${HYPERVE_DIR}")" vol1 c21

    ! hyperve exec c3 -- ls /mnt/foo || false
    ! hyperve exec c21 -- ls /mnt/foo || false

    # Backup and import
    hyperve launch testimage c4
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c4")" = "volume" ]
    hyperve exec c4 -- touch /root/foo
    hyperve stop -f c4
    hyperve snapshot create c4 snap0
    hyperve export c4 "${HYPERVE_DIR}/c4.tar.gz"
    hyperve export c4 "${HYPERVE_DIR}/c4-optimized.tar.gz" --optimized-storage
    hyperve rm -f c4

    hyperve import "${HYPERVE_DIR}/c4.tar.gz" c4
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c4")" = "volume" ]
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c4@snapshot-snap0")" = "snapshot" ]
    hyperve start c4
    hyperve exec c4 -- test -f /root/foo
    rm "${HYPERVE_DIR}/c4.tar.gz"

    hyperve import "${HYPERVE_DIR}/c4-optimized.tar.gz" c8 --copy
    [ "$(zfs get -H -o value type hypervetest-"$(basename "${HYPERVE_DIR}")/containers/c8")" = "volume" ]
    hyperve start c8
    hyperve exec c8 -- test -f /root/foo
    hyperve rm -f c8
    rm "${HYPERVE_DIR}/c4-optimized.tar.gz"

    # Snapshot and restore
    hyperve snapshot create c4 snap1
    hyperve exec c4 -- touch /root/bar
    hyperve stop -f c4
    hyperve snapshot restore c4 snap1
    hyperve start c4
    hyperve exec c4 -- test -f /root/foo
    ! hyperve exec c4 -- test -f /root/bar || false

    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.size=5GiB
    hyperve launch testimage c5
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.size

    # Functional test: verify that block.create_options are applied to the volume's filesystem.
    storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")" "${filesystem}" c5 volume
    storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")" "${filesystem}" c5 pool

    # Clean up
    hyperve rm -f c1 c3 c11 c21 c4 c5 c6 c7
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol1
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol1-clone
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol2
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol2-clone
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol3

    # Turn off block mode
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.zfs.block_mode

    # Regular (no block mode) custom storage block volumes shouldn't be allowed to set block.*.
    ! hyperve storage create hypervetest-"$(basename "${HYPERVE_DIR}")" block.filesystem=ext4 || false
    ! hyperve storage create hypervetest-"$(basename "${HYPERVE_DIR}")" block.mount_options=rw || false

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}

do_zfs_export_with_dependent_volumes() {
    # shellcheck disable=2039,3043
    local storage_pool storage_volume hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    storage_volume="${storage_pool}-vol1"

    ensure_import_testimage

    hyperve init testimage c1
    hyperve storage volume create "${storage_pool}" "${storage_volume}"
    hyperve config device add c1 "${storage_volume}" disk pool="${storage_pool}" source="${storage_volume}" dependent=true path=/extra

    # Export the instance and dependent volume.
    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz" --optimized-storage
    hyperve delete -f c1

    # Import the instance from tarball.
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"

    hyperve storage ls

    # Cleanup
    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1
    hyperve storage volume delete "${storage_pool}" "${storage_volume}"
    hyperve delete --force c1
}

do_zfs_resize_limits() {
    # shellcheck disable=2039,3043
    local hyperve_backend storage_pool dataset

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "zfs" ]; then
        return
    fi

    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    dataset="${storage_pool}/custom/default_vol1"

    hyperve launch testimage c1
    hyperve storage volume create "${storage_pool}" vol1 size=100MiB zfs.reserve_space=true zfs.use_refquota=true
    hyperve storage volume attach "${storage_pool}" vol1 c1 vol1 /mnt
    hyperve exec c1 -- dd if=/dev/urandom of=/mnt/data bs=1M count=30 conv=fsync
    zpool sync "${storage_pool}"

    # Resize failures must be leaving limits in place (quota, refquota, reservation, refreservation).
    ! hyperve storage volume set "${storage_pool}" vol1 size=10MiB || false
    ! hyperve storage volume set "${storage_pool}" vol1 size=100TiB || false
    [ "$(zfs get -H -p -o value quota,refquota,reservation,refreservation "${dataset}" | paste -sd,)" = "0,104857600,0,104857600" ]
    [ "$(hyperve storage volume get "${storage_pool}" vol1 size)" = "100MiB" ]

    # Switching to refquotas must still work even if now snapshot is accounted.
    hyperve storage volume snapshot create "${storage_pool}" vol1
    hyperve exec c1 -- dd if=/dev/urandom of=/mnt/data bs=1M count=30 conv=fsync,notrunc
    zpool sync "${storage_pool}"
    hyperve storage volume set "${storage_pool}" vol1 zfs.use_refquota=false
    [ "$(zfs get -H -p -o value quota,refquota,reservation,refreservation "${dataset}" | paste -sd,)" = "104857600,0,104857600,0" ]

    hyperve delete -f c1
    hyperve storage volume delete "${storage_pool}" vol1
}
