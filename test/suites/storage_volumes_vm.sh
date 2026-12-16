test_storage_volumes_vm() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return
    fi

    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    if ! command -v genisoimage > /dev/null 2>&1; then
        echo "==> SKIP: genisoimage needed to create ISO volumes"
        export TEST_UNMET_REQUIREMENT="genisoimage needed to create ISO volumes"
        return
    fi

    poolDriverList="${HYPERVE_VM_STORAGE_DRIVERS:-dir btrfs lvm lvm-thin zfs ceph linstor}"

    hyperve network create hypervebr0
    hyperve project create test-volumes -c features.images=false
    hyperve project switch test-volumes
    hyperve profile device add default eth0 nic network=hypervebr0 name=eth0

    # Use non-shared memory so the VMs can get transparent huge pages.
    hyperve profile set default security.nesting=true

    poolName="vmpool$$"
    copyPoolName="vmcopy$$"
    hyperve storage create "${copyPoolName}" dir
    hyperve project create test-volumes-nostorage -c features.images=false -c features.storage.volumes=false

    for poolDriver in ${poolDriverList}; do
        if ! storage_backend_available "${poolDriver%%-*}"; then
            # Fail when an explicitly requested driver isn't available.
            if [ -n "${HYPERVE_VM_STORAGE_DRIVERS:-}" ]; then
                echo "==> FAIL: Storage driver ${poolDriver} not available"
                false
            fi

            echo "==> Skipping driver ${poolDriver} (not available)"
            continue
        fi

        echo "==> Create storage pool using driver ${poolDriver}"
        if [ "${poolDriver}" = "linstor" ]; then
            linstor_preconfigure "${HYPERVE_DIR}"
        fi

        if [ "${poolDriver}" = "dir" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" volume.size=5GB
        elif [ "${poolDriver}" = "ceph" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" source="${poolName}" volume.size=5GB
        elif [ "${poolDriver}" = "ceph-librbd" ]; then
            hyperve storage create "${poolName}" ceph source="${poolName}" ceph.rbd.backend=librbd volume.size=5GB
        elif [ "${poolDriver}" = "linstor" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" linstor.resource_group.place_count=1 volume.size=5GB
        elif [ "${poolDriver}" = "lvm" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" size=40GiB lvm.use_thinpool=false volume.size=5GB
        elif [ "${poolDriver}" = "lvm-thin" ]; then
            hyperve storage create "${poolName}" lvm size=20GiB volume.size=5GB
        else
            hyperve storage create "${poolName}" "${poolDriver}" size=20GB volume.size=5GB
        fi

        echo "==> Create VM"
        hyperve init images:debian/13 v1 --vm -s "${poolName}"
        hyperve init images:debian/13 v2 --vm -s "${poolName}"

        echo "==> Create custom block volume and attach it to VM"
        hyperve storage volume create "${poolName}" vol1 --type=block size=10MB
        hyperve storage volume attach "${poolName}" vol1 v1

        echo "==> Create custom volume and attach it to VM"
        hyperve storage volume create "${poolName}" vol4 size=10MB
        hyperve storage volume attach "${poolName}" vol4 v1 foo /foo

        echo "==> Start VM and add content to custom block volume"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        # Retry the mkfs as the by-id device links are created asynchronously at boot.
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do mkfs.ext4 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol1 && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; cat /proc/mounts; exit 1'
        hyperve exec v1 -- /bin/sh -c "mount /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol1 /mnt && echo foo > /mnt/bar && umount /mnt"

        echo "==> Create a persistent bitmap on the VM and its dependent volume"
        hyperve storage volume create "${poolName}" vol7 --type=block size=10MB
        hyperve config device add v1 vol7 disk pool="${poolName}" source=vol7 dependent=true
        hyperve low-level bitmaps create v1 bm1 --persistent
        hyperve storage volume bitmap list "${poolName}" virtual-machine/v1 -f csv -c n | grep -xF bm1
        hyperve storage volume bitmap list "${poolName}" vol7 -f csv -c n | grep -xF bm1
        ! hyperve storage volume bitmap list "${poolName}" vol1 -f csv -c n | grep -xF bm1 || false

        echo "==> Check the bitmap survives a restart"
        hyperve stop v1
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve storage volume bitmap list "${poolName}" virtual-machine/v1 -f csv -c n | grep -xF bm1
        hyperve storage volume bitmap list "${poolName}" vol7 -f csv -c n | grep -xF bm1

        echo "==> Detach the dependent volume from the running VM"
        hyperve config device remove v1 vol7
        hyperve storage volume delete "${poolName}" vol7

        echo "==> Check a volume following its VM can only be attached to one instance"
        hyperve storage volume set "${poolName}" vol4 migration.follow_instance=true
        ! hyperve storage volume attach "${poolName}" vol4 v2 foo /foo || false
        hyperve storage volume unset "${poolName}" vol4 migration.follow_instance

        echo "==> Stop VM and detach custom volumes"
        hyperve stop -f v1
        hyperve storage volume detach "${poolName}" vol1 v1
        hyperve storage volume detach "${poolName}" vol4 v1

        echo "==> Backup custom block volume"
        hyperve storage volume export "${poolName}" vol1 "${TEST_DIR}/vol1.tar.gz"
        hyperve storage volume export "${poolName}" vol1 "${TEST_DIR}/vol1-optimized.tar.gz" --optimized-storage

        echo "==> Import custom block volume"
        hyperve storage volume import "${poolName}" "${TEST_DIR}/vol1.tar.gz" vol2
        hyperve storage volume import "${poolName}" "${TEST_DIR}/vol1-optimized.tar.gz" vol3
        rm "${TEST_DIR}/vol1.tar.gz"
        rm "${TEST_DIR}/vol1-optimized.tar.gz"

        echo "==> Import custom ISO volume"
        tmp_iso_dir="$(mktemp -d -p "${TEST_DIR}" XXX)"
        echo foo > "${tmp_iso_dir}/foo"
        genisoimage -o "${TEST_DIR}/vol5.iso" "${tmp_iso_dir}"
        rm -f "${tmp_iso_dir}/foo"
        echo bar > "${tmp_iso_dir}/bar"
        genisoimage -o "${TEST_DIR}/vol6.iso" "${tmp_iso_dir}"
        rm -rf "${tmp_iso_dir}"
        hyperve storage volume import "${poolName}" "${TEST_DIR}/vol5.iso" vol5
        hyperve storage volume import "${poolName}" "${TEST_DIR}/vol6.iso" vol6
        rm -f "${TEST_DIR}/vol5.iso" "${TEST_DIR}/vol6.iso"

        echo "==> Attach custom block volumes to VM"
        # Both volumes can be attached at the same time.
        hyperve storage volume attach "${poolName}" vol2 v1
        hyperve storage volume attach "${poolName}" vol3 v1

        echo "==> Attach custom ISO volumes to VM"
        hyperve storage volume attach "${poolName}" vol5 v1
        hyperve storage volume attach "${poolName}" vol6 v1
        hyperve storage volume attach "${poolName}" vol5 v2
        hyperve storage volume attach "${poolName}" vol6 v2

        echo "==> Start VM and check content"
        hyperve start v1
        hyperve start v2
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve wait v2 agent --timeout=90 --interval=1

        # Wait for the devices to be mountable as the by-id device links are created asynchronously at boot.
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do mount /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol2 /mnt && umount /mnt && mount /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol3 /mnt && umount /mnt && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; cat /proc/mounts; exit 1'
        # shellcheck disable=2016
        hyperve exec v2 -- /bin/sh -c 'for i in \$(seq 30); do mount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_vol5 /mnt && umount /mnt && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; cat /proc/mounts; exit 1'

        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol2 /mnt && [ \$(cat /mnt/bar) = foo ] && umount /mnt'
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol3 /mnt && [ \$(cat /mnt/bar) = foo ] && umount /mnt'

        # mount ISOs and check content
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_vol5 /mnt && [ \$(cat /mnt/foo) = foo ] && ! touch /mnt/foo && umount /mnt'
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_vol6 /mnt && [ \$(cat /mnt/bar) = bar ] && ! touch /mnt/bar && umount /mnt'

        # concurrent readonly ISO mounts
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_vol5 /mnt && [ \$(cat /mnt/foo) = foo ] && ! touch /mnt/foo'
        # shellcheck disable=2016
        hyperve exec v2 -- /bin/sh -c 'mount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_vol5 /mnt && [ \$(cat /mnt/foo) = foo ] && ! touch /mnt/foo'
        hyperve exec v1 -- umount /mnt
        hyperve exec v2 -- umount /mnt

        echo "==> Detaching volumes"
        hyperve stop -f v1
        hyperve delete -f v2
        hyperve storage volume detach "${poolName}" vol2 v1
        hyperve storage volume detach "${poolName}" vol3 v1
        hyperve storage volume detach "${poolName}" vol6 v1

        echo "==> Publishing VM to image"
        # Daemon storage volumes aren't allowed on clustered storage pools.
        if [ "${poolDriver}" != "ceph" ] && [ "${poolDriver}" != "ceph-librbd" ] && [ "${poolDriver}" != "linstor" ]; then
            hyperve storage volume create "${poolName}" images --project=default
            hyperve config set storage.images_volume "${poolName}"/images
        fi

        hyperve publish v1 --alias v1image
        hyperve launch v1image v2 -s "${poolName}"
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve delete v2 -f
        hyperve image delete v1image

        if [ "${poolDriver}" != "ceph" ] && [ "${poolDriver}" != "ceph-librbd" ] && [ "${poolDriver}" != "linstor" ]; then
            hyperve config unset storage.images_volume
            hyperve storage volume delete "${poolName}" images --project=default
        fi

        echo "==> Copy a VM with snapshots and a dependent volume to another pool and project"
        hyperve init images:debian/13 v3 --vm -s "${poolName}" --project test-volumes-nostorage
        hyperve storage volume create "${poolName}" vol8 --type=block size=10MB --project test-volumes-nostorage
        hyperve config device add v3 vol8 disk pool="${poolName}" source=vol8 dependent=true --project test-volumes-nostorage
        hyperve snapshot create v3 --project test-volumes-nostorage
        hyperve copy v3 v4 -s "${copyPoolName}" -d vol8,source=vol8-copy --project test-volumes-nostorage
        hyperve copy v3 v3 -s "${copyPoolName}" --project test-volumes-nostorage --target-project test-volumes
        hyperve snapshot create v3 --project test-volumes-nostorage
        hyperve copy v3 v3 -s "${copyPoolName}" --project test-volumes-nostorage --target-project test-volumes --refresh
        hyperve snapshot show v3 snap1
        hyperve delete v3
        hyperve delete v3 v4 --project test-volumes-nostorage

        echo "==> Deleting VM"
        hyperve rm v1

        echo "==> Deleting storage pool and volumes"
        hyperve storage volume rm "${poolName}" vol1
        hyperve storage volume rm "${poolName}" vol2
        hyperve storage volume rm "${poolName}" vol3
        hyperve storage volume rm "${poolName}" vol4
        hyperve storage volume rm "${poolName}" vol5
        hyperve storage volume rm "${poolName}" vol6
        hyperve storage rm "${poolName}"
    done

    hyperve project delete test-volumes-nostorage
    hyperve storage rm "${copyPoolName}"
    hyperve profile device remove default eth0
    hyperve project switch default
    hyperve project delete test-volumes
    hyperve network delete hypervebr0
}
