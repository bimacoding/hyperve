# shellcheck shell=sh

linstor_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up LINSTOR backend in ${HYPERVE_DIR}"
}

linstor_preconfigure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    hyperve config set storage.linstor.controller_connection "${HYPERVE_LINSTOR_CLUSTER}"
    if [ -n "${HYPERVE_LINSTOR_LOCAL_SATELLITE:-}" ]; then
        hyperve config set storage.linstor.satellite.name "${HYPERVE_LINSTOR_LOCAL_SATELLITE}"
    fi
}

linstor_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring LINSTOR backend in ${HYPERVE_DIR}"

    linstor_preconfigure "${HYPERVE_DIR}"
    driver_config="linstor.resource_group.place_count=1 volume.size=25MiB"

    if [ -n "${LINSTOR_PREFIX_OVERRIDE:-}" ]; then
        driver_config="${driver_config} linstor.volume.prefix=${LINSTOR_PREFIX_OVERRIDE}"
    fi

    # shellcheck disable=SC2086
    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" linstor ${driver_config}
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

linstor_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down LINSTOR backend in ${HYPERVE_DIR}"
}
