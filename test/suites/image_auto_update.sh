test_image_auto_update() {
    if hyperve image alias list --format=csv --columns=a | grep -q "^testimage$"; then
        hyperve image delete testimage
    fi

    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR
    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    (HYPERVE_DIR=${HYPERVE2_DIR} deps/import-busybox --alias testimage --public)
    fp1="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve image info testimage | awk '/^Fingerprint/ {print $2}')"

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve remote add l2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"
    hyperve init l2:testimage c1

    # Now the first image image is in the local store, since it was
    # downloaded to create c1.
    alias="$(hyperve image info "${fp1}" | awk '{if ($1 == "Alias:") {print $2}}')"
    [ "${alias}" = "testimage" ]

    # Delete the first image from the remote store and replace it with a
    # new one with a different fingerprint (passing "--template create"
    # will do that).
    (HYPERVE_DIR=${HYPERVE2_DIR} hyperve image delete testimage)
    (HYPERVE_DIR=${HYPERVE2_DIR} deps/import-busybox --alias testimage --public --template create)
    fp2="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve image info testimage | awk '/^Fingerprint/ {print $2}')"
    [ "${fp1}" != "${fp2}" ]

    # Restart the server to force an image refresh immediately
    # shellcheck disable=2153
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    # Check that the first image got deleted from the local storage
    #
    # XXX: Since the auto-update logic runs asynchronously we need to wait
    #      a little bit before it actually completes.
    retries=600
    while [ "${retries}" != "0" ]; do
        if hyperve image info "${fp1}" > /dev/null 2>&1; then
            sleep 2
            retries=$((retries - 1))
            continue
        fi
        break
    done

    if [ "${retries}" -eq 0 ]; then
        echo "First image ${fp1} not deleted from local store"
        return 1
    fi

    # The second image replaced the first one in the local storage.
    alias="$(hyperve image info "${fp2}" | awk '{if ($1 == "Alias:") {print $2}}')"
    [ "${alias}" = "testimage" ]

    hyperve delete c1
    hyperve remote remove l2
    hyperve image delete "${fp2}"
    kill_hyperve "$HYPERVE2_DIR"
}
