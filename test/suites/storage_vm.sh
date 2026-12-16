test_storage_vm() {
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

    poolDriverList="${HYPERVE_VM_STORAGE_DRIVERS:-dir btrfs lvm lvm-thin zfs ceph linstor}"

    hyperve network create hypervebr0
    hyperve profile device remove default eth0
    hyperve profile device add default eth0 nic network=hypervebr0 name=eth0

    poolName="vmpool$$"

    GiB=1073741823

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

        if [ "${poolDriver}" = "dir" ] || [ "${poolDriver}" = "ceph" ]; then
            hyperve storage create "${poolName}" "${poolDriver}"
        elif [ "${poolDriver}" = "ceph-librbd" ]; then
            hyperve storage create "${poolName}" ceph ceph.rbd.backend=librbd
        elif [ "${poolDriver}" = "linstor" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" linstor.resource_group.place_count=1
        elif [ "${poolDriver}" = "lvm" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" size=60GiB lvm.use_thinpool=false
        elif [ "${poolDriver}" = "lvm-thin" ]; then
            hyperve storage create "${poolName}" lvm size=20GiB
        else
            hyperve storage create "${poolName}" "${poolDriver}" size=20GiB
        fi

        echo "==> Create VM and boot"
        hyperve init images:debian/13 v1 --vm -s "${poolName}"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1

        echo "==> Check /dev/disk/by-id"
        hyperve exec v1 -- test -e /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root
        hyperve exec v1 -- test -e /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root-part1
        hyperve exec v1 -- test -e /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root-part2

        echo "==> Check config drive is readonly"
        # Check 9p config drive share is exported readonly.
        hyperve exec v1 -- mount -t 9p config /srv
        ! hyperve exec v1 -- touch /srv/hyperve-test || false
        hyperve exec v1 -- umount /srv

        echo "==> Checking VM root disk size is 10GiB"
        [ $(($(hyperve exec v1 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "10" ]

        echo "foo" | hyperve exec v1 -- tee /root/foo.txt
        hyperve exec v1 -- sync
        hyperve snapshot create v1
        hyperve snapshot rename v1 snap0 snap1
        touch "${HYPERVE_DIR}/virtual-machines/v1/restore-check"

        echo "==> Checking restore VM snapshot"
        hyperve snapshot restore v1 snap1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve exec v1 -- cat /root/foo.txt | grep -Fx "foo"
        [ ! -e "${HYPERVE_DIR}/virtual-machines/v1/restore-check" ]

        echo "==> Checking running copied VM snapshot"
        hyperve copy v1/snap1 v2
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve exec v2 -- cat /root/foo.txt | grep -Fx "foo"

        echo "==> Checking VM snapshot copy root disk size is 10GiB"
        [ $(($(hyperve exec v2 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "10" ]
        hyperve delete -f v2
        hyperve snapshot delete v1 snap1

        echo "==> Check QEMU crash behavior and recovery"
        hyperve exec v1 -- fsfreeze --freeze /
        uuid=$(hyperve config get v1 volatile.uuid)
        pgrep -af "${uuid}"
        rm "${HYPERVE_DIR}/run/v1/qemu.monitor"
        daemon_pid="$(cat "${HYPERVE_DIR}/hyperve.pid")"
        kill "${daemon_pid}"
        wait "${daemon_pid}" || true
        respawn_hyperve "${HYPERVE_DIR}" true
        sleep 5
        hyperve ls v1 | grep ERROR
        ! hyperve stop v1 || false
        ! hyperve start v1 || false
        pgrep -af "${uuid}"
        hyperve stop v1 -f
        ! pgrep -af "${uuid}" || false
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        echo "==> Testing VM non-optimized export/import (while running to check config.mount is excluded)"
        hyperve exec v1 -- fsfreeze --freeze /
        hyperve export v1 "${TEST_DIR}/hyperve-test-${poolName}.tar.gz"
        hyperve delete -f v1
        hyperve import "${TEST_DIR}/hyperve-test-${poolName}.tar.gz"
        rm "${TEST_DIR}/hyperve-test-${poolName}.tar.gz"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        echo "==> Testing VM optimized export/import (while running to check config.mount is excluded)"
        hyperve exec v1 -- fsfreeze --freeze /
        hyperve export v1 "${TEST_DIR}/hyperve-test-${poolName}-optimized.tar.gz" --optimized-storage
        hyperve delete -f v1
        hyperve import "${TEST_DIR}/hyperve-test-${poolName}-optimized.tar.gz"
        rm "${TEST_DIR}/hyperve-test-${poolName}-optimized.tar.gz"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        hyperve config device set v1 root size=11GiB
        if [ "$(hyperve config get v1 volatile.root.apply_quota)" = "true" ]; then
            # Drivers that can't resize the volume of a running VM defer it to the next start.
            echo "==> Increasing VM root disk size for next boot"
            hyperve stop -f v1
            hyperve start v1
            hyperve wait v1 agent --timeout=90 --interval=1
        else
            echo "==> Increasing VM root disk size"
        fi

        echo "==> Checking VM root disk size is 11GiB"
        [ $(($(hyperve exec v1 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "11" ]

        echo "==> Check VM shrink is blocked"
        ! hyperve config device set v1 root size=10GiB || false

        echo "==> Checking additional disk device support"
        hyperve stop -f v1

        # Create directory with a file for directory disk tests.
        mkdir "${TEST_DIR}/hyperve-test-${poolName}"
        touch "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test"

        # Create empty block file for block disk tests.
        truncate -s 5m "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block"

        # Add disks
        hyperve config device add v1 dir1rw disk source="${TEST_DIR}/hyperve-test-${poolName}" path="/srv/rw"
        hyperve config device add v1 dir1ro disk source="${TEST_DIR}/hyperve-test-${poolName}" path="/srv/ro" readonly=true
        hyperve config device add v1 block1ro disk source="${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block" readonly=true
        hyperve config device add v1 block1rw disk source="${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        echo "==> Testing VM hyperve-agent drive mounts"
        # Check there is only 1 mount for each directory disk and that it is mounted with the appropriate options.
        hyperve exec v1 -- mount | grep '/srv/rw type' -c | grep 1
        hyperve exec v1 -- mount | grep '/srv/ro type' -c | grep 1

        # RW disks should use virtio-fs.
        hyperve exec v1 -- mount | grep 'hyperve_dir1rw on /srv/rw type virtiofs (rw,relatime)'

        # RO disks should use virtio-fs but be mounted readonly.
        hyperve exec v1 -- mount | grep 'hyperve_dir1ro on /srv/ro type virtiofs (ro,relatime)'

        # Check UID/GID are correct.
        hyperve exec v1 -- stat -c '%u:%g' /srv/rw | grep '0:0'
        hyperve exec v1 -- stat -c '%u:%g' /srv/ro | grep '0:0'

        # Remount the readonly disk as rw inside VM and check that the disk is still readonly at the HyperVE layer.
        hyperve exec v1 -- mount -oremount,rw /srv/ro
        hyperve exec v1 -- mount | grep 'hyperve_dir1ro on /srv/ro type virtiofs (rw,relatime)'
        ! hyperve exec v1 -- touch /srv/ro/hyperve-test-ro || false
        ! hyperve exec v1 -- mkdir /srv/ro/hyperve-test-ro || false
        ! hyperve exec v1 -- rm /srv/ro/hyperve-test.txt || false
        ! hyperve exec v1 -- chmod 777 /srv/ro || false

        ## Mount the readonly disk as rw inside VM using 9p and check the disk is still readonly at the HyperVE layer.
        hyperve stop v1
        hyperve config device set v1 dir1ro io.bus=9p
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1

        hyperve exec v1 -- umount /srv/ro
        hyperve exec v1 -- mkdir /srv/ro9p
        hyperve exec v1 -- mount -t 9p hyperve_dir1ro /srv/ro9p
        hyperve exec v1 -- mount | grep 'hyperve_dir1ro on /srv/ro9p type 9p (rw'
        ! hyperve exec v1 -- touch /srv/ro9p/hyperve-test-ro || false
        ! hyperve exec v1 -- mkdir /srv/ro9p/hyperve-test-ro || false
        ! hyperve exec v1 -- rm /srv/ro9p/hyperve-test.txt || false
        ! hyperve exec v1 -- chmod 777 /srv/ro9p || false

        # Check writable disk is writable.
        hyperve exec v1 -- touch /srv/rw/hyperve-test-rw
        stat -c '%u:%g' "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-rw" | grep "0:0"
        hyperve exec v1 -- rm /srv/rw/hyperve-test-rw
        hyperve exec v1 -- rm /srv/rw/hyperve-test

        # Check block disks are available.
        hyperve exec v1 -- stat -L -c "%F" /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1ro | grep "block special file"
        hyperve exec v1 -- stat -L -c "%F" /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1rw | grep "block special file"

        # Check the rw disk accepts writes and the ro does not.
        ! hyperve exec v1 -- dd if=/dev/urandom of=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1ro bs=512 count=2 || false
        hyperve exec v1 -- dd if=/dev/urandom of=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1rw bs=512 count=2

        # Remove temporary directory (should now be empty aside from block file).
        echo "==> Stopping VM"
        hyperve stop -f v1
        rm "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block"
        rmdir "${TEST_DIR}/hyperve-test-${poolName}"

        echo "==> Deleting VM"
        hyperve delete -f v1

        # Create directory with a file for directory disk tests.
        mkdir "${TEST_DIR}/hyperve-test-${poolName}"

        # Create empty block file for block disk tests.
        truncate -s 5m "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block"

        echo "==> Checking disk device hotplug support"
        hyperve launch images:debian/13 v1 --vm -s "${poolName}"
        hyperve wait v1 agent --timeout=90 --interval=1

        # Hotplug disks (hotplugged devices and their by-id links show up asynchronously)
        hyperve storage volume create "${poolName}" vol1 --type=block size=10MB
        hyperve storage volume attach "${poolName}" vol1 v1
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do stat -L -c %F /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol1 2> /dev/null | grep -q ^block && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'
        hyperve storage volume detach "${poolName}" vol1 v1
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do stat /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_vol1 > /dev/null 2>&1 || exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'
        hyperve storage volume delete "${poolName}" vol1

        hyperve config device add v1 block1 disk source="${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block" readonly=true
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do blockdev --getro /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1 2> /dev/null | grep -qx 1 && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'
        hyperve config device set v1 block1 readonly=false
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do blockdev --getro /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_block1 2> /dev/null | grep -qx 0 && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'

        # Hotplugging directories is not allowed and will fail
        ! hyperve config device add v1 dir1 disk source="${TEST_DIR}/hyperve-test-${poolName}" || false

        # Hot plug cloud-init:config ISO.
        hyperve config device add v1 cloudinit disk source=cloud-init:config
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do mount -t iso9660 -o ro /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_cloudinit /mnt && exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'
        hyperve exec v1 -- umount /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_cloudinit
        hyperve config device remove v1 cloudinit
        # shellcheck disable=2016
        hyperve exec v1 -- /bin/sh -c 'for i in \$(seq 30); do stat /dev/disk/by-id/scsi-0QEMU_QEMU_CD-ROM_hyperve_cloudinit > /dev/null 2>&1 || exit 0; sleep 1; done; ls -l /dev/disk/by-id/; exit 1'

        # Remove temporary directory.
        echo "==> Stopping VM"
        hyperve stop -f v1
        rm "${TEST_DIR}/hyperve-test-${poolName}/hyperve-test-block"
        rmdir "${TEST_DIR}/hyperve-test-${poolName}"

        echo "==> Deleting VM"
        hyperve delete -f v1

        echo "==> Change volume.size on pool and create VM"
        hyperve storage set "${poolName}" volume.size 6GiB
        hyperve init images:debian/13 v1 --vm -s "${poolName}"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1

        echo "==> Checking VM root disk size is 6GiB"
        [ $(($(hyperve exec v1 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "6" ]

        echo "==> Deleting VM and reset pool volume.size"
        hyperve delete -f v1
        hyperve storage unset "${poolName}" volume.size

        if [ "${poolDriver}" = "lvm" ]; then
            echo "==> Change volume.block.filesystem on pool and create VM"
            hyperve storage set "${poolName}" volume.block.filesystem xfs
            hyperve init images:debian/13 v1 --vm -s "${poolName}"
            hyperve start v1
            hyperve wait v1 agent --timeout=90 --interval=1
            hyperve info v1

            echo "==> Checking VM config disk filesystem is XFS"
            stat -f -c %T "${HYPERVE_DIR}/virtual-machines/v1" | grep xfs

            echo "==> Deleting VM"
            hyperve delete -f v1
            hyperve storage unset "${poolName}" volume.block.filesystem
        fi

        echo "==> Create VM from profile with small disk size"
        hyperve profile copy default vmsmall
        hyperve profile device remove vmsmall root
        hyperve profile device add vmsmall root disk pool="${poolName}" path=/ size=7GiB
        hyperve init images:debian/13 v1 --vm -p vmsmall
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1

        echo "==> Checking VM root disk size is 7GiB"
        [ $(($(hyperve exec v1 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "7" ]
        hyperve stop -f v1

        echo "==> Copy to different storage pool with same driver and check size"
        if [ "${poolDriver}" = "dir" ] || [ "${poolDriver}" = "ceph" ]; then
            hyperve storage create "${poolName}2" "${poolDriver}"
        elif [ "${poolDriver}" = "ceph-librbd" ]; then
            hyperve storage create "${poolName}2" ceph ceph.rbd.backend=librbd
        elif [ "${poolDriver}" = "linstor" ]; then
            hyperve storage create "${poolName}2" "${poolDriver}" linstor.resource_group.place_count=1
        elif [ "${poolDriver}" = "lvm" ]; then
            hyperve storage create "${poolName}2" "${poolDriver}" size=40GiB lvm.use_thinpool=false
        elif [ "${poolDriver}" = "lvm-thin" ]; then
            hyperve storage create "${poolName}2" lvm size=20GiB
        else
            hyperve storage create "${poolName}2" "${poolDriver}" size=20GiB
        fi

        hyperve copy v1 v2 -s "${poolName}2"
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve info v2

        echo "==> Checking copied VM root disk size is 7GiB"
        [ $(($(hyperve exec v2 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "7" ]
        hyperve delete -f v2
        hyperve storage delete "${poolName}2"

        echo "==> Copy to different storage pool with different driver and check size"
        dstPoolDriver=zfs # Use ZFS storage pool as that has fixed volumes not files.
        if [ "${poolDriver}" = "zfs" ]; then
            dstPoolDriver=lvm # Use something different when testing ZFS.
        fi

        hyperve storage create "${poolName}2" "${dstPoolDriver}" size=20GiB
        hyperve copy v1 v2 -s "${poolName}2"
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve info v2

        echo "==> Checking copied VM root disk size is 7GiB"
        [ $(($(hyperve exec v2 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "7" ]
        hyperve delete -f v2

        echo "==> Grow above default volume size and copy to different storage pool"
        hyperve config device override v1 root size=11GiB
        hyperve copy v1 v2 -s "${poolName}2"
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve info v2

        echo "==> Checking copied VM root disk size is 11GiB"
        [ $(($(hyperve exec v2 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "11" ]
        hyperve delete -f v2
        hyperve storage delete "${poolName}2"

        echo "==> Publishing larger VM"
        hyperve start v1 # Start to ensure cloud-init grows filesystem before publish.
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1
        hyperve stop -f v1
        hyperve publish v1 --alias vmbig
        hyperve delete -f v1

        echo "==> Check VM create succeeds when image content is larger than volume.size but fits the root disk"
        hyperve storage set "${poolName}" volume.size 512MiB
        hyperve init vmbig v1 --vm -s "${poolName}" -d root,size=12GiB
        hyperve delete v1

        hyperve storage set "${poolName}" volume.size 9GiB

        echo "==> Check VM create fails when image larger than volume.size"
        ! hyperve init vmbig v1 --vm -s "${poolName}" || false

        echo "==> Check VM create succeeds when no volume.size set"
        hyperve storage unset "${poolName}" volume.size
        hyperve init vmbig v1 --vm -s "${poolName}"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1

        echo "==> Checking new VM root disk size is 11GiB"
        [ $(($(hyperve exec v1 -- blockdev --getsize64 /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_hyperve_root) / GiB)) -eq "11" ]

        echo "===> Renaming VM"
        hyperve stop -f v1
        hyperve rename v1 v1renamed

        echo "==> Deleting VM, vmbig image and vmsmall profile"
        hyperve delete -f v1renamed
        hyperve image delete vmbig
        hyperve profile delete vmsmall

        echo "==> Checking VM Generation UUID with QEMU"
        hyperve init images:debian/13 v1 --vm -s "${poolName}"
        hyperve start v1
        hyperve wait v1 agent --timeout=90 --interval=1
        hyperve info v1

        # Check that the volatile.uuid.generation setting is applied to the QEMU process.
        vmGenID=$(hyperve config get v1 volatile.uuid.generation)
        qemuGenID=$(awk '/driver = "vmgenid"/,/guid = / {print $3}' "${HYPERVE_DIR}/run/v1/qemu.conf" | sed -n 's/"\([0-9a-fA-F]\{8\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{12\}\)"/\1/p')
        if [ "${vmGenID}" != "${qemuGenID}" ]; then
            echo "==> VM Generation ID in HyperVE config does not match VM Generation ID in QEMU process"
            false
        fi

        hyperve delete -f v1

        echo "==> Deleting storage pool"
        hyperve storage delete "${poolName}"
    done

    echo "==> Restoring profile and deleting network"
    hyperve profile device remove default eth0
    hyperve profile device add default eth0 nic nictype=p2p name=eth0
    hyperve network delete hypervebr0
}
