truenas_setup() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Setting up TrueNAS backend in ${HYPERVE_DIR}"
}

truenas_configure() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Configuring TrueNAS backend in ${HYPERVE_DIR}"

    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")" truenas "$(truenas_source)/$(uuidgen)" "$(truenas_config)" "$(truenas_allow_insecure)" "$(truenas_api_key)"
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
}

truenas_teardown() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_DIR=$1

    echo "==> Tearing down TrueNAS backend in ${HYPERVE_DIR}"
}

# returns the base truenas source string
truenas_host_dataset() {
    if [ -n "${HYPERVE_TRUENAS_HOST:-}" ]; then
        echo "${HYPERVE_TRUENAS_HOST}:${HYPERVE_TRUENAS_DATASET}"
    else
        echo "${HYPERVE_TRUENAS_DATASET}"
    fi
}

# returns the base truenas source string
truenas_source() {
    echo "source=$(truenas_host_dataset)"
}

truenas_api_key() {
    echo "truenas.api_key=${HYPERVE_TRUENAS_API_KEY:-}"
}

truenas_config() {
    echo "truenas.config=${HYPERVE_TRUENAS_CONFIG:-}"
}

truenas_allow_insecure() {
    echo "truenas.allow_insecure=${HYPERVE_TRUENAS_ALLOW_INSECURE:-}"
}

call_truenas_tool() {
    # usage: call_truenas_tool dataset list -r --no-headers "${truenas_dataset}"
    truenas_hyperve_ctl "--config=${HYPERVE_TRUENAS_CONFIG:-}" "--allow-insecure=${HYPERVE_TRUENAS_ALLOW_INSECURE:-0}" "--host=${HYPERVE_TRUENAS_HOST:-}" "--api-key=${HYPERVE_TRUENAS_API_KEY:-}" "$@"
}
