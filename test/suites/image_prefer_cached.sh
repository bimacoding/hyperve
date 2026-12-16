# In case a cached image matching the desired alias is present, that
# one is preferred, even if the its remote has a more recent one.
test_image_prefer_cached() {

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

    # At this point starting a new container from "testimage" should not
    # result in the new image being downloaded.
    hyperve init l2:testimage c2
    if hyperve image info "${fp2}"; then
        echo "The second image ${fp2} was downloaded and the cached one not used"
        return 1
    fi

    hyperve delete c1
    hyperve delete c2
    hyperve remote remove l2
    hyperve image delete "${fp1}"

    kill_hyperve "$HYPERVE2_DIR"
}
