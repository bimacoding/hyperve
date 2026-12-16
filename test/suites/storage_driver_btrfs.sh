test_storage_driver_btrfs() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "btrfs" ]; then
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
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" btrfs
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" btrfs

        # btrfs.compression: "none" applies nodatacow to block volumes, a real
        # algorithm compresses instead, and it is accepted as a pool-wide
        # volume default.
        compPool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        compPath="${HYPERVE_DIR}/storage-pools/${compPool}/custom"

        hyperve storage volume create "${compPool}" vol-nocow --type=block size=32MiB btrfs.compression=none
        lsattr -d "${compPath}/default_vol-nocow" | awk '{print $1}' | grep -q "C"

        hyperve storage volume create "${compPool}" vol-zstd --type=block size=32MiB btrfs.compression=zstd
        lsattr -d "${compPath}/default_vol-zstd" | awk '{print $1}' | grep -q "c"

        hyperve storage set "${compPool}" volume.btrfs.compression=none
        hyperve storage volume create "${compPool}" vol-default --type=block size=32MiB
        lsattr -d "${compPath}/default_vol-default" | awk '{print $1}' | grep -q "C"
        hyperve storage unset "${compPool}" volume.btrfs.compression

        hyperve storage volume delete "${compPool}" vol-nocow
        hyperve storage volume delete "${compPool}" vol-zstd
        hyperve storage volume delete "${compPool}" vol-default

        # Set default storage pool for image import.
        hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Import image into default storage pool.
        ensure_import_testimage

        # btrfs.compression set on an instance is honored even when the root volume
        # is created from an optimized image snapshot rather than a fresh volume.
        hyperve init testimage c-comp-none -d root,initial.btrfs.compression=none
        btrfs property get "${HYPERVE_DIR}/storage-pools/${compPool}/containers/c-comp-none" compression | grep -q "compression=none"
        hyperve delete c-comp-none

        # Create first container in pool1 with subvolumes.
        hyperve launch testimage c1pool1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Snapshot without any subvolumes (to test missing subvolume parent origin is handled).
        hyperve snapshot create c1pool1 snap0

        # Create some subvolumes and populate with test files. Mark the intermedia subvolume as read only.
        OWNER="$(stat -c %u:%g "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs")"
        btrfs subvolume create "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a"
        chown "${OWNER}" "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a"
        btrfs subvolume create "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b"
        chown "${OWNER}" "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b"
        btrfs subvolume create "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b/c"
        chown "${OWNER}" "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b/c"
        hyperve exec c1pool1 -- touch /a/a1.txt
        hyperve exec c1pool1 -- touch /a/b/b1.txt
        hyperve exec c1pool1 -- touch /a/b/c/c1.txt
        btrfs property set "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b" ro true

        # Snapshot again now subvolumes exist.
        hyperve snapshot create c1pool1 snap1

        # Add some more files to subvolumes
        btrfs property set "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b" ro false
        hyperve exec c1pool1 -- touch /a/a2.txt
        hyperve exec c1pool1 -- touch /a/b/b2.txt
        hyperve exec c1pool1 -- touch /a/b/c/c2.txt
        btrfs property set "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b" ro true
        hyperve snapshot create c1pool1 snap2

        # Copy container to other BTRFS storage pool (will use migration subsystem).
        hyperve copy c1pool1 c1pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        hyperve start c1pool2
        hyperve exec c1pool2 -- stat /a/a2.txt
        hyperve exec c1pool2 -- stat /a/b/b2.txt
        hyperve exec c1pool2 -- stat /a/b/c/c2.txt

        # Test readonly property has been propagated.
        hyperve exec c1pool2 -- touch /a/w.txt
        ! hyperve exec c1pool2 -- touch /a/b/w.txt || false
        hyperve exec c1pool2 -- touch /a/b/c/w.txt

        # Restore copied snapshot and check it is correct.
        hyperve snapshot restore c1pool2 snap1
        hyperve exec c1pool2 -- stat /a/a1.txt
        hyperve exec c1pool2 -- stat /a/b/b1.txt
        hyperve exec c1pool2 -- stat /a/b/c/c1.txt
        ! hyperve exec c1pool2 -- stat /a/a2.txt || false
        ! hyperve exec c1pool2 -- stat /a/b/b2.txt || false
        ! hyperve exec c1pool2 -- stat /a/b/c/c2.txt || false

        # Test readonly property has been propagated in snapshot.
        hyperve exec c1pool2 -- touch /a/w.txt
        ! hyperve exec c1pool2 -- touch /a/b/w.txt || false
        hyperve exec c1pool2 -- touch /a/b/c/w.txt
        hyperve delete -f c1pool2

        # Copy snapshot to as a new instance on different pool.
        hyperve copy c1pool1/snap1 c1pool2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        hyperve start c1pool2
        hyperve exec c1pool2 -- stat /a/a1.txt
        hyperve exec c1pool2 -- stat /a/b/b1.txt
        hyperve exec c1pool2 -- stat /a/b/c/c1.txt
        ! hyperve exec c1pool2 -- stat /a/a2.txt || false
        ! hyperve exec c1pool2 -- stat /a/b/b2.txt || false
        ! hyperve exec c1pool2 -- stat /a/b/c/c2.txt || false

        # Test readonly property has been propagated in snapshot.
        hyperve exec c1pool2 -- touch /a/w.txt
        ! hyperve exec c1pool2 -- touch /a/b/w.txt || false
        hyperve exec c1pool2 -- touch /a/b/c/w.txt
        hyperve delete -f c1pool2

        # Delete /a in c1pool1 and restore snap 1.
        btrfs property set "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b" ro false
        btrfs subvol delete "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b/c"
        btrfs subvol delete "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a/b"
        btrfs subvol delete "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-pool1/containers/c1pool1/rootfs/a"
        hyperve snapshot restore c1pool1 snap1
        hyperve exec c1pool1 -- stat /a/a1.txt
        hyperve exec c1pool1 -- stat /a/b/b1.txt
        hyperve exec c1pool1 -- stat /a/b/c/c1.txt
        hyperve exec c1pool1 -- touch /a/w.txt
        ! hyperve exec c1pool1 -- touch /a/b/w.txt || false
        hyperve exec c1pool1 -- touch /a/b/c/w.txt

        # Copy c1pool1 to same pool.
        hyperve copy c1pool1 c2pool1
        hyperve start c2pool1
        hyperve exec c2pool1 -- stat /a/a1.txt
        hyperve exec c2pool1 -- stat /a/b/b1.txt
        hyperve exec c2pool1 -- stat /a/b/c/c1.txt

        # Test readonly property has been propagated.
        hyperve exec c2pool1 -- touch /a/w.txt
        ! hyperve exec c2pool1 -- touch /a/b/w.txt || false
        hyperve exec c2pool1 -- touch /a/b/c/w.txt
        hyperve delete -f c2pool1

        # Copy snap2 of c1pool1 to same pool as separate instance.
        hyperve copy c1pool1/snap2 c2pool1
        hyperve start c2pool1
        hyperve exec c2pool1 -- stat /a/a2.txt
        hyperve exec c2pool1 -- stat /a/b/b2.txt
        hyperve exec c2pool1 -- stat /a/b/c/c2.txt

        # Test readonly property has been propagated.
        hyperve exec c2pool1 -- touch /a/w.txt
        ! hyperve exec c2pool1 -- touch /a/b/w.txt || false
        hyperve exec c2pool1 -- touch /a/b/c/w.txt
        hyperve delete -f c2pool1

        # Backup c1pool1 and test subvolumes can be restored.
        hyperve export c1pool1 "${HYPERVE_DIR}/c1pool1.tar.gz" --optimized-storage
        hyperve delete -f c1pool1
        hyperve import "${HYPERVE_DIR}/c1pool1.tar.gz"
        hyperve start c1pool1
        hyperve exec c1pool1 -- stat /a/a1.txt
        hyperve exec c1pool1 -- stat /a/b/b1.txt
        hyperve exec c1pool1 -- stat /a/b/c/c1.txt
        rm "${HYPERVE_DIR}/c1pool1.tar.gz"

        # Test readonly property has been propagated.
        hyperve exec c1pool1 -- touch /a/w.txt
        ! hyperve exec c1pool1 -- touch /a/b/w.txt || false
        hyperve exec c1pool1 -- touch /a/b/c/w.txt

        hyperve delete -f c1pool1
        hyperve profile device remove default root
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

        # Functional test: verify that btrfs.create_options are applied when creating the pool filesystem.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-btrfs-createopts" btrfs btrfs.create_options="--nodesize 8192"
        btrfs inspect-internal dump-super "$(findmnt -n -o SOURCE "${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")-btrfs-createopts")" | grep -qE "^nodesize[[:space:]]+8192"
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-btrfs-createopts"

        # Test creating storage pool from exiting btrfs subvolume
        truncate -s 200M testpool.img
        mkfs.btrfs -f testpool.img
        basepath="$(pwd)/mnt"
        mkdir -p "${basepath}"
        mount testpool.img "${basepath}"
        btrfs subvolume create "${basepath}/foo"
        btrfs subvolume create "${basepath}/foo/bar"

        # This should fail as the source itself has subvolumes.
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" btrfs source="${basepath}/foo" || false

        # This should work as the provided subvolume is empty.
        btrfs subvolume delete "${basepath}/foo/bar"
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" btrfs source="${basepath}/foo"
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        sleep 1

        umount "${basepath}"
        rmdir "${basepath}"
        rm -f testpool.img
    )

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
