test_storage_volume_initial_config() {

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "${hyperve_backend}" != "zfs" ] && [ "${hyperve_backend}" != "lvm" ] && [ "${hyperve_backend}" != "ceph" ]; then
        return
    fi

    ensure_import_testimage

    image="testimage"
    profile="profile-initial-values"
    pool=$(hyperve profile device get default root pool)

    if [ "$hyperve_backend" = "zfs" ] || [ "$hyperve_backend" = "lvm" ]; then
        pool="storage-initial-values"
        hyperve storage create "${pool}" "${hyperve_backend}" size=512MiB
    fi

    if [ "$hyperve_backend" = "zfs" ]; then
        hyperve storage set "${pool}" volume.zfs.block_mode=true
    fi

    hyperve profile create "${profile}"
    hyperve profile device add "${profile}" root disk path=/ pool="${pool}"

    hyperve storage set "${pool}" volume.size=128MiB
    hyperve storage set "${pool}" volume.block.filesystem=ext4

    # Test default configuration (without initial configuration).
    hyperve init "${image}" c --profile "${profile}"
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "ext4" ]
    hyperve rm c

    hyperve init c --empty --profile "${profile}"
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "ext4" ]
    hyperve rm c

    # Test profile initial configuration.
    hyperve profile device set "${profile}" root initial.block.filesystem=btrfs

    hyperve init "${image}" c --profile "${profile}"
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "btrfs" ]
    hyperve rm c

    hyperve init c --empty --profile "${profile}"
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "btrfs" ]
    hyperve rm c

    # Test instance initial configuration.
    hyperve init "${image}" c -s "${pool}" --no-profiles --device root,initial.block.filesystem=btrfs
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "btrfs" ]
    hyperve rm c

    hyperve init c --empty -s "${pool}" --no-profiles --device root,initial.block.filesystem=btrfs
    [ "$(hyperve storage volume get "${pool}" container/c block.filesystem)" = "btrfs" ]

    # Verify instance initial.* configuration modification.
    ! hyperve config device set c root initial.block.mount_options=noatime || false # NOK: Add new configuration.
    ! hyperve config device set c root initial.block.filesystem=xfs || false        # NOK: Modify existing configuration.
    hyperve config device set c root initial.block.filesystem=btrfs                 # OK:  No change.
    hyperve config device unset c root initial.block.filesystem                     # OK:  Remove existing configuration.
    hyperve rm c

    if [ "$hyperve_backend" = "zfs" ]; then
        # Clear profile and storage options.
        hyperve storage unset "${pool}" volume.block.filesystem
        hyperve storage unset "${pool}" volume.zfs.block_mode
        hyperve profile device unset "${profile}" root initial.block.filesystem

        # > Verify zfs.block_mode without initial configuration.

        # Verify "zfs.block_mode=true" is applied from pool configuration.
        hyperve storage set "${pool}" volume.zfs.block_mode=true

        hyperve init c --empty --profile "${profile}"
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "true" ]
        hyperve delete c --force

        # Verify "zfs.block_mode=false" is applied from pool configuration.
        hyperve storage set "${pool}" volume.zfs.block_mode=false

        hyperve init c --empty --profile "${profile}"
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "false" ]
        hyperve delete c --force

        # > Overwrite zfs.block_mode with initial configuration in profile.

        # Verify instance "initial.zfs.block_mode=true" configuration is applied.
        hyperve storage set "${pool}" volume.zfs.block_mode=false
        hyperve profile device set "${profile}" root initial.zfs.block_mode=true

        hyperve init c --empty --profile "${profile}"
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "true" ]
        hyperve delete c --force

        # Verify profile "initial.zfs.block_mode=false" configuration is applied.
        hyperve storage set "${pool}" volume.zfs.block_mode=true
        hyperve profile device set "${profile}" root initial.zfs.block_mode=false

        hyperve init c --empty --profile "${profile}"
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "false" ]
        hyperve delete c --force

        # > Verify instance overwrite of initial.* configuration.

        # Verify instance "initial.zfs.block_mode=true" configuration is applied.
        hyperve storage set "${pool}" volume.zfs.block_mode=false
        hyperve profile device set "${profile}" root initial.zfs.block_mode=false

        hyperve init c --empty --profile "${profile}" --device root,initial.zfs.block_mode=true
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "true" ]
        hyperve delete c --force

        # Verify instance "initial.zfs.block_mode=false" configuration is applied.
        hyperve storage set "${pool}" volume.zfs.block_mode=true
        hyperve profile device set "${profile}" root initial.zfs.block_mode=true

        hyperve init c --empty --profile "${profile}" --device root,initial.zfs.block_mode=false
        [ "$(hyperve storage volume get "${pool}" container/c zfs.block_mode)" = "false" ]
        hyperve delete c --force

        # > Verify initial.zfs.blocksize configuration.

        # Custom blocksize.
        hyperve init "${image}" c --no-profiles --storage "${pool}" --device root,initial.zfs.blocksize=64KiB
        [ "$(hyperve storage volume get "${pool}" container/c zfs.blocksize)" = "64KiB" ]
        [ "$(zfs get volblocksize "${pool}/containers/c" -H -o value)" = "64K" ]
        hyperve delete c --force

        # Custom blocksize that exceeds maximum allowed blocksize.
        hyperve init "${image}" c --no-profiles --storage "${pool}" --device root,initial.zfs.blocksize=512KiB
        [ "$(hyperve storage volume get "${pool}" container/c zfs.blocksize)" = "512KiB" ]
        [ "$(zfs get volblocksize "${pool}/containers/c" -H -o value)" = "128K" ]
        hyperve delete c --force
    fi

    # Test initial owner of a custom volume configuration options.
    hyperve storage volume create "${pool}" testvolume1
    hyperve storage volume create "${pool}" testvolume2 initial.uid=101 initial.gid=101 initial.mode=0700

    hyperve launch testimage c

    hyperve storage volume attach "${pool}" testvolume1 c testvolume1 /testvolume1
    hyperve storage volume attach "${pool}" testvolume2 c testvolume2 /testvolume2

    [ "$(hyperve exec c -- stat -c %u:%g /testvolume1)" = "0:0" ]
    [ "$(hyperve exec c -- stat -c %a /testvolume1)" = "711" ]
    [ "$(hyperve exec c -- stat -c %u:%g /testvolume2)" = "101:101" ]
    [ "$(hyperve exec c -- stat -c %a /testvolume2)" = "700" ]

    hyperve storage volume detach "${pool}" testvolume1 c
    hyperve storage volume detach "${pool}" testvolume2 c

    hyperve delete c --force

    hyperve storage volume delete "${pool}" testvolume1
    hyperve storage volume delete "${pool}" testvolume2

    # Cleanup
    hyperve profile delete "${profile}"

    if [ "$hyperve_backend" = "zfs" ] || [ "$hyperve_backend" = "lvm" ]; then
        hyperve storage delete "${pool}"
    fi
}
