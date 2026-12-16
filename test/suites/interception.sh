test_interception() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return
    fi

    poolName=$(hyperve profile device get default root pool)

    hyperve network create hypervebr0
    hyperve init images:debian/13 c1 -s "${poolName}"
    hyperve config device add c1 eth0 nic network=hypervebr0 name=eth0
    hyperve start c1
    sleep 10
    hyperve exec c1 -- apt-get install --no-install-recommends --yes attr e2fsprogs fuse2fs fuse

    echo "==> Testing setxattr interception"
    hyperve exec c1 -- touch xattr-test
    ! hyperve exec c1 -- setfattr -n trusted.overlay.opaque -v y xattr-test || false
    hyperve config set c1 security.syscalls.intercept.setxattr true
    hyperve restart c1 -f
    hyperve exec c1 -- setfattr -n trusted.overlay.opaque -v y xattr-test
    [ "$(getfattr --only-values --absolute-names -n trusted.overlay.opaque "${HYPERVE_DIR}/containers/c1/rootfs/root/xattr-test")" = "y" ]

    ## FIFO without a writer
    hyperve exec c1 -- mkfifo xattr-fifo
    hyperve exec c1 -- timeout 10 setfattr -n trusted.overlay.opaque -v y xattr-fifo

    echo "==> Testing mknod interception"
    ! hyperve exec c1 -- mknod mknod-test c 1 3 || false
    hyperve config set c1 security.syscalls.intercept.mknod true
    hyperve restart c1 -f

    ## Relative path
    hyperve exec c1 -- mknod mknod-test c 1 3

    ## Absolute path on tmpfs
    hyperve exec c1 -- mknod /dev/mknod-test c 1 3

    ## Absolute path on rootfs
    hyperve exec c1 -- mknod /root/mknod-test1 c 1 3

    echo "==> Testing bpf interception"
    hyperve config set c1 security.syscalls.intercept.bpf=true security.syscalls.intercept.bpf.devices=true
    hyperve restart c1 -f

    echo "==> Testing mount interception"
    configure_loop_device loop_file_1 loop_device_1

    # Create a device node in the allowed device source path.
    # shellcheck disable=SC2154
    mknod "${TEST_DIR}/dev/loopdisk" b "$(stat -c '%Hr' "${loop_device_1}")" "$(stat -c '%Lr' "${loop_device_1}")"

    hyperve config device add c1 loop unix-block source="${TEST_DIR}/dev/loopdisk" path=/dev/sda
    hyperve exec c1 -- mkfs.ext4 /dev/sda
    ! hyperve exec c1 -- mount /dev/sda /mnt || false
    hyperve config set c1 security.syscalls.intercept.mount=true

    hyperve config set c1 security.syscalls.intercept.mount.allowed=ext4
    hyperve restart c1 -f
    hyperve exec c1 -- mount /dev/sda /mnt
    [ "$(hyperve exec c1 -- stat --format=%u:%g /mnt)" = "65534:65534" ]
    hyperve exec c1 -- umount /mnt

    hyperve config set c1 security.syscalls.intercept.mount.shift=true
    hyperve exec c1 -- mount /dev/sda /mnt
    [ "$(hyperve exec c1 -- stat --format=%u:%g /mnt)" = "0:0" ]
    hyperve exec c1 -- umount /mnt

    hyperve config unset c1 security.syscalls.intercept.mount.allowed
    hyperve config set c1 security.syscalls.intercept.mount.fuse=ext4=fuse2fs
    hyperve restart c1 -f

    hyperve exec c1 -- mount /dev/sda /mnt
    [ "$(hyperve exec c1 -- stat --format=%u:%g /mnt)" = "0:0" ]
    hyperve exec c1 -- umount /mnt

    hyperve delete -f c1
    rm "${TEST_DIR}/dev/loopdisk"
    # shellcheck disable=SC2154
    deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    hyperve network delete hypervebr0
}
