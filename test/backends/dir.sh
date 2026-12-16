# Nothing need be done for the dir backed, but we still need some functions.
# This file can also serve as a skel file for what needs to be done to
# implement a new backend.

# Any necessary backend-specific setup
dir_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up directory backend in ${HYPERVE_DIR}"
}

# Do the API voodoo necessary to configure HyperVE to use this backend
dir_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring directory backend in ${HYPERVE_DIR}"

    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" dir
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

dir_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down directory backend in ${HYPERVE_DIR}"
}
