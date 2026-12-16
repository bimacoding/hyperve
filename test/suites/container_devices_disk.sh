test_container_devices_disk() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve init testimage foo

    test_container_devices_disk_shift
    test_container_devices_disk_subpath
    test_container_devices_raw_mount_options
    test_container_devices_disk_ceph
    test_container_devices_disk_cephfs
    test_container_devices_disk_socket
    test_container_devices_disk_char
    test_container_devices_disk_tmpfs
    test_container_devices_disk_initial_copy

    hyperve delete -f foo
}

test_container_devices_disk_initial_copy() {
    POOL=$(hyperve profile device get default root pool)

    # Populate a directory inside the container.
    hyperve launch testimage foo-copy
    hyperve exec foo-copy -- mkdir -p /opt/data/sub
    echo hello | hyperve file push - foo-copy/opt/data/hello
    echo nested | hyperve file push - foo-copy/opt/data/sub/nested
    hyperve exec foo-copy -- ln -s hello /opt/data/link
    hyperve exec foo-copy -- chown 1000:1000 /opt/data/sub/nested
    hyperve exec foo-copy -- chmod 4750 /opt/data/sub/nested
    hyperve exec foo-copy -- chown 1000:1000 /opt/data
    hyperve exec foo-copy -- chmod 750 /opt/data

    # Validation.
    ! hyperve config device add foo-copy data disk source=/tmp path=/opt/data initial.copy=true || false
    hyperve storage volume create "${POOL}" foo-copy

    # Can't be added to a running container.
    ! hyperve config device add foo-copy data disk pool="${POOL}" source=foo-copy path=/opt/data initial.copy=true || false
    hyperve stop -f foo-copy

    # Copy on first start.
    hyperve config device add foo-copy data disk pool="${POOL}" source=foo-copy path=/opt/data initial.copy=true
    hyperve start foo-copy
    [ "$(hyperve storage volume get "${POOL}" foo-copy volatile.initial.copied)" = "true" ]
    [ "$(hyperve exec foo-copy -- cat /opt/data/hello)" = "hello" ]
    [ "$(hyperve exec foo-copy -- cat /opt/data/sub/nested)" = "nested" ]
    [ "$(hyperve exec foo-copy -- readlink /opt/data/link)" = "hello" ]
    [ "$(hyperve exec foo-copy -- stat -c '%u %g %a' /opt/data)" = "1000 1000 750" ]
    [ "$(hyperve exec foo-copy -- stat -c '%u %g %a' /opt/data/sub/nested)" = "1000 1000 4750" ]
    [ "$(hyperve exec foo-copy -- stat -c '%u %g %a' /opt/data/hello)" = "0 0 644" ]

    # Updating the device on the running container is fine once copied.
    hyperve config device set foo-copy data readonly=true
    ! hyperve exec foo-copy -- touch /opt/data/readonly || false
    [ "$(hyperve exec foo-copy -- cat /opt/data/hello)" = "hello" ]
    hyperve config device unset foo-copy data readonly
    hyperve exec foo-copy -- touch /opt/data/writable
    hyperve exec foo-copy -- rm /opt/data/writable

    # Never copied again, even once emptied.
    hyperve exec foo-copy -- rm -rf /opt/data/hello /opt/data/sub /opt/data/link
    hyperve restart -f foo-copy
    [ "$(hyperve exec foo-copy -- ls /opt/data | grep -cv lost+found)" = "0" ]

    # Nor when attached to another container.
    hyperve init testimage foo-copy2
    echo other | hyperve file push -p - foo-copy2/opt/other/file
    hyperve config device add foo-copy2 data disk pool="${POOL}" source=foo-copy path=/opt/other initial.copy=true
    hyperve start foo-copy2
    [ "$(hyperve exec foo-copy2 -- ls /opt/other | grep -cv lost+found)" = "0" ]

    # A sub-path is populated when it's empty too.
    hyperve storage volume create "${POOL}" foo-copy-sub
    hyperve init testimage foo-copy3
    echo subpath | hyperve file push -p - foo-copy3/opt/data/file
    hyperve config device add foo-copy3 data disk pool="${POOL}" source=foo-copy-sub/some/sub path=/opt/data initial.copy=true
    hyperve start foo-copy3
    [ "$(hyperve exec foo-copy3 -- cat /opt/data/file)" = "subpath" ]
    [ "$(hyperve storage volume get "${POOL}" foo-copy-sub volatile.initial.copied)" = "true" ]

    # Cleanup.
    hyperve delete -f foo-copy foo-copy2 foo-copy3
    hyperve storage volume delete "${POOL}" foo-copy
    hyperve storage volume delete "${POOL}" foo-copy-sub
}

test_container_devices_disk_shift() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    if [ -n "${HYPERVE_IDMAPPED_MOUNTS_DISABLE:-}" ]; then
        return
    fi

    if [ "${hyperve_backend}" = "zfs" ]; then
        # ZFS 2.2 is required for idmapped mounts support.
        zfs_version=$(zfs --version | grep -m 1 '^zfs-' | cut -d '-' -f 2)
        if [ "$(printf '%s\n' "$zfs_version" "2.2" | sort -V | head -n1)" = "$zfs_version" ]; then
            if [ "$zfs_version" != "2.2" ]; then
                echo "ZFS version is less than 2.2. Skipping idmapped mounts tests."
                return
            else
                echo "ZFS version is 2.2. Idmapped mounts are supported with ZFS."
            fi
        else
            echo "ZFS version is greater than 2.2. Idmapped mounts are supported with ZFS."
        fi
    fi

    # Test basic shifting
    mkdir -p "${TEST_DIR}/shift-source"
    touch "${TEST_DIR}/shift-source/a"
    chown 123:456 "${TEST_DIR}/shift-source/a"

    hyperve start foo
    hyperve config device add foo idmapped_mount disk source="${TEST_DIR}/shift-source" path=/mnt
    [ "$(hyperve exec foo -- stat /mnt/a -c '%u:%g')" = "65534:65534" ] || false
    hyperve config device remove foo idmapped_mount

    hyperve config device add foo idmapped_mount disk source="${TEST_DIR}/shift-source" path=/mnt shift=true
    [ "$(hyperve exec foo -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false

    hyperve stop foo -f
    hyperve start foo
    [ "$(hyperve exec foo -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false
    hyperve config device remove foo idmapped_mount
    hyperve stop foo -f

    # Test shifted custom volumes
    POOL=$(hyperve profile device get default root pool)

    # Cannot set both security.shifted and security.unmapped.
    ! hyperve storage volume create "${POOL}" foo-shift security.shifted=true security.unmapped=true || false

    hyperve storage volume create "${POOL}" foo-shift security.shifted=true

    # Cannot set both security.shifted and security.unmapped.
    ! hyperve storage volume set "${POOL}" foo-shift security.unmapped=true || false

    hyperve start foo
    hyperve launch testimage foo-priv -c security.privileged=true
    hyperve launch testimage foo-isol1 -c security.idmap.isolated=true
    hyperve launch testimage foo-isol2 -c security.idmap.isolated=true

    hyperve config device add foo shifted disk pool="${POOL}" source=foo-shift path=/mnt
    hyperve config device add foo-priv shifted disk pool="${POOL}" source=foo-shift path=/mnt
    hyperve config device add foo-isol1 shifted disk pool="${POOL}" source=foo-shift path=/mnt
    hyperve config device add foo-isol2 shifted disk pool="${POOL}" source=foo-shift path=/mnt

    hyperve exec foo -- touch /mnt/a
    hyperve exec foo -- chown 123:456 /mnt/a

    [ "$(hyperve exec foo -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false
    [ "$(hyperve exec foo-priv -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false
    [ "$(hyperve exec foo-isol1 -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false
    [ "$(hyperve exec foo-isol2 -- stat /mnt/a -c '%u:%g')" = "123:456" ] || false

    hyperve delete -f foo-priv foo-isol1 foo-isol2
    hyperve config device remove foo shifted
    hyperve storage volume delete "${POOL}" foo-shift
    hyperve stop foo -f
}

test_container_devices_raw_mount_options() {
    configure_loop_device loop_file_1 loop_device_1
    # shellcheck disable=SC2154
    mkfs.vfat "${loop_device_1}"

    hyperve launch testimage foo-priv -c security.privileged=true

    hyperve config device add foo-priv loop_raw_mount_options disk source="${loop_device_1}" path=/mnt
    [ "$(hyperve exec foo-priv -- stat /mnt -c '%u:%g')" = "0:0" ] || false
    hyperve exec foo-priv -- touch /mnt/foo
    hyperve config device remove foo-priv loop_raw_mount_options

    hyperve config device add foo-priv loop_raw_mount_options disk source="${loop_device_1}" path=/mnt raw.mount.options=uid=123,gid=456,ro
    [ "$(hyperve exec foo-priv -- stat /mnt -c '%u:%g')" = "123:456" ] || false
    ! hyperve exec foo-priv -- touch /mnt/foo || false
    hyperve config device remove foo-priv loop_raw_mount_options

    hyperve stop foo-priv -f
    hyperve config device add foo-priv loop_raw_mount_options disk source="${loop_device_1}" path=/mnt raw.mount.options=uid=123,gid=456,ro
    hyperve start foo-priv
    [ "$(hyperve exec foo-priv -- stat /mnt -c '%u:%g')" = "123:456" ] || false
    ! hyperve exec foo-priv -- touch /mnt/foo || false
    hyperve config device remove foo-priv loop_raw_mount_options

    hyperve delete -f foo-priv
    # shellcheck disable=SC2154
    deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
}

test_container_devices_disk_ceph() {
    # shellcheck disable=SC2039,3043
    local HYPERVE_BACKEND

    HYPERVE_BACKEND=$(storage_backend "$HYPERVE_DIR")
    if ! [ "${HYPERVE_BACKEND}" = "ceph" ]; then
        return
    fi

    RBD_POOL_NAME=hypervetest-$(basename "${HYPERVE_DIR}")-disk
    ceph osd pool create "${RBD_POOL_NAME}" 1
    rbd create --pool "${RBD_POOL_NAME}" --size 50M my-volume
    RBD_DEVICE=$(rbd map --pool "${RBD_POOL_NAME}" my-volume)
    mkfs.ext4 -m0 "${RBD_DEVICE}"
    rbd unmap "${RBD_DEVICE}"

    hyperve launch testimage ceph-disk -c security.privileged=true
    hyperve config device add ceph-disk rbd disk source=ceph:"${RBD_POOL_NAME}"/my-volume ceph.user_name=admin ceph.cluster_name=ceph path=/ceph
    hyperve exec ceph-disk -- stat /ceph/lost+found
    hyperve restart ceph-disk --force
    hyperve exec ceph-disk -- stat /ceph/lost+found
    hyperve delete -f ceph-disk
    ceph osd pool rm "${RBD_POOL_NAME}" "${RBD_POOL_NAME}" --yes-i-really-really-mean-it
}

test_container_devices_disk_cephfs() {
    # shellcheck disable=SC2039,3043
    local HYPERVE_BACKEND

    HYPERVE_BACKEND=$(storage_backend "$HYPERVE_DIR")
    if [ "${HYPERVE_BACKEND}" != "ceph" ] || [ -z "${HYPERVE_CEPH_CEPHFS:-}" ]; then
        return
    fi

    hyperve launch testimage ceph-fs -c security.privileged=true
    hyperve config device add ceph-fs fs disk source=cephfs:"${HYPERVE_CEPH_CEPHFS}"/ ceph.user_name=admin ceph.cluster_name=ceph path=/cephfs
    hyperve exec ceph-fs -- stat /cephfs
    hyperve restart ceph-fs --force
    hyperve exec ceph-fs -- stat /cephfs
    hyperve delete -f ceph-fs
}

test_container_devices_disk_socket() {
    hyperve start foo
    hyperve config device add foo unix-socket disk source="${HYPERVE_DIR}/unix.socket" path=/root/hyperve.sock
    [ "$(hyperve exec foo -- stat /root/hyperve.sock -c '%F')" = "socket" ] || false
    hyperve restart -f foo
    [ "$(hyperve exec foo -- stat /root/hyperve.sock -c '%F')" = "socket" ] || false
    hyperve config device remove foo unix-socket
    hyperve stop foo -f
}

test_container_devices_disk_char() {
    hyperve start foo
    hyperve config device add foo char disk source=/dev/zero path=/root/zero
    [ "$(hyperve exec foo -- stat /root/zero -c '%F')" = "character special file" ] || false
    hyperve restart -f foo
    [ "$(hyperve exec foo -- stat /root/zero -c '%F')" = "character special file" ] || false
    hyperve config device remove foo char
    hyperve stop foo -f
}

test_container_devices_disk_tmpfs() {
    hyperve config device add foo tmp disk source=tmpfs: path=/mnt/tmp
    hyperve start foo
    [ "$(hyperve exec foo -- stat -f -c '%T' /mnt/tmp)" = "tmpfs" ] || false
    hyperve stop -f foo
    hyperve config device remove foo tmp
}

test_container_devices_disk_subpath() {
    POOL=$(hyperve profile device get default root pool)

    # Create a test volume and main container
    hyperve storage volume create "${POOL}" foo
    hyperve launch testimage foo-main
    hyperve config device add foo-main foo disk pool="${POOL}" source=foo path=/foo

    # Create some entries
    hyperve exec foo-main -- mkdir /foo/path1 /foo/path2 /foo/path3
    hyperve exec foo-main -- ln -s /etc /foo/path4
    hyperve exec foo-main -- ln -s path1 /foo/path5
    echo path1 | hyperve file push - foo-main/foo/path1/hello
    echo path2 | hyperve file push - foo-main/foo/path2/hello
    echo path3 | hyperve file push - foo-main/foo/path3/hello

    # Create some test containers
    hyperve create testimage foo-path1
    hyperve config device add foo-path1 foo disk pool="${POOL}" source=foo/path1 path=/foo

    hyperve create testimage foo-path2
    hyperve config device add foo-path2 foo disk pool="${POOL}" source=foo/path2 path=/foo

    hyperve create testimage foo-path3
    hyperve config device add foo-path3 foo disk pool="${POOL}" source=foo/path3/hello path=/foo/hello

    hyperve create testimage foo-path4
    hyperve config device add foo-path4 foo disk pool="${POOL}" source=foo/path4 path=/foo

    hyperve create testimage foo-path5
    hyperve config device add foo-path5 foo disk pool="${POOL}" source=foo/path5 path=/foo

    hyperve create testimage foo-path6
    hyperve config device add foo-path6 foo disk pool="${POOL}" source=foo/path6 path=/foo initial.uid=123 initial.gid=456 initial.mode=0777

    # Validation
    hyperve start foo-path1
    hyperve start foo-path2
    hyperve start foo-path3
    ! hyperve start foo-path4 || false
    hyperve start foo-path5
    hyperve start foo-path6

    [ "$(hyperve file pull foo-path1/foo/hello -)" = "path1" ]
    [ "$(hyperve file pull foo-path2/foo/hello -)" = "path2" ]
    [ "$(hyperve file pull foo-path3/foo/hello -)" = "path3" ]
    [ "$(hyperve file pull foo-path5/foo/hello -)" = "path1" ]
    [ "$(hyperve exec foo-path6 -- stat -c \"%u %g %a\" /foo)" = "123 456 777" ]

    # Cleanup
    hyperve delete -f foo-main foo-path1 foo-path2 foo-path3 foo-path4 foo-path5 foo-path6
    hyperve storage volume delete "${POOL}" foo
}
