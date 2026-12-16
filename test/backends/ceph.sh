ceph_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up CEPH backend in ${HYPERVE_DIR}"
}

ceph_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring CEPH backend in ${HYPERVE_DIR}"

    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" ceph volume.size=25MiB ceph.osd.pg_num=8
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

ceph_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down CEPH backend in ${HYPERVE_DIR}"
}
