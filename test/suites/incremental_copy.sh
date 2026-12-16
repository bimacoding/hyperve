test_incremental_copy() {
    # shellcheck disable=2153
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    do_copy "" ""

    # cross-pool copy
    # shellcheck disable=2039,3043
    local source_pool
    source_pool="hypervetest-$(basename "${HYPERVE_DIR}")-dir-pool"
    hyperve storage create "${source_pool}" dir
    do_copy "${source_pool}" "hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve storage rm "${source_pool}"
}

do_copy() {
    # shellcheck disable=2039,3043
    local source_pool="${1}"
    # shellcheck disable=2039,3043
    local target_pool="${2}"

    # Make sure the containers don't exist
    hyperve rm -f c1 c2 || true

    if [ -z "${source_pool}" ]; then
        source_pool=$(hyperve profile device get default root pool)
    fi

    hyperve init testimage c1 -s "${source_pool}"
    hyperve storage volume set "${source_pool}" container/c1 user.foo=main

    # Set size to check this is supported during copy.
    hyperve config device set c1 root size=200MiB

    targetPoolFlag=
    if [ -n "${target_pool}" ]; then
        targetPoolFlag="-s ${target_pool}"
    else
        target_pool="${source_pool}"
    fi

    # Initial copy
    # shellcheck disable=2086
    hyperve copy c1 c2 ${targetPoolFlag}
    hyperve storage volume get "${target_pool}" container/c2 user.foo | grep -Fx "main"

    hyperve start c1 c2

    # Target container may not be running when refreshing
    # shellcheck disable=2086
    ! hyperve copy c1 c2 --refresh ${targetPoolFlag} || false

    # Create test file in c1
    hyperve exec c1 -- touch /root/testfile1

    hyperve stop -f c2

    # Refresh the container and validate the contents
    # shellcheck disable=2086
    hyperve copy c1 c2 --refresh ${targetPoolFlag}
    hyperve start c2
    hyperve exec c2 -- test -f /root/testfile1
    hyperve stop -f c2

    # This will create snapshot c1/snap0
    hyperve storage volume set "${source_pool}" container/c1 user.foo=snap0
    hyperve snapshot create c1
    hyperve storage volume set "${source_pool}" container/c1 user.foo=snap1
    hyperve snapshot create c1
    hyperve storage volume set "${source_pool}" container/c1 user.foo=main

    # Remove the testfile from c1 and refresh again
    hyperve exec c1 -- rm /root/testfile1
    # shellcheck disable=2086
    hyperve copy c1 c2 --refresh --instance-only ${targetPoolFlag}
    hyperve start c2
    ! hyperve exec c2 -- test -f /root/testfile1 || false
    hyperve stop -f c2

    # Check whether snapshot c2/snap0 has been created
    ! hyperve config show c2/snap0 || false
    # shellcheck disable=2086
    hyperve copy c1 c2 --refresh ${targetPoolFlag}
    hyperve config show c2/snap0
    hyperve config show c2/snap1
    hyperve storage volume get "${target_pool}" container/c2 user.foo | grep -Fx "main"
    hyperve storage volume get "${target_pool}" container/c2/snap0 user.foo | grep -Fx "snap0"
    hyperve storage volume get "${target_pool}" container/c2/snap1 user.foo | grep -Fx "snap1"

    # This will create snapshot c2/snap2
    hyperve snapshot create c2
    hyperve config show c2/snap2
    hyperve storage volume snapshot show "${target_pool}" container/c2 snap2

    # This should remove c2/snap2
    # shellcheck disable=2086
    hyperve copy c1 c2 --refresh ${targetPoolFlag}
    ! hyperve config show c2/snap2 || false
    ! hyperve storage volume snapshot show "${target_pool}" container/c2 snap2 || false

    hyperve rm -f c1 c2
}
