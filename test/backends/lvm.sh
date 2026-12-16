lvm_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up lvm backend in ${HYPERVE_DIR}"
}

lvm_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring lvm backend in ${HYPERVE_DIR}"

    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" lvm volume.size=25MiB size=1GiB
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

lvm_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down lvm backend in ${HYPERVE_DIR}"
}
