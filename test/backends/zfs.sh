zfs_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up ZFS backend in ${HYPERVE_DIR}"
}

zfs_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring ZFS backend in ${HYPERVE_DIR}"

    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" zfs size=1GiB
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

zfs_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down ZFS backend in ${HYPERVE_DIR}"
}
