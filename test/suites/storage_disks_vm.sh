test_storage_disks_vm() {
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

    if ! storage_backend_available zfs; then
        echo "==> SKIP: ZFS not available"
        export TEST_UNMET_REQUIREMENT="ZFS not available"
        return
    fi

    echo "==> Setup share directory"
    # Create directory for use as basis for restricted disk source tests.
    testRoot="${TEST_DIR}/restricted"
    mkdir "${testRoot}"

    # Create directory for use as allowed disk source path prefix in project.
    mkdir "${testRoot}/allowed1"
    mkdir "${testRoot}/allowed2"
    mkdir "${testRoot}/allowed1/foo1"
    mkdir "${testRoot}/allowed1/foo2"
    chown 1000:1000 "${testRoot}/allowed1/foo1"
    chown 1001:1001 "${testRoot}/allowed1/foo2"
    mkdir "${testRoot}/not-allowed1"
    ln -s "${testRoot}/not-allowed1" "${testRoot}/allowed1/not-allowed1"
    ln -s "${testRoot}/allowed2" "${testRoot}/allowed1/not-allowed2"
    (cd "${testRoot}/allowed1" || false; ln -s foo1 foolink)

    poolName="vmpool$$"

    hyperve network create hypervebr0
    hyperve storage create "${poolName}" zfs size=20GB volume.size=5GB

    # Create project with restricted disk source path.
    hyperve project create restricted \
        -c features.images=false \
        -c restricted=true \
        -c restricted.devices.disk=allow \
        -c restricted.devices.disk.paths="${testRoot}/allowed1,${testRoot}/allowed2"
    hyperve project switch restricted
    hyperve profile device add default root disk path="/" pool="${poolName}"
    hyperve profile device add default eth0 nic network=hypervebr0
    hyperve profile show default

    # Create instance and add check relative source paths are not allowed.
    hyperve init images:debian/13 v1 --vm
    ! hyperve config device add v1 d1 disk source=foo path=/mnt || false

    # Check adding a disk with a source path above the restricted parent source path isn't allowed.
    ! hyperve config device add v1 d1 disk source="${testRoot}/not-allowed1" path=/mnt || false

    # Check adding a disk with a source path that is a symlink above the restricted parent source path isn't allowed
    # at start time (check that openat2 restrictions are doing their job).
    hyperve config device add v1 d1 disk source="${testRoot}/allowed1/not-allowed1" path=/mnt
    ! hyperve start v1 || false

    # Check some rudimentary work arounds to allowed path checks don't work.
    ! hyperve config device set v1 d1 source="${testRoot}/../not-allowed1" || false

    # Check adding a disk from a restricted source path cannot use shifting at start time. This is not safe as we
    # cannot prevent creation of files with setuid, which would allow a root executable to be created.
    hyperve config device set v1 d1 source="${testRoot}/allowed1" shift=true
    ! hyperve start v1 || false

    # Check adding a disk with a source path that is allowed is allowed.
    hyperve config device set v1 d1 source="${testRoot}/allowed1" shift=false
    hyperve start v1
    hyperve wait v1 agent --timeout=90 --interval=1
    hyperve exec v1 --project restricted -- ls /mnt/foo1
    hyperve stop -f v1

    # Check adding a disk with a source path that is allowed that symlinks to another allowed source path isn't
    # allowed at start time.
    hyperve config device set v1 d1 source="${testRoot}/allowed1/not-allowed2"
    ! hyperve start v1 || false

    # Check relative symlink inside allowed parent path is allowed.
    hyperve config device set v1 d1 source="${testRoot}/allowed1/foolink" path=/mnt/foolink
    hyperve start v1
    hyperve wait v1 agent --timeout=90 --interval=1
    [ "$(hyperve exec v1 --project restricted -- stat /mnt/foolink -c '%u:%g')" = "1000:1000" ] || false
    hyperve stop -f v1

    # Check usage of raw.idmap is restricted.
    ! hyperve config set v1 raw.idmap="both 1000 1000" || false

    # Allow specific raw.idmap host UID/GID.
    hyperve project set restricted restricted.idmap.uid=1000
    ! hyperve config set v1 raw.idmap="both 1000 1000" || false
    ! hyperve config set v1 raw.idmap="gid 1000 1000" || false
    hyperve config set v1 raw.idmap="uid 1000 1000"

    hyperve project set restricted restricted.idmap.gid=1000
    hyperve config set v1 raw.idmap="gid 1000 1000"
    hyperve config set v1 raw.idmap="both 1000 1000"

    # Check conflict detection works.
    ! hyperve project unset restricted restricted.idmap.uid || false
    ! hyperve project unset restricted restricted.idmap.gid || false

    # Check single entry raw.idmap has taken effect on disk share.
    hyperve config device set v1 d1 source="${testRoot}/allowed1" path=/mnt
    hyperve start v1 || (hyperve info --show-log v1 ; false)
    hyperve wait v1 agent --timeout=90 --interval=1
    [ "$(hyperve exec v1 --project restricted -- stat /mnt/foo1 -c '%u:%g')" = "1000:1000" ] || false
    [ "$(hyperve exec v1 --project restricted -- stat /mnt/foo2 -c '%u:%g')" = "1001:1001" ] || false
    hyperve exec v1 --project restricted -- chown 1000:1000 /mnt/foo2
    ! hyperve exec v1 --project restricted -- chown 1001:1001 /mnt/foo2 || false

    # Check burst I/O limits can be applied to and cleared from a running VM.
    hyperve config device override v1 root limits.read=10MiB limits.read.burst=20MiB limits.read.burst.length=10s
    hyperve config device set v1 root limits.read= limits.read.burst= limits.read.burst.length=

    # Check security.secureboot setting is applied to running VM at next start up.
    hyperve exec v1 -- mokutil --sb-state | grep -Fx "SecureBoot enabled"
    hyperve profile set default security.secureboot=false
    hyperve restart v1
    hyperve wait v1 agent --timeout=90 --interval=1
    hyperve exec v1 -- mokutil --sb-state | grep -Fx "SecureBoot disabled"

    echo "==> Memory allocation"
    # The memory is shared by default as needed by virtiofs.
    grep -Fq 'qom-type = "memory-backend-memfd"' "${HYPERVE_DIR}/run/restricted_v1/qemu.conf"

    # Nested virtualization prefers regular memory, which can't take a hot-plugged share.
    hyperve stop -f v1
    hyperve config device remove v1 d1
    hyperve config set v1 security.nesting=true
    hyperve start v1
    grep -Fq 'qom-type = "memory-backend-ram"' "${HYPERVE_DIR}/run/restricted_v1/qemu.conf"
    ! hyperve config device add v1 d1 disk source="${testRoot}/allowed1" path=/mnt || false

    # The memory is shared again when started with a share.
    hyperve stop -f v1
    hyperve config device add v1 d1 disk source="${testRoot}/allowed1" path=/mnt
    hyperve start v1
    grep -Fq 'qom-type = "memory-backend-memfd"' "${HYPERVE_DIR}/run/restricted_v1/qemu.conf"

    echo "==> Cleanup"
    hyperve delete -f v1
    hyperve project switch default
    hyperve project delete restricted
    hyperve storage delete "${poolName}"
    hyperve network delete hypervebr0

    rm "${testRoot}/allowed1/not-allowed1"
    rm "${testRoot}/allowed1/not-allowed2"
    rmdir "${testRoot}/allowed1/foo1"
    rmdir "${testRoot}/allowed1/foo2"
    rm "${testRoot}/allowed1/foolink"
    rmdir "${testRoot}/allowed1"
    rmdir "${testRoot}/allowed2"
    rmdir "${testRoot}/not-allowed1"
    rmdir "${testRoot}"
}
