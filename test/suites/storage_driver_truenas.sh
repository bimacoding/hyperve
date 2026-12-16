test_storage_driver_truenas() {
    do_storage_driver_truenas ext4
    do_storage_driver_truenas xfs
    do_storage_driver_truenas btrfs
}

maybe_list_datasets() {
    # full list of datasets and snaps
    call_truenas_tool list -r --no-headers "$1"
}

do_storage_driver_truenas() {
    filesystem="$1"

    if ! command -v "mkfs.${filesystem}" > /dev/null 2>&1; then
        echo "==> SKIP: Skipping TrueNAS block mode test on ${filesystem} due to missing tools."
        return
    fi

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend truenas_dataset truenas_storage_pool

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "truenas" ]; then
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    truenas_storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    truenas_dataset=$(hyperve storage get "${truenas_storage_pool}" truenas.dataset)

    # block.filesystem defaults to ext4, but other tests can set this.
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.block.filesystem

    # Import image into default storage pool.
    ensure_import_testimage

    fingerprint=$(hyperve image info testimage | awk '/^Fingerprint/ {print $2}')

    # Create non-block container
    hyperve launch testimage c1

    maybe_list_datasets "${truenas_dataset}"

    # Check created container and image volumes
    [ "$(call_truenas_tool dataset list --no-headers -o name "${truenas_dataset}/containers/c1")" = "${truenas_dataset}/containers/c1" ]
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c1")" = "volume" ]

    [ "$(call_truenas_tool dataset list --no-headers -o name "${truenas_dataset}/images/${fingerprint}_ext4")" = "${truenas_dataset}/images/${fingerprint}_ext4" ]
    [ "$(call_truenas_tool snapshot list --no-headers -o name "${truenas_dataset}/images/${fingerprint}_ext4@readonly")" = "${truenas_dataset}/images/${fingerprint}_ext4@readonly" ]

    # Set block filesystem
    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.block.filesystem "${filesystem}"

    hyperve launch testimage c2
    hyperve config device override c2 root size=11GiB

    maybe_list_datasets "${truenas_dataset}"

    # Check created truenas volumes
    [ "$(call_truenas_tool dataset list --no-headers -o name "${truenas_dataset}/containers/c2")" = "${truenas_dataset}/containers/c2" ]
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c2")" = "volume" ]
    [ "$(call_truenas_tool dataset list --no-headers -o name "${truenas_dataset}/images/${fingerprint}_${filesystem}")" = "${truenas_dataset}/images/${fingerprint}_${filesystem}" ]
    [ "$(call_truenas_tool snapshot list --no-headers -o name "${truenas_dataset}/images/${fingerprint}_${filesystem}@readonly")" = "${truenas_dataset}/images/${fingerprint}_${filesystem}@readonly" ]

    # Create container in block mode with smaller size override.
    hyperve init testimage c3 -d root,size=5GiB
    hyperve delete -f c3

    # Delete image volume
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" image/"${fingerprint}"

    maybe_list_datasets "${truenas_dataset}"

    [ "$(call_truenas_tool dataset list --no-headers -o name "${truenas_dataset}/deleted/images/${fingerprint}_${filesystem}")" = "${truenas_dataset}/deleted/images/${fingerprint}_${filesystem}" ]
    [ "$(call_truenas_tool snapshot list --no-headers -o name "${truenas_dataset}/deleted/images/${fingerprint}_${filesystem}@readonly")" = "${truenas_dataset}/deleted/images/${fingerprint}_${filesystem}@readonly" ]

    hyperve stop -f c1 c2

    # Try renaming instance
    hyperve rename c2 c3

    # Create snapshot
    hyperve snapshot create c3 snap0

    maybe_list_datasets "${truenas_dataset}"

    [ "$(call_truenas_tool list --no-headers -o type "${truenas_dataset}/containers/c3@snapshot-snap0")" = "snapshot" ]

    # This should create c11 and c21 as zvols, but c11 is cloned, and c21 is replicated
    hyperve copy c1 c11
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c11")" = "volume" ]

    maybe_list_datasets "${truenas_dataset}"

    hyperve copy c3 c21
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c21")" = "volume" ]
    [ "$(call_truenas_tool list --no-headers -o type "${truenas_dataset}/containers/c21@snapshot-snap0")" = "snapshot" ]

    maybe_list_datasets "${truenas_dataset}"

    # Create storage volumes
    hyperve storage volume create hypervetest-"$(basename "${HYPERVE_DIR}")" vol1
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/custom/default_vol1")" = "volume" ]
    [ "$(call_truenas_tool dataset list --no-headers -o hyperve:content_type "${truenas_dataset}/custom/default_vol1")" = "filesystem" ]

    maybe_list_datasets "${truenas_dataset}"

    hyperve storage volume copy hypervetest-"$(basename "${HYPERVE_DIR}")"/vol1 hypervetest-"$(basename "${HYPERVE_DIR}")"/vol1-clone
    [ "$(call_truenas_tool dataset list --no-headers -o hyperve:content_type "${truenas_dataset}/custom/default_vol1")" = "filesystem" ]

    maybe_list_datasets "${truenas_dataset}"

    hyperve storage volume create hypervetest-"$(basename "${HYPERVE_DIR}")" vol2 --type=block
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/custom/default_vol2")" = "volume" ]
    [ "$(call_truenas_tool dataset list --no-headers -o hyperve:content_type "${truenas_dataset}/custom/default_vol2")" = "block" ]

    maybe_list_datasets "${truenas_dataset}"

    hyperve storage volume copy hypervetest-"$(basename "${HYPERVE_DIR}")"/vol2 hypervetest-"$(basename "${HYPERVE_DIR}")"/vol2-clone

    maybe_list_datasets "${truenas_dataset}"

    [ "$(call_truenas_tool dataset list --no-headers -o hyperve:content_type "${truenas_dataset}/custom/default_vol2")" = "block" ]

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
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c4")" = "volume" ]

    hyperve exec c4 -- touch /root/foo
    hyperve stop -f c4
    hyperve snapshot create c4 snap0
    hyperve export c4 "${HYPERVE_DIR}/c4.tar.gz"
    hyperve rm -f c4

    hyperve import "${HYPERVE_DIR}/c4.tar.gz" c4
    [ "$(call_truenas_tool dataset list --no-headers -o type "${truenas_dataset}/containers/c4")" = "volume" ]

    [ "$(call_truenas_tool list --no-headers -o type "${truenas_dataset}/containers/c4@snapshot-snap0")" = "snapshot" ]

    hyperve start c4
    hyperve exec c4 -- test -f /root/foo
    rm "${HYPERVE_DIR}/c4.tar.gz"

    # Snapshot and restore
    hyperve snapshot create c4 snap1
    hyperve exec c4 -- touch /root/bar
    hyperve stop -f c4
    hyperve snapshot restore c4 snap1
    hyperve start c4
    hyperve exec c4 -- test -f /root/foo
    ! hyperve exec c4 -- test -f /root/bar || false

    [ "$(call_truenas_tool list --no-headers -o type "${truenas_dataset}/containers/c4@snapshot-snap1")" = "snapshot" ]

    hyperve snapshot rename c4 snap1 snap-rename

    [ "$(call_truenas_tool list --no-headers -o type "${truenas_dataset}/containers/c4@snapshot-snap-rename")" = "snapshot" ]

    hyperve storage set hypervetest-"$(basename "${HYPERVE_DIR}")" volume.size=5GiB
    hyperve launch testimage c5
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.size

    # restore default back to ext4, otherwise it can affect future tests.
    hyperve storage unset hypervetest-"$(basename "${HYPERVE_DIR}")" volume.block.filesystem

    # Functional test: verify that block.create_options are applied to the volume's filesystem.
    storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")" "${filesystem}" c5 volume
    storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")" "${filesystem}" c5 pool

    # Clean up. TrueNAS create/delete can be very slow, this can cause the default 120s command timeout to be exceeded when doing mass instance deletes.
    # FIXME: when deletes aren't so slow, just use `hyperve rm -f c1 c3 c11 c21 c4 c5`
    instances="c1 c3 c11 c21 c4 c5"
    for i in $instances; do
        hyperve rm -f "$i"
    done

    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol1
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol1-clone
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol2
    hyperve storage volume rm hypervetest-"$(basename "${HYPERVE_DIR}")" vol2-clone

    maybe_list_datasets "${truenas_dataset}"

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
