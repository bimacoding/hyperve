test_migration() {
    # shellcheck disable=2153
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return

    # setup a second HyperVE
    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR hyperve_backend
    # shellcheck disable=2153
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    # workaround for kernel/criu
    umount /sys/kernel/debug > /dev/null 2>&1 || true

    token="$(hyperve config trust add foo -q)"
    # shellcheck disable=2153
    hyperve_remote remote add l1 "${HYPERVE_ADDR}" --accept-certificate --token "${token}"

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve_remote remote add l2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"

    migration "$HYPERVE2_DIR"

    # This should only run on lvm and when the backend is not random. Otherwise
    # we might perform existence checks for files or dirs that won't be available
    # since the logical volume is not mounted when the container is not running.
    # shellcheck disable=2153
    if [ "${HYPERVE_BACKEND}" = "lvm" ]; then
        # Test that non-thinpool lvm backends work fine with migration.

        # shellcheck disable=2039,3043
        local storage_pool1 storage_pool2
        # shellcheck disable=2153
        storage_pool1="hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-migration"
        storage_pool2="hypervetest-$(basename "${HYPERVE2_DIR}")-non-thinpool-lvm-migration"
        hyperve_remote storage create l1:"$storage_pool1" lvm lvm.use_thinpool=false size=1GiB volume.size=25MiB
        hyperve_remote profile device set l1:default root pool "$storage_pool1"

        hyperve_remote storage create l2:"$storage_pool2" lvm lvm.use_thinpool=false size=1GiB volume.size=25MiB
        hyperve_remote profile device set l2:default root pool "$storage_pool2"

        migration "$HYPERVE2_DIR"

        hyperve_remote profile device set l1:default root pool "hypervetest-$(basename "${HYPERVE_DIR}")"
        hyperve_remote profile device set l2:default root pool "hypervetest-$(basename "${HYPERVE2_DIR}")"

        hyperve_remote storage delete l1:"$storage_pool1"
        hyperve_remote storage delete l2:"$storage_pool2"
    fi

    if [ "${HYPERVE_BACKEND}" = "zfs" ]; then
        # Test that block mode zfs backends work fine with migration.
        for fs in "ext4" "btrfs" "xfs"; do
            if ! command -v "mkfs.${fs}" > /dev/null 2>&1; then
                echo "==> SKIP: Skipping block mode test on ${fs} due to missing tools."
                continue
            fi

            # shellcheck disable=2039,3043
            local storage_pool1 storage_pool2
            # shellcheck disable=2153
            storage_pool1="hypervetest-$(basename "${HYPERVE_DIR}")-block-mode"
            storage_pool2="hypervetest-$(basename "${HYPERVE2_DIR}")-block-mode"
            hyperve_remote storage create l1:"$storage_pool1" zfs size=1GiB volume.zfs.block_mode=true volume.block.filesystem="${fs}"
            hyperve_remote profile device set l1:default root pool "$storage_pool1"

            hyperve_remote storage create l2:"$storage_pool2" zfs size=1GiB volume.zfs.block_mode=true volume.block.filesystem="${fs}"
            hyperve_remote profile device set l2:default root pool "$storage_pool2"

            migration "$HYPERVE2_DIR"

            hyperve_remote profile device set l1:default root pool "hypervetest-$(basename "${HYPERVE_DIR}")"
            hyperve_remote profile device set l2:default root pool "hypervetest-$(basename "${HYPERVE2_DIR}")"

            hyperve_remote storage delete l1:"$storage_pool1"
            hyperve_remote storage delete l2:"$storage_pool2"
        done
    fi

    hyperve_remote remote remove l1
    hyperve_remote remote remove l2
    kill_hyperve "$HYPERVE2_DIR"
}

migration() {
    # shellcheck disable=2039,3043
    local hyperve2_dir hyperve_backend hyperve2_backend
    hyperve2_dir="$1"
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    hyperve2_backend=$(storage_backend "$hyperve2_dir")
    ensure_import_testimage

    hyperve_remote init testimage nonlive
    # test moving snapshots
    hyperve_remote config set l1:nonlive user.tester foo
    hyperve_remote snapshot create l1:nonlive
    hyperve_remote config unset l1:nonlive user.tester
    hyperve_remote move l1:nonlive l2:
    hyperve_remote config show l2:nonlive/snap0 | grep user.tester | grep foo

    # This line exists so that the container's storage volume is mounted when we
    # perform existence check for various files.
    hyperve_remote start l2:nonlive
    # FIXME: make this backend agnostic
    if [ "$hyperve2_backend" != "lvm" ] && [ "$hyperve2_backend" != "zfs" ] && [ "$hyperve2_backend" != "ceph" ] && [ "$hyperve2_backend" != "linstor" ] && [ "$hyperve2_backend" != "truenas" ]; then
        [ -d "${hyperve2_dir}/containers/nonlive/rootfs" ]
    fi
    hyperve_remote stop l2:nonlive --force

    [ ! -d "${HYPERVE_DIR}/containers/nonlive" ]
    # FIXME: make this backend agnostic
    if [ "$hyperve2_backend" = "dir" ]; then
        [ -d "${hyperve2_dir}/containers-snapshots/nonlive/snap0/rootfs/bin" ]
    fi

    hyperve_remote copy l2:nonlive l1:nonlive2 --mode=push
    # This line exists so that the container's storage volume is mounted when we
    # perform existence check for various files.
    hyperve_remote start l2:nonlive
    [ -d "${HYPERVE_DIR}/containers/nonlive2" ]
    # FIXME: make this backend agnostic
    if [ "$hyperve2_backend" != "lvm" ] && [ "$hyperve2_backend" != "zfs" ] && [ "$hyperve2_backend" != "ceph" ] && [ "$hyperve2_backend" != "linstor" ] && [ "$hyperve2_backend" != "truenas" ]; then
        [ -d "${hyperve2_dir}/containers/nonlive/rootfs/bin" ]
    fi

    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/nonlive2/snap0/rootfs/bin" ]
    fi

    hyperve_remote copy l1:nonlive2/snap0 l2:nonlive3 --mode=relay
    # FIXME: make this backend agnostic
    if [ "$hyperve2_backend" != "lvm" ] && [ "$hyperve2_backend" != "zfs" ] && [ "$hyperve2_backend" != "ceph" ] && [ "$hyperve2_backend" != "linstor" ] && [ "$hyperve2_backend" != "truenas" ]; then
        [ -d "${hyperve2_dir}/containers/nonlive3/rootfs/bin" ]
    fi
    hyperve_remote delete l2:nonlive3 --force

    hyperve_remote stop l2:nonlive --force
    hyperve_remote copy l2:nonlive l2:nonlive2 --mode=push
    # should have the same base image tag
    [ "$(hyperve_remote config get l2:nonlive volatile.base_image)" = "$(hyperve_remote config get l2:nonlive2 volatile.base_image)" ]
    # check that nonlive2 has a new addr in volatile
    [ "$(hyperve_remote config get l2:nonlive volatile.eth0.hwaddr)" != "$(hyperve_remote config get l2:nonlive2 volatile.eth0.hwaddr)" ]

    hyperve_remote config unset l2:nonlive volatile.base_image
    hyperve_remote copy l2:nonlive l1:nobase
    hyperve_remote delete l1:nobase

    hyperve_remote start l1:nonlive2
    hyperve_remote list l1: | grep RUNNING | grep nonlive2
    hyperve_remote delete l1:nonlive2 l2:nonlive2 --force

    hyperve_remote launch testimage cccp
    hyperve_remote copy l1:cccp l2:udssr --stateless
    hyperve_remote delete l2:udssr --force
    hyperve_remote copy l1:cccp l2:udssr --stateless --mode=push
    hyperve_remote delete l2:udssr --force
    hyperve_remote copy l1:cccp l2:udssr --stateless --mode=relay
    hyperve_remote delete l2:udssr --force

    hyperve_remote move l1:cccp l2:udssr --stateless
    hyperve_remote delete l2:udssr --force
    hyperve_remote launch testimage cccp
    hyperve_remote move l1:cccp l2:udssr --stateless --mode=push
    hyperve_remote delete l2:udssr --force
    hyperve_remote launch testimage cccp
    hyperve_remote move l1:cccp l2:udssr --stateless --mode=relay
    hyperve_remote delete l2:udssr --force

    hyperve_remote start l2:nonlive
    hyperve_remote list l2: | grep RUNNING | grep nonlive
    hyperve_remote delete l2:nonlive --force

    # Get container's pool.
    pool=$(hyperve config profile device get default root pool)
    remote_pool=$(hyperve_remote config profile device get l2:default root pool)

    # Test container only copies
    hyperve init testimage cccp

    hyperve storage volume set "${pool}" container/cccp user.foo=snap0
    echo "before" | hyperve file push - cccp/blah
    hyperve snapshot create cccp
    hyperve storage volume set "${pool}" container/cccp user.foo=snap1
    hyperve snapshot create cccp
    echo "after" | hyperve file push - cccp/blah
    hyperve storage volume set "${pool}" container/cccp user.foo=postsnap1

    # Check storage volume creation times are set.
    hyperve query /1.0/storage-pools/"${pool}"/volumes/container/cccp | jq .created_at | grep -Fv '0001-01-01T00:00:00Z'
    hyperve query /1.0/storage-pools/"${pool}"/volumes/container/cccp/snapshots/snap0 | jq .created_at | grep -Fv '0001-01-01T00:00:00Z'

    # Local container only copy.
    hyperve copy cccp udssr --instance-only
    [ "$(hyperve info udssr | grep -c snap)" -eq 0 ]
    [ "$(hyperve file pull udssr/blah -)" = "after" ]
    hyperve delete udssr

    # Local container with snapshots copy.
    hyperve copy cccp udssr
    [ "$(hyperve info udssr | grep -c snap)" -eq 2 ]
    [ "$(hyperve file pull udssr/blah -)" = "after" ]
    hyperve storage volume show "${pool}" container/udssr
    hyperve storage volume get "${pool}" container/udssr user.foo | grep -Fx "postsnap1"
    hyperve storage volume get "${pool}" container/udssr/snap0 user.foo | grep -Fx "snap0"
    hyperve storage volume get "${pool}" container/udssr/snap1 user.foo | grep -Fx "snap1"
    hyperve delete udssr

    # Remote container only copy.
    hyperve_remote copy l1:cccp l2:udssr --instance-only
    [ "$(hyperve_remote info l2:udssr | grep -c snap)" -eq 0 ]
    [ "$(hyperve_remote file pull l2:udssr/blah -)" = "after" ]
    hyperve_remote delete l2:udssr

    # Remote container with snapshots copy.
    hyperve_remote copy l1:cccp l2:udssr
    [ "$(hyperve_remote info l2:udssr | grep -c snap)" -eq 2 ]
    [ "$(hyperve_remote file pull l2:udssr/blah -)" = "after" ]
    hyperve_remote storage volume show l2:"${remote_pool}" container/udssr
    hyperve_remote storage volume get l2:"${remote_pool}" container/udssr user.foo | grep -Fx "postsnap1"
    hyperve_remote storage volume get l2:"${remote_pool}" container/udssr/snap0 user.foo | grep -Fx "snap0"
    hyperve_remote storage volume get l2:"${remote_pool}" container/udssr/snap1 user.foo | grep -Fx "snap1"
    hyperve_remote delete l2:udssr

    # Remote container only move.
    hyperve_remote move l1:cccp l2:udssr --instance-only --mode=relay
    ! hyperve_remote info l1:cccp || false
    [ "$(hyperve_remote info l2:udssr | grep -c snap)" -eq 0 ]
    hyperve_remote delete l2:udssr

    hyperve_remote init testimage l1:cccp
    hyperve_remote snapshot create l1:cccp
    hyperve_remote snapshot create l1:cccp

    # Remote container with snapshots move.
    hyperve_remote move l1:cccp l2:udssr --mode=push
    ! hyperve_remote info l1:cccp || false
    [ "$(hyperve_remote info l2:udssr | grep -c snap)" -eq 2 ]
    hyperve_remote delete l2:udssr

    # Test container only copies
    hyperve init testimage cccp
    hyperve snapshot create cccp
    hyperve snapshot create cccp

    # Local container with snapshots move.
    hyperve move cccp udssr --mode=pull
    ! hyperve info cccp || false
    [ "$(hyperve info udssr | grep -c snap)" -eq 2 ]
    hyperve delete udssr

    if [ "$hyperve_backend" = "zfs" ] || [ "$hyperve_backend" = "truenas" ] || [ "$hyperve_backend" = "ceph" ]; then
        # Test container only copies when clone_copy is set to false.
        clone_copy_key="${hyperve_backend}.clone_copy"
        if [ "$hyperve_backend" = "ceph" ]; then
            clone_copy_key="ceph.rbd.clone_copy"
        fi

        hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")" "${clone_copy_key}" false
        hyperve init testimage cccp
        hyperve snapshot create cccp
        hyperve snapshot create cccp

        # Test container only copies when zfs.clone_copy is set to false.
        hyperve copy cccp udssr --instance-only
        [ "$(hyperve info udssr | grep -c snap)" -eq 0 ]
        hyperve delete udssr

        # Test container with snapshots copy when zfs.clone_copy is set to false.
        hyperve copy cccp udssr
        [ "$(hyperve info udssr | grep -c snap)" -eq 2 ]
        hyperve delete cccp
        hyperve delete udssr

        hyperve storage unset "hypervetest-$(basename "${HYPERVE_DIR}")" "${clone_copy_key}"
    fi

    hyperve_remote init testimage l1:c1
    hyperve_remote copy l1:c1 l2:c2
    hyperve_remote copy l1:c1 l2:c2 --refresh

    hyperve_remote start l1:c1 l2:c2

    # Make sure the testfile doesn't exist
    ! hyperve file pull l1:c1 -- /root/testfile1 || false
    ! hyperve file pull l2:c2 -- /root/testfile1 || false

    #hyperve_remote start l1:c1 l2:c2

    # Containers may not be running when refreshing
    ! hyperve_remote copy l1:c1 l2:c2 --refresh || false

    # Create test file in c1
    echo test | hyperve_remote file push - l1:c1/root/testfile1

    hyperve_remote stop -f l1:c1 l2:c2

    # Refresh the container and validate the contents
    hyperve_remote copy l1:c1 l2:c2 --refresh
    hyperve_remote start l2:c2
    hyperve_remote file pull l2:c2/root/testfile1 .
    [ "$(cat testfile1)" = "test" ]
    rm testfile1
    hyperve_remote stop -f l2:c2

    # Change the files modification time by adding one nanosecond.
    # Perform the change on the test runner since the busybox instances `touch` doesn't support setting nanoseconds.
    hyperve_remote start l1:c1
    c1_pid="$(hyperve_remote query l1:/1.0/instances/c1?recursion=1 | jq -r .state.pid)"
    mtime_old="$(stat -c %y "/proc/${c1_pid}/root/root/testfile1")"
    mtime_old_ns="$(date -d "$mtime_old" +%N | sed 's/^0*//')"

    # Ensure the final nanoseconds are padded with zeros to create a valid format.
    mtime_new_ns="$(printf "%09d\n" "$((mtime_old_ns + 1))")"
    mtime_new="$(date -d "$mtime_old" "+%Y-%m-%d %H:%M:%S.${mtime_new_ns} %z")"
    hyperve_remote stop -f l1:c1

    # Before setting the new mtime create a local copy too.
    hyperve_remote copy l1:c1 l1:c2

    # Change the modification time.
    hyperve_remote start l1:c1
    c1_pid="$(hyperve_remote query l1:/1.0/instances/c1?recursion=1 | jq -r .state.pid)"
    touch -m -d "$mtime_new" "/proc/${c1_pid}/root/root/testfile1"
    hyperve_remote stop -f l1:c1

    # Starting from rsync 3.1.3 it should discover the change of +1 nanosecond.
    # Check if the file got refreshed to a different remote.
    hyperve_remote copy l1:c1 l2:c2 --refresh
    hyperve_remote start l1:c1 l2:c2
    c1_pid="$(hyperve_remote query l1:/1.0/instances/c1?recursion=1 | jq -r .state.pid)"
    c2_pid="$(hyperve_remote query l2:/1.0/instances/c2?recursion=1 | jq -r .state.pid)"
    [ "$(stat "/proc/${c1_pid}/root/root/testfile1" -c %y)" = "$(stat "/proc/${c2_pid}/root/root/testfile1" -c %y)" ]
    hyperve_remote stop -f l1:c1 l2:c2

    # Check if the file got refreshed locally.
    hyperve_remote copy l1:c1 l1:c2 --refresh
    hyperve_remote start l1:c1 l1:c2
    c1_pid="$(hyperve_remote query l1:/1.0/instances/c1?recursion=1 | jq -r .state.pid)"
    c2_pid="$(hyperve_remote query l1:/1.0/instances/c2?recursion=1 | jq -r .state.pid)"
    [ "$(stat "/proc/${c1_pid}/root/root/testfile1" -c %y)" = "$(stat "/proc/${c2_pid}/root/root/testfile1" -c %y)" ]
    hyperve_remote rm -f l1:c2
    hyperve_remote stop -f l1:c1

    # This will create snapshot c1/snap0 with test device and expiry date.
    hyperve_remote config device add l1:c1 testsnapdev none
    hyperve_remote config set l1:c1 snapshots.expiry '1d'
    hyperve_remote snapshot create l1:c1
    hyperve_remote config device remove l1:c1 testsnapdev
    hyperve_remote config device add l1:c1 testdev none

    # Remove the testfile from c1 and refresh again
    hyperve_remote file delete l1:c1/root/testfile1
    hyperve_remote copy l1:c1 l2:c2 --refresh --instance-only
    hyperve_remote start l2:c2
    ! hyperve_remote file pull l2:c2/root/testfile1 . || false
    hyperve_remote stop -f l2:c2

    # Check whether snapshot c2/snap0 has been created with its config intact.
    ! hyperve_remote config show l2:c2/snap0 || false
    hyperve_remote copy l1:c1 l2:c2 --refresh
    hyperve_remote ls l2:
    hyperve_remote config show l2:c2/snap0
    ! hyperve_remote config show l2:c2/snap0 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false
    hyperve_remote config device get l2:c2 testdev type | grep -q 'none'
    hyperve_remote snapshot restore l2:c2 snap0
    hyperve_remote config device get l2:c2 testsnapdev type | grep -q 'none'

    # This will create snapshot c2/snap1
    hyperve_remote snapshot create l2:c2
    hyperve_remote config show l2:c2/snap1

    # This should remove c2/snap1
    hyperve_remote copy l1:c1 l2:c2 --refresh
    ! hyperve_remote config show l2:c2/snap1 || false

    # Refreshing back to the source keeps its matching snapshot.
    created_at="$(hyperve_remote query l1:/1.0/instances/c1/snapshots/snap0 | jq -r .created_at)"
    hyperve_remote copy l2:c2 l1:c1 --refresh
    [ "$(hyperve_remote query l1:/1.0/instances/c1/snapshots/snap0 | jq -r .created_at)" = "${created_at}" ]

    hyperve_remote rm -f l1:c1 l2:c2

    # Perform near-live migration tests between two servers.
    if [ "${hyperve_backend}" = "zfs" ] || [ "${hyperve_backend}" = "btrfs" ]; then
        hyperve_remote launch testimage l1:c1
        hyperve_remote config set l1:c1 boot.host_shutdown_timeout=1

        # An incremental transfer is only meaningful for a stateless move.
        ! hyperve_remote move l1:c1 l2:c1 --refresh || false

        # c1 can be moved to the other server while running.
        hyperve_remote move l1:c1 l2:c1 --stateless --refresh
        hyperve_remote info l2:c1 | grep -q "Status: RUNNING"

        # The source instance is gone.
        ! hyperve_remote info l1:c1 || false

        # The pre-copy snapshots were removed from the target.
        [ "$(hyperve_remote query l2:/1.0/instances/c1/snapshots | jq 'length')" = "0" ]

        # A snapshot keeps following the instance across repeated moves.
        hyperve_remote snapshot create l2:c1 snap0
        INC_LOCAL='' hyperve_remote exec l2:c1 -- sh -c "echo to-l1 > /root/marker"
        hyperve_remote move l2:c1 l1:c1 --stateless --refresh
        INC_LOCAL='' hyperve_remote exec l1:c1 -- cat /root/marker | grep -Fx "to-l1"
        INC_LOCAL='' hyperve_remote exec l1:c1 -- sh -c "echo to-l2 > /root/marker"
        hyperve_remote move l1:c1 l2:c1 --stateless --refresh
        INC_LOCAL='' hyperve_remote exec l2:c1 -- cat /root/marker | grep -Fx "to-l2"
        INC_LOCAL='' hyperve_remote exec l2:c1 -- sh -c "echo back-to-l1 > /root/marker"
        hyperve_remote move l2:c1 l1:c1 --stateless --refresh
        INC_LOCAL='' hyperve_remote exec l1:c1 -- cat /root/marker | grep -Fx "back-to-l1"
        [ "$(hyperve_remote query l1:/1.0/instances/c1/snapshots | jq 'length')" = "1" ]

        # The received snapshot stays read-only.
        if [ "${hyperve_backend}" = "btrfs" ]; then
            btrfs property get "${HYPERVE_DIR}/storage-pools/${pool}/containers-snapshots/c1/snap0" ro | grep -Fx "ro=true"
        fi

        # A stopped container falls back to a regular move.
        hyperve_remote stop -f l1:c1
        hyperve_remote move l1:c1 l2:c1 --stateless --refresh
        hyperve_remote info l2:c1 | grep -q "Status: STOPPED"
        [ "$(hyperve_remote query l2:/1.0/instances/c1/snapshots | jq 'length')" = "1" ]

        hyperve_remote rm -f l2:c1
    fi

    remote_pool1="hypervetest-$(basename "${HYPERVE_DIR}")"
    remote_pool2="hypervetest-$(basename "${hyperve2_dir}")"

    hyperve_remote storage volume create l1:"$remote_pool1" vol1
    hyperve_remote storage volume set l1:"$remote_pool1" vol1 user.foo=snap0vol1
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol1
    hyperve_remote storage volume set l1:"$remote_pool1" vol1 user.foo=snap1vol1
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol1
    hyperve_remote storage volume set l1:"$remote_pool1" vol1 user.foo=postsnap1vol1

    # remote storage volume and snapshots migration in "pull" mode
    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol2"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2 user.foo | grep -Fx "postsnap1vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap0 user.foo | grep -Fx "snap0vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap1 user.foo | grep -Fx "snap1vol1"
    hyperve_remote storage volume delete l2:"$remote_pool2" vol2

    # check moving volume and snapshots.
    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l1:"$remote_pool1/vol2"
    hyperve_remote storage volume move l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol3"
    ! hyperve_remote storage volume show l1:"$remote_pool1" vol2 || false
    hyperve_remote storage volume get l2:"$remote_pool2" vol3 user.foo | grep -Fx "postsnap1vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol3/snap0 user.foo | grep -Fx "snap0vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol3/snap1 user.foo | grep -Fx "snap1vol1"
    hyperve_remote storage volume delete l2:"$remote_pool2" vol3

    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol2" --volume-only
    hyperve_remote storage volume get l2:"$remote_pool2" vol2 user.foo | grep -Fx "postsnap1vol1"
    ! hyperve_remote storage volume show l2:"$remote_pool2" vol2/snap0 || false
    ! hyperve_remote storage volume show l2:"$remote_pool2" vol2/snap1 || false
    hyperve_remote storage volume delete l2:"$remote_pool2" vol2

    # remote storage volume and snapshots migration refresh in "pull" mode
    hyperve_remote storage volume set l1:"$remote_pool1" vol1 user.foo=snapremovevol1
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol1 snapremove
    hyperve_remote storage volume set l1:"$remote_pool1" vol1 user.foo=postsnap1vol1
    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol2" --refresh
    hyperve_remote storage volume delete l1:"$remote_pool1" vol1

    hyperve_remote storage volume get l2:"$remote_pool2" vol2 user.foo | grep -Fx "postsnap1vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap0 user.foo | grep -Fx "snap0vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap1 user.foo | grep -Fx "snap1vol1"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snapremove user.foo | grep -Fx "snapremovevol1"

    # check remote storage volume refresh from a different volume
    hyperve_remote storage volume create l1:"$remote_pool1" vol3
    hyperve_remote storage volume set l1:"$remote_pool1" vol3 user.foo=snap0vol3
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol3
    hyperve_remote storage volume set l1:"$remote_pool1" vol3 user.foo=snap1vol3
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol3
    hyperve_remote storage volume set l1:"$remote_pool1" vol3 user.foo=snap2vol3
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol3
    hyperve_remote storage volume set l1:"$remote_pool1" vol3 user.foo=postsnap1vol3

    # check snapshot volumes and snapshots are refreshed
    hyperve_remote storage volume copy l1:"$remote_pool1/vol3" l2:"$remote_pool2/vol2" --refresh
    hyperve_remote storage volume ls l2:"$remote_pool2"
    hyperve_remote storage volume delete l1:"$remote_pool1" vol3
    hyperve_remote storage volume get l2:"$remote_pool2" vol2 user.foo | grep -Fx "postsnap1vol1" # FIXME Should be postsnap1vol3
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap0 user.foo | grep -Fx "snap0vol3"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap1 user.foo | grep -Fx "snap1vol3"
    hyperve_remote storage volume get l2:"$remote_pool2" vol2/snap2 user.foo | grep -Fx "snap2vol3"
    ! hyperve_remote storage volume show l2:"$remote_pool2" vol2/snapremove || false

    hyperve_remote storage volume delete l2:"$remote_pool2" vol2

    # remote storage volume migration in "push" mode
    hyperve_remote storage volume create l1:"$remote_pool1" vol1
    hyperve_remote storage volume create l1:"$remote_pool1" vol2
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol2

    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol2" --mode=push
    hyperve_remote storage volume move l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol3" --mode=push
    ! hyperve_remote storage volume list l1:"$remote_pool1/vol1" || false
    hyperve_remote storage volume copy l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol4" --volume-only --mode=push
    hyperve_remote storage volume copy l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol5" --mode=push
    hyperve_remote storage volume move l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol6" --mode=push

    hyperve_remote storage volume delete l2:"$remote_pool2" vol2
    hyperve_remote storage volume delete l2:"$remote_pool2" vol3
    hyperve_remote storage volume delete l2:"$remote_pool2" vol4
    hyperve_remote storage volume delete l2:"$remote_pool2" vol5
    hyperve_remote storage volume delete l2:"$remote_pool2" vol6

    # remote storage volume migration in "relay" mode
    hyperve_remote storage volume create l1:"$remote_pool1" vol1
    hyperve_remote storage volume create l1:"$remote_pool1" vol2
    hyperve_remote storage volume snapshot create l1:"$remote_pool1" vol2

    hyperve_remote storage volume copy l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol2" --mode=relay
    hyperve_remote storage volume move l1:"$remote_pool1/vol1" l2:"$remote_pool2/vol3" --mode=relay
    ! hyperve_remote storage volume list l1:"$remote_pool1/vol1" || false
    hyperve_remote storage volume copy l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol4" --volume-only --mode=relay
    hyperve_remote storage volume copy l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol5" --mode=relay
    hyperve_remote storage volume move l1:"$remote_pool1/vol2" l2:"$remote_pool2/vol6" --mode=relay

    hyperve_remote storage volume delete l2:"$remote_pool2" vol2
    hyperve_remote storage volume delete l2:"$remote_pool2" vol3
    hyperve_remote storage volume delete l2:"$remote_pool2" vol4
    hyperve_remote storage volume delete l2:"$remote_pool2" vol5
    hyperve_remote storage volume delete l2:"$remote_pool2" vol6

    # Test migration when rsync compression is disabled
    hyperve_remote storage set l1:"$remote_pool1" rsync.compression false
    hyperve_remote storage volume create l1:"$remote_pool1" foo
    hyperve_remote storage volume copy l1:"$remote_pool1"/foo l2:"$remote_pool2"/bar
    hyperve_remote storage volume delete l1:"$remote_pool1" foo
    hyperve_remote storage volume delete l2:"$remote_pool2" bar
    hyperve_remote storage unset l1:"$remote_pool1" rsync.compression

    # Test block volume migration through the generic transport
    hyperve_remote storage create l1:"${remote_pool1}-dir" dir
    hyperve_remote storage create l2:"${remote_pool2}-dir" dir
    hyperve_remote storage volume create l1:"${remote_pool1}-dir" blockvol --type=block size=16MiB

    block_vol1="${HYPERVE_DIR}/storage-pools/${remote_pool1}-dir/custom/default_blockvol/root.img"
    block_vol2="${hyperve2_dir}/storage-pools/${remote_pool2}-dir/custom/default_blockvol/root.img"
    dd if=/dev/urandom of="${block_vol1}" bs=1M seek=2 count=1 conv=notrunc
    dd if=/dev/urandom of="${block_vol1}" bs=1M seek=12 count=1 conv=notrunc
    hyperve_remote storage volume snapshot create l1:"${remote_pool1}-dir" blockvol snap0
    dd if=/dev/urandom of="${block_vol1}" bs=1M seek=7 count=1 conv=notrunc

    hyperve_remote storage volume copy l1:"${remote_pool1}-dir/blockvol" l2:"${remote_pool2}-dir/blockvol"
    cmp "${block_vol1}" "${block_vol2}"
    cmp "${HYPERVE_DIR}/storage-pools/${remote_pool1}-dir/custom-snapshots/default_blockvol/snap0/root.img" "${hyperve2_dir}/storage-pools/${remote_pool2}-dir/custom-snapshots/default_blockvol/snap0/root.img"
    hyperve_remote storage volume delete l2:"${remote_pool2}-dir" blockvol

    hyperve_remote storage volume copy l1:"${remote_pool1}-dir/blockvol" l2:"${remote_pool2}-dir/blockvol" --mode=push --volume-only
    cmp "${block_vol1}" "${block_vol2}"
    hyperve_remote storage volume delete l2:"${remote_pool2}-dir" blockvol

    # Same transfer without compression
    hyperve_remote storage set l1:"${remote_pool1}-dir" rsync.compression false
    hyperve_remote storage volume copy l1:"${remote_pool1}-dir/blockvol" l2:"${remote_pool2}-dir/blockvol" --volume-only
    cmp "${block_vol1}" "${block_vol2}"
    hyperve_remote storage volume delete l2:"${remote_pool2}-dir" blockvol

    hyperve_remote storage volume delete l1:"${remote_pool1}-dir" blockvol
    hyperve_remote storage delete l1:"${remote_pool1}-dir"
    hyperve_remote storage delete l2:"${remote_pool2}-dir"

    # Test some migration between projects
    hyperve_remote project create l1:proj -c features.images=false -c features.profiles=false
    hyperve_remote project switch l1:proj

    hyperve_remote init testimage l1:c1
    hyperve_remote copy l1:c1 l2:
    hyperve_remote start l2:c1
    hyperve_remote delete l2:c1 -f

    hyperve_remote snapshot create l1:c1
    hyperve_remote snapshot create l1:c1
    hyperve_remote snapshot create l1:c1
    hyperve_remote copy l1:c1 l2:
    hyperve_remote start l2:c1
    hyperve_remote stop l2:c1 -f
    hyperve_remote delete l1:c1

    hyperve_remote copy l2:c1 l1:
    hyperve_remote start l1:c1
    hyperve_remote delete l1:c1 -f

    hyperve_remote snapshot delete l2:c1 snap0
    hyperve_remote snapshot delete l2:c1 snap1
    hyperve_remote snapshot delete l2:c1 snap2
    hyperve_remote copy l2:c1 l1:
    hyperve_remote start l1:c1
    hyperve_remote delete l1:c1 -f
    hyperve_remote delete l2:c1 -f

    hyperve_remote project switch l1:default
    hyperve_remote project delete l1:proj

    # Check migration with invalid snapshot config (disks attached with missing source pool and source path).
    hyperve_remote init testimage l1:c1
    hyperve_remote storage create l1:dir dir
    hyperve_remote storage volume create l1:dir vol1
    hyperve_remote storage volume attach l1:dir vol1 c1 vol1 /mnt
    mkdir "$HYPERVE_DIR/testvol2"
    hyperve_remote config device add l1:c1 vol2 disk source="$HYPERVE_DIR/testvol2" path=/vol2
    hyperve_remote snapshot create l1:c1 # Take snapshot with disk devices still attached.
    hyperve_remote config device remove c1 vol1
    hyperve_remote config device remove c1 vol2
    rmdir "$HYPERVE_DIR/testvol2"
    hyperve_remote copy l1:c1 l2:
    hyperve_remote info l2:c1 | grep snap0
    hyperve_remote delete l1:c1 -f
    hyperve_remote delete l2:c1 -f
    hyperve_remote storage volume delete l1:dir vol1
    hyperve_remote storage delete l1:dir

    # Copying from a snapshot takes the dependent volume from the matching snapshot
    hyperve_remote init testimage l1:c1
    hyperve_remote storage volume create l1:"$remote_pool1" vol4
    hyperve_remote config device add l1:c1 vol4 disk pool="$remote_pool1" source=vol4 path=/mnt/vol4 dependent=true
    hyperve_remote start l1:c1
    INC_LOCAL='' hyperve_remote exec l1:c1 -- sh -c 'echo before > /root/f; echo before > /mnt/vol4/f'
    hyperve_remote stop l1:c1
    hyperve_remote snapshot create l1:c1 snap0
    hyperve_remote start l1:c1
    INC_LOCAL='' hyperve_remote exec l1:c1 -- sh -c 'echo after > /root/f; echo after > /mnt/vol4/f'
    hyperve_remote copy l1:c1/snap0 l2:c2 -s "$remote_pool2" -d vol4,pool="$remote_pool2" -d vol4,source=vol4-copy
    hyperve_remote start l2:c2
    [ "$(INC_LOCAL='' hyperve_remote exec l2:c2 -- cat /root/f)" = "before" ]
    [ "$(INC_LOCAL='' hyperve_remote exec l2:c2 -- cat /mnt/vol4/f)" = "before" ]
    hyperve_remote delete l1:c1 -f
    hyperve_remote delete l2:c2 -f

    # Test optimized refresh
    hyperve_remote init testimage l1:c1
    echo test | hyperve_remote file push - l1:c1/tmp/foo
    hyperve_remote copy l1:c1 l2:c1
    hyperve_remote file pull l2:c1/tmp/foo .
    hyperve_remote snapshot create l1:c1
    echo test | hyperve_remote file push - l1:c1/tmp/bar
    hyperve_remote copy l1:c1 l2:c1 --refresh
    hyperve_remote start l2:c1
    hyperve_remote file pull l2:c1/tmp/foo .
    hyperve_remote file pull l2:c1/tmp/bar .
    hyperve_remote stop l2:c1 -f

    hyperve_remote snapshot restore l2:c1 snap0
    hyperve_remote start l2:c1
    hyperve_remote file pull l2:c1/tmp/foo .
    ! hyperve_remote file pull l2:c1/tmp/bar . || false
    hyperve_remote stop l2:c1 -f

    rm foo bar

    hyperve_remote rm l1:c1
    hyperve_remote rm l2:c1

    hyperve_remote init testimage l1:c1
    # This creates snap0
    hyperve_remote snapshot create l1:c1
    # This creates snap1
    hyperve_remote snapshot create l1:c1
    hyperve_remote copy l1:c1 l2:c1
    # This creates snap2
    hyperve_remote snapshot create l1:c1

    # Delete first snapshot from target
    hyperve_remote snapshot rm l2:c1 snap0

    # Refresh
    hyperve_remote copy l1:c1 l2:c1 --refresh

    hyperve_remote rm -f l1:c1
    hyperve_remote rm -f l2:c1

    # In this scenario the source HyperVE server used to crash due to a missing slice check.
    # Let's test this to make sure it doesn't happen again.
    hyperve_remote init testimage l1:c1
    hyperve_remote copy l1:c1 l2:c1
    hyperve_remote snapshot create l1:c1
    hyperve_remote snapshot create l1:c1

    hyperve_remote copy l1:c1 l2:c1 --refresh
    hyperve_remote copy l1:c1 l2:c1 --refresh

    hyperve_remote rm -f l1:c1
    hyperve_remote rm -f l2:c1

    # On btrfs, this used to cause a failure because btrfs couldn't find the parent subvolume.
    hyperve_remote init testimage l1:c1
    hyperve_remote copy l1:c1 l2:c1
    hyperve_remote snapshot create l1:c1
    hyperve_remote copy l1:c1 l2:c1 --refresh
    hyperve_remote snapshot create l1:c1
    hyperve_remote copy l1:c1 l2:c1 --refresh

    hyperve_remote rm -f l1:c1
    hyperve_remote rm -f l2:c1

    # On btrfs, a snapshot subvolume unknown to the database used to break the copy and leave the target volume behind.
    if [ "${hyperve_backend}" = "btrfs" ]; then
        hyperve_remote init testimage l1:c1
        hyperve_remote snapshot create l1:c1
        btrfs subvolume snapshot -r "${HYPERVE_DIR}/storage-pools/${pool}/containers/c1" "${HYPERVE_DIR}/storage-pools/${pool}/containers-snapshots/c1/orphan"

        hyperve_remote copy l1:c1 l2:c1
        [ "$(hyperve_remote query l2:/1.0/instances/c1/snapshots | jq 'length')" = "1" ]

        hyperve_remote snapshot create l1:c1
        hyperve_remote copy l1:c1 l2:c1 --refresh
        [ "$(hyperve_remote query l2:/1.0/instances/c1/snapshots | jq 'length')" = "2" ]
        [ ! -e "${hyperve2_dir}/storage-pools/${remote_pool}/containers-snapshots/c1/orphan" ]

        btrfs subvolume delete "${HYPERVE_DIR}/storage-pools/${pool}/containers-snapshots/c1/orphan"
        hyperve_remote rm -f l1:c1
        hyperve_remote rm -f l2:c1
    fi

    # On zfs, this used to crash due to a websocket read issue.
    hyperve launch testimage c1
    hyperve snapshot create c1
    hyperve copy c1 l2:c1 --stateless
    hyperve copy c1 l2:c1 --stateless --refresh

    hyperve_remote rm -f l1:c1
    hyperve_remote rm -f l2:c1

    # migrate ISO custom volumes
    truncate -s 8MiB foo.iso
    hyperve storage volume import l1:"${pool}" ./foo.iso iso1
    hyperve storage volume copy l1:"${pool}"/iso1 l2:"${remote_pool}"/iso1

    hyperve storage volume show l2:"${remote_pool}" iso1 | grep -q 'content_type: iso'
    hyperve storage volume move l1:"${pool}"/iso1 l2:"${remote_pool}"/iso2
    hyperve storage volume show l2:"${remote_pool}" iso2 | grep -q 'content_type: iso'
    ! hyperve storage volume show l1:"${pool}" iso1 || false

    hyperve storage volume delete l2:"${remote_pool}" iso1
    hyperve storage volume delete l2:"${remote_pool}" iso2
    rm -f foo.iso

    if ! command -v criu > /dev/null 2>&1; then
        echo "==> SKIP: live migration with CRIU (missing binary)"
        return
    fi

    echo "==> CRIU: starting testing live-migration"
    hyperve_remote launch testimage l1:migratee -c raw.lxc=lxc.console.path=none -c migration.stateful=true

    # Wait for the container to be done booting
    sleep 1

    # Test stateful stop
    hyperve_remote stop --stateful l1:migratee
    hyperve_remote start l1:migratee

    # Test stateful snapshots
    # There is apparently a bug in CRIU that prevents checkpointing an instance that has been started from a
    # checkpoint. So stop instance first before taking stateful snapshot.
    hyperve_remote stop -f l1:migratee
    hyperve_remote start l1:migratee
    hyperve_remote snapshot create --stateful l1:migratee
    hyperve_remote snapshot restore l1:migratee snap0

    # Test live migration of container
    # There is apparently a bug in CRIU that prevents checkpointing an instance that has been started from a
    # checkpoint. So stop instance first before taking stateful snapshot.
    hyperve_remote stop -f l1:migratee
    hyperve_remote start l1:migratee
    hyperve_remote move l1:migratee l2:migratee

    # Test copy of stateful snapshot
    hyperve_remote copy l2:migratee/snap0 l1:migratee
    ! hyperve_remote copy l2:migratee/snap0 l1:migratee-new-name || false

    # Test stateless copies
    hyperve_remote copy --stateless l2:migratee/snap0 l1:migratee-new-name

    # Cleanup
    hyperve_remote delete --force l1:migratee
    hyperve_remote delete --force l2:migratee
    hyperve_remote delete --force l1:migratee-new-name
}
