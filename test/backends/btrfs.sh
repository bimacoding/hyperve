btrfs_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up btrfs backend in ${HYPERVE_DIR}"
}

btrfs_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    # Use a larger pool than other backends as btrfs cannot reclaim its
    # allocated metadata chunks and runs out of space on 1GiB pools.
    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" btrfs size=4GiB
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    echo "==> Configuring btrfs backend in ${HYPERVE_DIR}"
}

btrfs_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down btrfs backend in ${HYPERVE_DIR}"
}
