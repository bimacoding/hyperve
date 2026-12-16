# Test setup helper functions.

ensure_has_localhost_remote() {
    # shellcheck disable=SC2039,3043
    local addr="${1}"

    hyperve remote remove localhost 2>/dev/null || true
    if ! hyperve remote list | grep -q "localhost"; then
        token="$(hyperve config trust add foo -q)"
        hyperve remote add localhost "https://${addr}" --accept-certificate --token "${token}"
    fi
}

ensure_import_testimage() {
    if ! hyperve image alias list --format=csv --columns=a | grep -q "^testimage$"; then
        if [ -e "${HYPERVE_TEST_IMAGE:-}" ]; then
            hyperve image import "${HYPERVE_TEST_IMAGE}" --alias testimage
        else
            if [ ! -e "/bin/busybox" ]; then
                echo "Please install busybox (busybox-static) or set HYPERVE_TEST_IMAGE"
                exit 1
            fi

            if ldd /bin/busybox > /dev/null 2>&1; then
                echo "The testsuite requires /bin/busybox to be a static binary"
                exit 1
            fi

            deps/import-busybox --alias testimage --project "$(hyperve project get-current)"
        fi
    fi
}
