test_storage_driver_ceph() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "ceph" ]; then
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        # shellcheck disable=SC1009
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" ceph volume.size=25MiB ceph.osd.pg_num=16

        # Set default storage pool for image import.
        hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Import image into default storage pool.
        ensure_import_testimage

        # create osd pool
        ceph --cluster "${HYPERVE_CEPH_CLUSTER}" osd pool create "hypervetest-$(basename "${HYPERVE_DIR}")-existing-osd-pool" 1

        # Let HyperVE use an already existing osd pool.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" ceph source="hypervetest-$(basename "${HYPERVE_DIR}")-existing-osd-pool" volume.size=25MiB ceph.osd.pg_num=16

        # Test that no invalid ceph storage pool configuration keys can be set.
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-ceph-pool-config" ceph lvm.thinpool_name=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-ceph-pool-config" ceph lvm.use_thinpool=false || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-ceph-pool-config" ceph lvm.vg_name=bla || false

        # Test that all valid ceph storage pool configuration keys can be set.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-ceph-pool-config" ceph volume.block.filesystem=ext4 volume.block.mount_options=discard volume.size=25MiB ceph.rbd.clone_copy=true ceph.osd.pg_num=16
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-ceph-pool-config"

        # Muck around with some containers on various pools.
        hyperve init testimage c1pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c1pool1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        hyperve init testimage c2pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        hyperve list -c b c2pool2 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

        hyperve launch testimage c3pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c3pool1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        hyperve launch testimage c4pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        hyperve list -c b c4pool2 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

        hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" volume.block.filesystem xfs
        # xfs is unhappy with block devices < 300 MiB. It seems to calculate the
        # ag{count,size} parameters wrong and/or sets the data area too big.
        hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" volume.size 300MiB
        hyperve init testimage c5pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Test whether dependency tracking is working correctly. We should be able
        # to create a container, copy it, which leads to a dependency relation
        # between the source container's storage volume and the copied container's
        # storage volume. Now, we delete the source container which will trigger a
        # rename operation and not an actual delete operation. Now we create a
        # container of the same name as the source container again, create a copy of
        # it to introduce another dependency relation. Now we delete the source
        # container again. This should work. If it doesn't it means the rename
        # operation tries to map the two source to the same name.
        hyperve init testimage a -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve copy a b
        hyperve delete a
        hyperve init testimage a -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve copy a c
        hyperve delete a
        hyperve delete b
        hyperve delete c

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1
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

        hyperve delete -f c1pool1
        hyperve delete -f c3pool1
        hyperve delete -f c5pool1

        hyperve delete -f c4pool2
        hyperve delete -f c2pool2

        hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 size 500MiB
        hyperve storage volume unset "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1 size

        # Functional test: verify that block.create_options are applied to the volume's filesystem.
        hyperve launch testimage c6pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c6pool1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" ext4 c6pool1 volume
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" ext4 c6pool1 pool
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" xfs c6pool1 volume
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" xfs c6pool1 pool
        hyperve delete -f c6pool1

        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1pool1
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2pool2
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c3pool1
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" c4pool2

        hyperve image delete testimage
        hyperve profile device remove default root
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        ceph --cluster "${HYPERVE_CEPH_CLUSTER}" osd pool rm "hypervetest-$(basename "${HYPERVE_DIR}")-existing-osd-pool" "hypervetest-$(basename "${HYPERVE_DIR}")-existing-osd-pool" --yes-i-really-really-mean-it
    )

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}

test_storage_driver_ceph_librbd() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    # shellcheck disable=SC2031
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "ceph" ]; then
        return
    fi

    if ! command -v qemu-nbd > /dev/null 2>&1 || ! qemu-img --help | grep -qw rbd; then
        echo "==> SKIP: qemu-nbd with librbd support needed"
        export TEST_UNMET_REQUIREMENT="qemu-nbd with librbd support needed"
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        poolName="hypervetest-$(basename "${HYPERVE_DIR}")-librbd"

        hyperve storage create "${poolName}" ceph ceph.rbd.backend=librbd volume.size=25MiB ceph.osd.pg_num=16
        hyperve profile device add default root disk path="/" pool="${poolName}"
        ensure_import_testimage

        # Image unpack and the container rootfs both go through qemu-nbd.
        hyperve launch testimage c1
        findmnt -n -o SOURCE "${HYPERVE_DIR}/storage-pools/${poolName}/containers/c1" | grep -q "^/dev/nbd"
        pgrep -af "qemu-nbd.*rbd:${poolName}/"

        # Custom volumes.
        hyperve storage volume create "${poolName}" vol1
        hyperve storage volume attach "${poolName}" vol1 c1 vol1 /mnt
        findmnt -n -o SOURCE "${HYPERVE_DIR}/storage-pools/${poolName}/custom/default_vol1" | grep -q "^/dev/nbd"
        hyperve exec c1 -- sh -c "echo foo > /mnt/foo"
        hyperve storage volume snapshot create "${poolName}" vol1 snap0
        hyperve exec c1 -- rm /mnt/foo
        hyperve storage volume detach "${poolName}" vol1 c1
        hyperve storage volume snapshot restore "${poolName}" vol1 snap0
        hyperve storage volume attach "${poolName}" vol1 c1 vol1 /mnt
        hyperve exec c1 -- cat /mnt/foo | grep -Fx foo
        hyperve storage volume detach "${poolName}" vol1 c1

        # Snapshots and copies.
        hyperve exec c1 -- touch /root/foo
        hyperve snapshot create c1 snap0
        hyperve exec c1 -- rm /root/foo
        hyperve snapshot restore c1 snap0
        hyperve exec c1 -- test -e /root/foo
        hyperve copy c1 c2
        hyperve start c2
        hyperve exec c2 -- test -e /root/foo
        hyperve copy c1/snap0 c3
        hyperve start c3
        hyperve exec c3 -- test -e /root/foo

        # Export mounts snapshots read-only.
        hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
        hyperve import "${HYPERVE_DIR}/c1.tar.gz" c4 --copy
        hyperve start c4
        hyperve exec c4 -- test -e /root/foo

        # Stopping releases the NBD devices.
        hyperve stop -f c1 c2 c3 c4
        ! pgrep -af "qemu-nbd.*rbd:${poolName}/" || false
        hyperve start c1
        hyperve exec c1 -- test -e /root/foo

        hyperve delete -f c1 c2 c3 c4
        hyperve storage volume delete "${poolName}" vol1
        hyperve image delete testimage
        hyperve profile device remove default root
        hyperve storage delete "${poolName}"
        ! pgrep -af "qemu-nbd.*rbd:${poolName}/" || false
    )

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
