test_storage() {
    ensure_import_testimage

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    # edit storage and pool description
    # shellcheck disable=2039,3043
    local storage_pool storage_volume
    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool"
    storage_volume="${storage_pool}-vol"
    if [ "${hyperve_backend}" = "linstor" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" linstor.resource_group.place_count=1 --description foo
    elif [ "${hyperve_backend}" = "truenas" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" "$(truenas_source)/" "$(truenas_config)" "$(truenas_allow_insecure)" "$(truenas_api_key)" --description foo
    else
        hyperve storage create "$storage_pool" "$hyperve_backend" --description foo
    fi
    hyperve storage show "$storage_pool" | grep -q 'description: foo'
    hyperve storage show "$storage_pool" | sed 's/^description:.*/description: bar/' | hyperve storage edit "$storage_pool"
    hyperve storage show "$storage_pool" | grep -q 'description: bar'

    # Create a storage volume with a description
    hyperve storage volume create "$storage_pool" "$storage_volume" --description foo
    hyperve storage volume show "$storage_pool" "$storage_volume" | grep -q 'description: foo'

    # Test setting description on a storage volume
    hyperve storage volume show "$storage_pool" "$storage_volume" | sed 's/^description:.*/description: bar/' | hyperve storage volume edit "$storage_pool" "$storage_volume"
    hyperve storage volume show "$storage_pool" "$storage_volume" | grep -q 'description: bar'

    # Validate get/set
    hyperve storage set "$storage_pool" user.abc def
    [ "$(hyperve storage get "$storage_pool" user.abc)" = "def" ]

    hyperve storage volume set "$storage_pool" "$storage_volume" user.abc def
    [ "$(hyperve storage volume get "$storage_pool" "$storage_volume" user.abc)" = "def" ]

    hyperve storage volume delete "$storage_pool" "$storage_volume"

    # Test copying pool volume.* key to the volume with prefix stripped at volume creation time
    hyperve storage set "$storage_pool" volume.snapshots.expiry 3d
    hyperve storage volume create "$storage_pool" "$storage_volume"
    [ "$(hyperve storage volume get "$storage_pool" "$storage_volume" snapshots.expiry)" = "3d" ]
    hyperve storage volume delete "$storage_pool" "$storage_volume"

    hyperve storage delete "$storage_pool"

    # Test btrfs resize
    if [ "$hyperve_backend" = "lvm" ] || [ "$hyperve_backend" = "ceph" ]; then
        # shellcheck disable=2039,3043
        local btrfs_storage_pool btrfs_storage_volume
        btrfs_storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool-btrfs"
        btrfs_storage_volume="${storage_pool}-vol"
        hyperve storage create "$btrfs_storage_pool" "$hyperve_backend" volume.block.filesystem=btrfs volume.size=200MiB
        hyperve storage volume create "$btrfs_storage_pool" "$btrfs_storage_volume"
        hyperve storage volume show "$btrfs_storage_pool" "$btrfs_storage_volume"
        hyperve storage volume set "$btrfs_storage_pool" "$btrfs_storage_volume" size 256MiB
        hyperve storage volume delete "$btrfs_storage_pool" "$btrfs_storage_volume"

        # Test generation of unique UUID.
        hyperve init testimage uuid1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool-btrfs"
        POOL="hypervetest-$(basename "${HYPERVE_DIR}")-pool-btrfs"
        hyperve copy uuid1 uuid2
        hyperve start uuid1
        hyperve start uuid2
        if [ "$hyperve_backend" = "lvm" ]; then
            [ "$(blkid -s UUID -o value -p /dev/"${POOL}"/containers_uuid1)" != "$(blkid -s UUID -o value -p /dev/"${POOL}"/containers_uuid2)" ]
        elif [ "$hyperve_backend" = "ceph" ]; then
            [ "$(blkid -s UUID -o value -p /dev/rbd/"${POOL}"/container_uuid1)" != "$(blkid -s UUID -o value -p /dev/rbd/"${POOL}"/container_uuid2)" ]
        fi
        hyperve delete --force uuid1
        hyperve delete --force uuid2
        hyperve image delete testimage

        hyperve storage delete "$btrfs_storage_pool"
    fi
    ensure_import_testimage

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        # shellcheck disable=SC1009
        if [ "$hyperve_backend" = "zfs" ]; then
            # Create loop file zfs pool.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" zfs

            # Check that we can't create a loop file in a non-HyperVE owned location.
            INVALID_LOOP_FILE="$(mktemp -p "${HYPERVE_DIR}" XXXXXXXXX)-invalid-loop-file"
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" zfs source="${INVALID_LOOP_FILE}" || false

            # Let HyperVE use an already existing dataset.
            zfs create -p -o mountpoint=none "hypervetest-$(basename "${HYPERVE_DIR}")-pool1/existing-dataset-as-pool"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" zfs source="hypervetest-$(basename "${HYPERVE_DIR}")-pool1/existing-dataset-as-pool"

            # Let HyperVE use an already existing storage pool.
            configure_loop_device loop_file_4 loop_device_4
            # shellcheck disable=SC2154
            zpool create -f -m none -O compression=on "hypervetest-$(basename "${HYPERVE_DIR}")-pool9-existing-pool" "${loop_device_4}"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" zfs source="hypervetest-$(basename "${HYPERVE_DIR}")-pool9-existing-pool"

            # Let HyperVE create a new dataset and use as pool.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" zfs source="hypervetest-$(basename "${HYPERVE_DIR}")-pool1/non-existing-dataset-as-pool"

            # Create device backed zfs pool
            configure_loop_device loop_file_1 loop_device_1
            # shellcheck disable=SC2154
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" zfs source="${loop_device_1}"

            # Test that no invalid zfs storage pool configuration keys can be set.
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-zfs-pool-config" zfs lvm.thinpool_name=bla || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-zfs-pool-config" zfs lvm.use_thinpool=false || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-zfs-pool-config" zfs lvm.vg_name=bla || false

            # Test that all valid zfs storage pool configuration keys can be set.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config" zfs volume.zfs.remove_snapshots=true
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config" zfs volume.zfs.use_refquota=true
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config" zfs zfs.clone_copy=true
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config" zfs zfs.pool_name="hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config" zfs rsync.bwlimit=1024
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-zfs-pool-config"
        fi

        if [ "$hyperve_backend" = "btrfs" ]; then
            # Create loop file btrfs pool.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" btrfs

            # Create device backed btrfs pool.
            configure_loop_device loop_file_2 loop_device_2
            # shellcheck disable=SC2154
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" btrfs source="${loop_device_2}"

            # Check that we cannot create storage pools inside of ${HYPERVE_DIR} other than ${HYPERVE_DIR}/storage-pools/{pool_name}.
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5_under_hyperve_dir" btrfs source="${HYPERVE_DIR}" || false

            # Test that no invalid btrfs storage pool configuration keys can be set.
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs lvm.thinpool_name=bla || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs lvm.use_thinpool=false || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs lvm.vg_name=bla || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs volume.block.filesystem=ext4 || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs volume.block.mount_options=discard || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs volume.zfs.remove_snapshots=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs volume.zfs.use_refquota=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs zfs.clone_copy=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-btrfs-pool-config" btrfs zfs.pool_name=bla || false

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-btrfs-pool-config" btrfs rsync.bwlimit=1024
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-btrfs-pool-config"

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-btrfs-pool-config" btrfs btrfs.mount_options="rw,strictatime,user_subvol_rm_allowed"
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-valid-btrfs-pool-config" btrfs.mount_options "rw,relatime,user_subvol_rm_allowed"
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-btrfs-pool-config"
        fi

        # Create dir pool.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" dir

        # Check that we cannot create storage pools inside of ${HYPERVE_DIR} other than ${HYPERVE_DIR}/storage-pools/{pool_name}.
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5_under_hyperve_dir" dir source="${HYPERVE_DIR}" || false

        # Check that we can create storage pools inside of ${HYPERVE_DIR}/storage-pools/{pool_name}.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5_under_hyperve_dir" dir source="${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool5_under_hyperve_dir"

        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool5_under_hyperve_dir"

        # Test that no invalid dir storage pool configuration keys can be set.
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir lvm.thinpool_name=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir lvm.use_thinpool=false || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir lvm.vg_name=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir size=1GiB || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir volume.block.filesystem=ext4 || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir volume.block.mount_options=discard || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir volume.zfs.remove_snapshots=true || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir volume.zfs.use_refquota=true || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir zfs.clone_copy=true || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-dir-pool-config" dir zfs.pool_name=bla || false

        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-dir-pool-config" dir rsync.bwlimit=1024
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-dir-pool-config"

        if [ "$hyperve_backend" = "lvm" ]; then
            # Create lvm pool.
            configure_loop_device loop_file_3 loop_device_3
            # shellcheck disable=SC2154
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" lvm source="${loop_device_3}" volume.size=25MiB

            configure_loop_device loop_file_5 loop_device_5
            # shellcheck disable=SC2154
            # Should fail if vg does not exist, since we have no way of knowing where
            # to create the vg without a block device path set.
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool10" lvm source=test_vg_1 volume.size=25MiB || false
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_5}" "${loop_device_5}"

            configure_loop_device loop_file_6 loop_device_6
            # shellcheck disable=SC2154
            pvcreate "${loop_device_6}"
            vgcreate "hypervetest-$(basename "${HYPERVE_DIR}")-pool11-test_vg_2" "${loop_device_6}"
            # Reuse existing volume group "test_vg_2" on existing physical volume.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" lvm source="hypervetest-$(basename "${HYPERVE_DIR}")-pool11-test_vg_2" volume.size=25MiB

            configure_loop_device loop_file_7 loop_device_7
            # shellcheck disable=SC2154
            pvcreate "${loop_device_7}"
            vgcreate "hypervetest-$(basename "${HYPERVE_DIR}")-pool12-test_vg_3" "${loop_device_7}"
            # Reuse existing volume group "test_vg_3" on existing physical volume.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" lvm source="hypervetest-$(basename "${HYPERVE_DIR}")-pool12-test_vg_3" volume.size=25MiB

            configure_loop_device loop_file_8 loop_device_8
            # shellcheck disable=SC2154
            # Create new volume group "test_vg_4".
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" lvm source="${loop_device_8}" lvm.vg_name="hypervetest-$(basename "${HYPERVE_DIR}")-pool13-test_vg_4" volume.size=25MiB

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" lvm volume.size=25MiB

            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" lvm lvm.use_thinpool=false volume.size=25MiB

            # Test that no invalid lvm storage pool configuration keys can be set.
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" lvm volume.zfs.remove_snapshots=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" lvm volume.zfs_use_refquota=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" lvm zfs.clone_copy=true || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" lvm zfs.pool_name=bla || false
            ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" lvm lvm.use_thinpool=false lvm.thinpool_name="hypervetest-$(basename "${HYPERVE_DIR}")-invalid-lvm-pool-config" || false

            # Test that all valid lvm storage pool configuration keys can be set.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool16" lvm lvm.thinpool_name="hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool17" lvm lvm.vg_name="hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool18" lvm size=1GiB
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool19" lvm volume.block.filesystem=ext4
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool20" lvm volume.block.mount_options=discard
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool21" lvm volume.size=25MiB
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool22" lvm lvm.use_thinpool=true
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool23" lvm lvm.use_thinpool=true lvm.thinpool_name="hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool24" lvm rsync.bwlimit=1024
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool25" lvm volume.block.mount_options="rw,strictatime,discard"
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool25" volume.block.mount_options "rw,lazytime"
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool26" lvm volume.block.filesystem=btrfs

            # Functional test: verify that block.create_options are actually applied to ext4 volumes.
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts" lvm
            ensure_import_testimage
            hyperve launch testimage c-lvm-createopts -s "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts"
            storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts" ext4 c-lvm-createopts volume
            storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts" xfs c-lvm-createopts volume
            storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts" ext4 c-lvm-createopts pool
            storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts" xfs c-lvm-createopts pool
            hyperve rm -f c-lvm-createopts
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-lvm-createopts"
        fi

        # Set default storage pool for image import.
        hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool5"

        # Import image into default storage pool.
        ensure_import_testimage

        # Muck around with some containers on various pools.
        if [ "$hyperve_backend" = "zfs" ]; then
            hyperve init testimage c1pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
            hyperve list -c b c1pool1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

            hyperve init testimage c2pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
            hyperve list -c b c2pool2 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

            hyperve launch testimage c3pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
            hyperve list -c b c3pool1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

            hyperve launch testimage c4pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
            hyperve list -c b c4pool2 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1
            hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 zfs.use_refquota true
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 c1pool1

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2 c2pool2

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1 c3pool1

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2 c4pool2-renamed
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2-renamed c4pool2
        fi

        if [ "$hyperve_backend" = "btrfs" ]; then
            hyperve init testimage c5pool3 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool3"
            hyperve list -c b c5pool3 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool3"
            hyperve init testimage c6pool4 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool4"
            hyperve list -c b c6pool4 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool4"

            hyperve launch testimage c7pool3 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool3"
            hyperve list -c b c7pool3 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool3"
            hyperve launch testimage c8pool4 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool4"
            hyperve list -c b c8pool4 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool4"

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3 c5pool3 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4 c5pool3 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3 c7pool3 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4 testDevice
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4 c8pool4-renamed
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4-renamed c8pool4
        fi

        hyperve init testimage c9pool5 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool5"
        hyperve list -c b c9pool5 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool5"

        hyperve launch testimage c11pool5 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool5"
        hyperve list -c b c11pool5 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool5"

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5 c9pool5 testDevice

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5 testDevice
        hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5 c11pool5-renamed
        hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5-renamed c11pool5

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c12pool5
        # should create snap0
        hyperve storage volume snapshot create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c12pool5
        # should create snap1
        hyperve storage volume snapshot create "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c12pool5

        if [ "$hyperve_backend" = "lvm" ]; then
            hyperve init testimage c10pool6 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"
            hyperve list -c b c10pool6 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"

            # Test if volume group renaming works by setting lvm.vg_name.
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" lvm.vg_name "hypervetest-$(basename "${HYPERVE_DIR}")-pool6-newName"

            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" lvm.thinpool_name "hypervetest-$(basename "${HYPERVE_DIR}")-pool6-newThinpoolName"

            hyperve launch testimage c12pool6 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"
            hyperve list -c b c12pool6 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"
            # grow lv
            hyperve config device set c12pool6 root size 30MiB
            hyperve restart c12pool6 --force
            # shrink lv
            hyperve config device set c12pool6 root size 25MiB
            hyperve restart c12pool6 --force

            hyperve init testimage c10pool11 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool11"
            hyperve list -c b c10pool11 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool11"

            hyperve launch testimage c12pool11 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool11"
            hyperve list -c b c12pool11 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool11"

            hyperve init testimage c10pool12 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool12"
            hyperve list -c b c10pool12 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool12"

            hyperve launch testimage c12pool12 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool12"
            hyperve list -c b c12pool12 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool12"

            hyperve init testimage c10pool13 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool13"
            hyperve list -c b c10pool13 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool13"

            hyperve launch testimage c12pool13 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool13"
            hyperve list -c b c12pool13 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool13"

            hyperve init testimage c10pool14 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"
            hyperve list -c b c10pool14 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"

            hyperve launch testimage c12pool14 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"
            hyperve list -c b c12pool14 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"

            hyperve init testimage c10pool15 -s "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"
            hyperve list -c b c10pool15 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"

            hyperve launch testimage c12pool15 -s "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"
            hyperve list -c b c12pool15 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"

            # Test that the image's volume.size_hint sizes the cached image volume
            fingerprint="$(hyperve image list testimage -c F -f csv)"
            hyperve image set-property testimage volume.size_hint 20MiB
            hyperve init testimage c13pool14 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"
            [ "$(lvs --noheadings --nosuffix --units b -o lv_size "hypervetest-$(basename "${HYPERVE_DIR}")-pool14/images_${fingerprint}" | tr -d ' ')" = "20971520" ]
            hyperve delete c13pool14
            hyperve image unset-property testimage volume.size_hint

            # Test that changing block filesystem works
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" volume.block.filesystem xfs
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" volume.size 300MiB
            hyperve init testimage c1pool6 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" volume.block.filesystem btrfs
            hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" volume.size 120MiB
            hyperve init testimage c2pool6 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6 c10pool6 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6 c12pool6 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11 c10pool11 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11 c10pool11 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12 c10pool12 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12 c12pool12 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13 c10pool13 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13 c12pool13 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 c10pool14 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14 c12pool14 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15 c10pool15 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15 c12pool15 testDevice

            # Check the copy-on-write chunk size of snapshots on a pool without a thin pool.
            ! hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" volume.lvm.snapshots.chunk_size=64KiB || false
            ! hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14 lvm.snapshots.chunk_size=64KiB || false
            pool15="hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"
            ! hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size=2KiB || false
            ! hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size=48KiB || false
            ! hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size=1MiB || false
            ! hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size=64kB || false
            for size in 4KiB 8KiB 16KiB 32KiB 64KiB 128KiB 256KiB 512KiB; do
                hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size="${size}"
            done
            hyperve storage unset "${pool15}" volume.lvm.snapshots.chunk_size
            hyperve storage volume create "${pool15}" chunkvol
            hyperve storage volume snapshot create "${pool15}" chunkvol snap0
            [ "$(lvs --noheadings --nosuffix --units k -o chunk_size "${pool15}/custom_default_chunkvol-snap0" | tr -d ' ')" = "4.00" ]
            hyperve storage set "${pool15}" volume.lvm.snapshots.chunk_size=64KiB
            hyperve storage volume snapshot create "${pool15}" chunkvol snap1
            [ "$(lvs --noheadings --nosuffix --units k -o chunk_size "${pool15}/custom_default_chunkvol-snap1" | tr -d ' ')" = "64.00" ]
            hyperve storage volume set "${pool15}" chunkvol lvm.snapshots.chunk_size=128KiB
            hyperve storage volume snapshot create "${pool15}" chunkvol snap2
            [ "$(lvs --noheadings --nosuffix --units k -o chunk_size "${pool15}/custom_default_chunkvol-snap2" | tr -d ' ')" = "128.00" ]
            hyperve storage volume snapshot restore "${pool15}" chunkvol snap1
            hyperve storage volume delete "${pool15}" chunkvol
            hyperve storage unset "${pool15}" volume.lvm.snapshots.chunk_size
        fi

        if [ "$hyperve_backend" = "zfs" ]; then
            hyperve launch testimage c13pool7 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool7"
            hyperve launch testimage c14pool7 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool7"

            hyperve launch testimage c15pool8 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool8"
            hyperve launch testimage c16pool8 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool8"

            hyperve launch testimage c17pool9 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool9"
            hyperve launch testimage c18pool9 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool9"

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7 c13pool7 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7 c14pool7 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8 c15pool8 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8 c16pool8 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9 c17pool9 testDevice

            hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice
            hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice /opt
            ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice2 /opt || false
            hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9 testDevice
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9 c18pool9-renamed
            hyperve storage volume rename "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9-renamed c18pool9
        fi

        if [ "$hyperve_backend" = "zfs" ]; then
            hyperve delete -f c1pool1
            hyperve delete -f c3pool1

            hyperve delete -f c4pool2
            hyperve delete -f c2pool2

            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2
        fi

        if [ "$hyperve_backend" = "btrfs" ]; then
            hyperve delete -f c5pool3
            hyperve delete -f c7pool3

            hyperve delete -f c8pool4
            hyperve delete -f c6pool4

            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c5pool3
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c6pool4
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool3" c7pool3
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" c8pool4
        fi

        hyperve delete -f c9pool5
        hyperve delete -f c11pool5

        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c9pool5
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c11pool5
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool5" c12pool5

        if [ "$hyperve_backend" = "lvm" ]; then
            hyperve delete -f c1pool6
            hyperve delete -f c2pool6
            hyperve delete -f c10pool6
            hyperve delete -f c12pool6

            hyperve delete -f c10pool11
            hyperve delete -f c12pool11

            hyperve delete -f c10pool12
            hyperve delete -f c12pool12

            hyperve delete -f c10pool13
            hyperve delete -f c12pool13

            hyperve delete -f c10pool14
            hyperve delete -f c12pool14

            hyperve delete -f c10pool15
            hyperve delete -f c12pool15

            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c10pool6
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool6" c12pool6
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c10pool11
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool11" c12pool11
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c10pool12
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool12" c12pool12
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c10pool13
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool13" c12pool13
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c10pool14
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" c12pool14
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c10pool15
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" c12pool15
        fi

        if [ "$hyperve_backend" = "zfs" ]; then
            hyperve delete -f c13pool7
            hyperve delete -f c14pool7

            hyperve delete -f c15pool8
            hyperve delete -f c16pool8

            hyperve delete -f c17pool9
            hyperve delete -f c18pool9

            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c13pool7
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool7" c14pool7
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c15pool8
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool8" c16pool8
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c17pool9
            hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool9" c18pool9
        fi

        hyperve image delete testimage

        if [ "$hyperve_backend" = "zfs" ]; then
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool7"
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool8"
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool9"
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_4}" "${loop_device_4}"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
        fi

        if [ "$hyperve_backend" = "btrfs" ]; then
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool4"
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_2}" "${loop_device_2}"
        fi

        if [ "$hyperve_backend" = "lvm" ]; then
            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool6"
            # shellcheck disable=SC2154
            pvremove -ff "${loop_device_3}" || true
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_3}" "${loop_device_3}"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool11"
            # shellcheck disable=SC2154
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-pool11-test_vg_2" || true
            pvremove -ff "${loop_device_6}" || true
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_6}" "${loop_device_6}"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool12"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-pool12-test_vg_3" || true
            pvremove -ff "${loop_device_7}" || true
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_7}" "${loop_device_7}"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool13"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-pool13-test_vg_4" || true
            pvremove -ff "${loop_device_8}" || true
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_8}" "${loop_device_8}"

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool14"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-pool14" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool15" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool16"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool16" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool17"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool17" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool18"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool18" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool19"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool19" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool20"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool20" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool21"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool21" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool22"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool22" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool23"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool23" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool24"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool24" || true

            hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-lvm-pool-config-pool25"
            vgremove -ff "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-pool25" || true
        fi
    )

    # Test applying quota (expected size ranges are in KiB and have an allowable range to account for allocation variations).
    QUOTA1="400MiB"
    rootMinKiB1="320000"
    rootMaxKiB1="450000"

    QUOTA2="800MiB"
    rootMinKiB2="720000"
    rootMaxKiB2="850000"

    if [ "$hyperve_backend" != "dir" ]; then
        hyperve launch testimage quota1
        rootOrigSizeKiB=$(hyperve exec quota1 -- df -P / | tail -n1 | awk '{print $2}')
        rootOrigMinSizeKiB=$((rootOrigSizeKiB - 2000))
        rootOrigMaxSizeKiB=$((rootOrigSizeKiB + 2000))

        hyperve profile device set default root size "${QUOTA1}"
        hyperve stop -f quota1
        hyperve start quota1

        # BTRFS quota isn't accessible with the df tool.
        if [ "$hyperve_backend" != "btrfs" ]; then
            rootSizeKiB=$(hyperve exec quota1 -- df -P / | tail -n1 | awk '{print $2}')
            if [ "$rootSizeKiB" -gt "$rootMaxKiB1" ] || [ "$rootSizeKiB" -lt "$rootMinKiB1" ]; then
                echo "root size not within quota range"
                false
            fi
        fi

        hyperve launch testimage quota2
        hyperve stop -f quota2
        hyperve start quota2

        hyperve init testimage quota3
        hyperve start quota3

        hyperve profile device set default root size "${QUOTA2}"

        hyperve stop -f quota1
        hyperve start quota1

        hyperve stop -f quota2
        hyperve start quota2
        if [ "$hyperve_backend" != "btrfs" ]; then
            rootSizeKiB=$(hyperve exec quota2 -- df -P / | tail -n1 | awk '{print $2}')
            if [ "$rootSizeKiB" -gt "$rootMaxKiB2" ] || [ "$rootSizeKiB" -lt "$rootMinKiB2" ]; then
                echo "root size not within quota range"
                false
            fi
        fi

        hyperve stop -f quota3
        hyperve start quota3

        hyperve profile device unset default root size

        # Only ZFS supports hot quota changes (LVM requires a reboot).
        if [ "$hyperve_backend" = "zfs" ]; then
            rootSizeKiB=$(hyperve exec quota1 -- df -P / | tail -n1 | awk '{print $2}')
            if [ "$rootSizeKiB" -gt "$rootOrigMaxSizeKiB" ] || [ "$rootSizeKiB" -lt "$rootOrigMinSizeKiB" ]; then
                echo "original root size not restored"
                false
            fi
        fi

        hyperve stop -f quota1
        hyperve start quota1
        if [ "$hyperve_backend" = "zfs" ]; then
            rootSizeKiB=$(hyperve exec quota1 -- df -P / | tail -n1 | awk '{print $2}')
            if [ "$rootSizeKiB" -gt "$rootOrigMaxSizeKiB" ] || [ "$rootSizeKiB" -lt "$rootOrigMinSizeKiB" ]; then
                echo "original root size not restored"
                false
            fi
        fi

        hyperve stop -f quota2
        hyperve start quota2

        hyperve stop -f quota3
        hyperve start quota3

        hyperve delete -f quota1
        hyperve delete -f quota2
        hyperve delete -f quota3
    fi

    if [ "${hyperve_backend}" = "btrfs" ]; then
        # shellcheck disable=SC2031
        pool_name="hypervetest-$(basename "${HYPERVE_DIR}")-quota"

        # shellcheck disable=SC1009
        hyperve storage create "${pool_name}" btrfs

        # Import image into default storage pool.
        ensure_import_testimage

        # Launch container.
        hyperve launch -s "${pool_name}" testimage c1

        # Disable quotas. The usage should be 0.
        # shellcheck disable=SC2031
        btrfs quota disable "${HYPERVE_DIR}/storage-pools/${pool_name}"
        usage=$(hyperve query /1.0/instances/c1/state | jq '.disk.root.usage')
        [ "${usage}" = "-1" ]

        # Enable quotas. The usage should then be > 0.
        # shellcheck disable=SC2031
        btrfs quota enable "${HYPERVE_DIR}/storage-pools/${pool_name}"
        usage=$(hyperve query /1.0/instances/c1/state | jq '.disk.root.usage')
        [ "${usage}" -gt 0 ]

        # Clean up everything.
        hyperve rm -f c1
        hyperve storage delete "${pool_name}"
    fi

    # Test removing storage pools only containing image volumes
    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool26"
    if [ "${hyperve_backend}" = "linstor" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" linstor.resource_group.place_count=1
    elif [ "${hyperve_backend}" = "truenas" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" "$(truenas_source)/$(basename "${HYPERVE_DIR}")-pool26" "$(truenas_config)" "$(truenas_allow_insecure)" "$(truenas_api_key)"
    else
        hyperve storage create "$storage_pool" "$hyperve_backend"
    fi
    hyperve init -s "${storage_pool}" testimage c1
    # The storage pool will not be removed since it has c1 attached to it
    ! hyperve storage delete "${storage_pool}" || false
    hyperve delete c1
    # The storage pool will be deleted since the testimage is also attached to
    # the default pool
    hyperve storage delete "${storage_pool}"
    hyperve image show testimage

    # Test storage pool resize
    if [ "${hyperve_backend}" = "btrfs" ] || [ "${hyperve_backend}" = "lvm" ] || [ "${hyperve_backend}" = "zfs" ]; then
        # shellcheck disable=SC1009
        pool_name="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        hyperve storage create "${pool_name}" "${hyperve_backend}" size=1GiB

        hyperve launch testimage c1 -s "${pool_name}"

        expected_size=1073741824
        # +/- 5% of the expected size
        expected_size_min=1020054732
        expected_size_max=1127428916

        # Check pool file size
        [ "$(stat --format="%s" "${HYPERVE_DIR}/disks/${pool_name}.img")" = "${expected_size}" ]

        if [ "${hyperve_backend}" = "btrfs" ]; then
            actual_size="$(btrfs filesystem show --raw "${HYPERVE_DIR}/disks/${pool_name}.img" | awk '/devid/{print $4}')"
        elif [ "${hyperve_backend}" = "lvm" ]; then
            actual_size="$(lvs --noheadings --nosuffix --units b --options='lv_size' "hypervetest-$(basename "${HYPERVE_DIR}")/HyperVEThinPool")"
        elif [ "${hyperve_backend}" = "zfs" ]; then
            actual_size="$(zpool list -Hp "${pool_name}" | awk '{print $2}')"
        fi

        # Check that pool size is within the expected range
        [ "${actual_size}" -ge "${expected_size_min}" ] || [ "${actual_size}" -le "${expected_size_max}" ]

        # Grow pool
        hyperve storage set "${pool_name}" size=2GiB

        expected_size=2147483648
        # +/- 5% of the expected size
        expected_size_min=2040109465
        expected_size_max=2254857831

        # Check pool file size
        [ "$(stat --format="%s" "${HYPERVE_DIR}/disks/${pool_name}.img")" = "${expected_size}" ]

        if [ "${hyperve_backend}" = "btrfs" ]; then
            actual_size="$(btrfs filesystem show --raw "${HYPERVE_DIR}/disks/${pool_name}.img" | awk '/devid/{print $4}')"
        elif [ "${hyperve_backend}" = "lvm" ]; then
            actual_size="$(lvs --noheadings --nosuffix --units b --options='lv_size' "hypervetest-$(basename "${HYPERVE_DIR}")/HyperVEThinPool")"
        elif [ "${hyperve_backend}" = "zfs" ]; then
            actual_size="$(zpool list -Hp "${pool_name}" | awk '{print $2}')"
        fi

        # Check that pool size is within the expected range
        [ "${actual_size}" -ge "${expected_size_min}" ] || [ "${actual_size}" -le "${expected_size_max}" ]

        # Shrinking the pool should fail
        ! hyperve storage set "${pool_name}" size=1GiB || false

        # Ensure the pool is still usable after resizing by launching an instance
        hyperve launch testimage c2 -s "${pool_name}"

        hyperve rm -f c1 c2
        hyperve storage rm "${pool_name}"
    fi

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
