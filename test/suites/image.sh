test_image_expiry() {
    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR
    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    ensure_import_testimage

    token="$(hyperve config trust add foo -q)"
    # shellcheck disable=2153
    hyperve_remote remote add l1 "${HYPERVE_ADDR}" --accept-certificate --token "${token}"

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve_remote remote add l2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"

    # Create containers from a remote image in two projects.
    hyperve_remote project create l2:p1 -c features.images=true -c features.profiles=false
    hyperve_remote init l1:testimage l2:c1 --project default
    hyperve_remote project switch l2:p1

    # Reusing the image cached in the default project announces it in p1.
    (HYPERVE_DIR="${HYPERVE2_DIR}" stdbuf -oL hyperve monitor --project p1 --type=lifecycle --format=json > "${TEST_DIR}/p1-events.log" 2>&1) &
    MONITOR=$!
    sleep 1
    hyperve_remote init l1:testimage l2:c2
    sleep 1
    kill "${MONITOR}" || true
    jq -r 'select(.metadata.action == "image-created") | .metadata.source' "${TEST_DIR}/p1-events.log" | grep -q '^/1.0/images/'

    hyperve_remote project switch l2:default

    fp="$(hyperve_remote image info testimage | awk '/^Fingerprint/ {print $2}')"

    # Confirm the image is cached
    [ -n "${fp}" ]
    fpbrief=$(echo "${fp}" | cut -c 1-12)
    hyperve_remote image list l2: | grep -q "${fpbrief}"

    # Test modification of image expiry date
    hyperve_remote image info "l2:${fp}" | grep -q "Expires.*never"
    hyperve_remote image show "l2:${fp}" | sed "s/expires_at.*/expires_at: 3000-01-01T00:00:00-00:00/" | hyperve_remote image edit "l2:${fp}"
    hyperve_remote image info "l2:${fp}" | grep -q "Expires.*3000"

    # Override the upload date for the image record in the default project.
    HYPERVE_DIR="$HYPERVE2_DIR" hyperve admin sql global "UPDATE images SET last_use_date='$(date --rfc-3339=seconds -u -d "2 days ago")' WHERE fingerprint='${fp}' AND project_id = 1" | grep -q "Rows affected: 1"

    # Trigger the expiry
    hyperve_remote config set l2: images.remote_cache_expiry 1

    for _ in $(seq 20); do
        sleep 1
        ! hyperve_remote image list l2: | grep -q "${fpbrief}" && break
    done

    ! hyperve_remote image list l2: | grep -q "${fpbrief}" || false

    # Check image is still in p1 project and has not been expired.
    hyperve_remote image list l2: --project p1 | grep -q "${fpbrief}"

    # Test instance can still be created in p1 project.
    hyperve_remote project switch l2:p1
    hyperve_remote init l1:testimage l2:c3
    hyperve_remote project switch l2:default

    # Override the upload date for the image record in the p1 project.
    HYPERVE_DIR="$HYPERVE2_DIR" hyperve admin sql global "UPDATE images SET last_use_date='$(date --rfc-3339=seconds -u -d "2 days ago")' WHERE fingerprint='${fp}' AND project_id > 1" | grep -q "Rows affected: 1"
    hyperve_remote project set l2:p1 images.remote_cache_expiry=1

    # Trigger the expiry in p1 project by changing global images.remote_cache_expiry.
    hyperve_remote config unset l2: images.remote_cache_expiry

    for _ in $(seq 20); do
        sleep 1
        ! hyperve_remote image list l2: --project p1 | grep -q "${fpbrief}" && break
    done

    ! hyperve_remote image list l2: --project p1 | grep -q "${fpbrief}" || false

    # Cleanup and reset
    hyperve_remote delete -f l2:c1
    hyperve_remote delete -f l2:c2 --project p1
    hyperve_remote delete -f l2:c3 --project p1
    hyperve_remote project delete l2:p1
    hyperve_remote remote remove l1
    hyperve_remote remote remove l2
    kill_hyperve "$HYPERVE2_DIR"
}

test_image_list_all_aliases() {
    ensure_import_testimage
    # shellcheck disable=2039,2034,2155,3043
    local sum="$(hyperve image info testimage | awk '/^Fingerprint/ {print $2}')"
    hyperve image alias create zzz "$sum"
    hyperve image list | grep -vq zzz
    # both aliases are listed if the "aliases" column is included in output
    hyperve image list -c L | grep -q testimage
    hyperve image list -c L | grep -q zzz

}

test_image_import_dir() {
    ensure_import_testimage
    hyperve image export testimage
    # shellcheck disable=2039,2034,2155,3043
    local image="$(ls -1 -- *.tar.xz)"
    mkdir -p unpacked
    tar -C unpacked -xf "$image"
    # shellcheck disable=2039,2034,2155,3043
    local fingerprint="$(hyperve image import unpacked | awk '{print $NF;}')"
    rm -rf "$image" unpacked

    hyperve image export "$fingerprint"
    # shellcheck disable=2039,2034,2155,3043
    local exported="${fingerprint}.tar.xz"

    tar tvf "$exported" | grep -Fq metadata.yaml
    rm "$exported"
}

test_image_import_existing_alias() {
    ensure_import_testimage
    hyperve init testimage c
    hyperve publish c --alias newimage --alias image2
    hyperve delete c
    hyperve image export testimage testimage.file
    hyperve image delete testimage
    # the image can be imported with an existing alias
    hyperve image import testimage.file --alias newimage
    hyperve image delete newimage image2
}

test_image_import_with_reuse() {
    ensure_import_testimage
    hyperve init testimage c
    testimage_fingerprint="$(hyperve image ls -c F -f csv testimage)"
    image1_fingerprint="$(hyperve publish c --alias image1 | awk '{print $NF;}')"
    hyperve delete c
    hyperve image export image1 image1.file
    hyperve image delete image1

    hyperve image import image1.file.tar.gz --alias testimage --reuse

    [ "$(hyperve image ls -c F -f csv testimage)" = "${image1_fingerprint}" ]
    [ "$(hyperve image ls -c F -f csv "${testimage_fingerprint}" | wc -l)" = "0" ]

    hyperve image delete testimage
}

test_image_refresh() {
    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR
    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    ensure_import_testimage

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve_remote remote add l2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"

    poolDriver="$(hyperve storage show "$(hyperve profile device get default root pool)" | awk '/^driver:/ {print $2}')"

    # Publish image
    hyperve image copy testimage l2: --alias testimage --public
    fp="$(hyperve image info l2:testimage | awk '/Fingerprint: / {print $2}')"
    hyperve image rm testimage

    # Create container from published image
    hyperve init l2:testimage c1

    # Create an alias for the received image
    hyperve image alias create testimage "${fp}"

    # Change image and publish it
    hyperve init l2:testimage l2:c1
    echo test | hyperve file push - l2:c1/tmp/testfile
    hyperve publish l2:c1 l2: --alias testimage --reuse --public
    new_fp="$(hyperve image info l2:testimage | awk '/Fingerprint: / {print $2}')"

    # Ensure the images differ
    [ "${fp}" != "${new_fp}" ]

    # Check original image exists before refresh.
    hyperve image info "${fp}"

    if [ "${poolDriver}" != "dir" ]; then
        # Check old storage volume record exists and new one doesn't.
        hyperve admin sql global 'select name from storage_volumes' | grep "${fp}"
        ! hyperve admin sql global 'select name from storage_volumes' | grep "${new_fp}" || false
    fi

    # Refresh image
    hyperve image refresh testimage

    # Ensure the old image is gone.
    ! hyperve image info "${fp}" || false

    if [ "${poolDriver}" != "dir" ]; then
        # Check old storage volume record has been replaced with new one.
        ! hyperve admin sql global 'select name from storage_volumes' | grep "${fp}" || false
        hyperve admin sql global 'select name from storage_volumes' | grep "${new_fp}"
    fi

    # Cleanup
    hyperve rm l2:c1
    hyperve rm c1
    hyperve remote rm l2
    kill_hyperve "${HYPERVE2_DIR}"
}

test_image_split() {
    ensure_import_testimage
    hyperve init testimage c
    hyperve publish c --alias splitimage --format=split
    hyperve delete c
    hyperve image export splitimage splitimage.file
    hyperve image delete splitimage
    hyperve image import splitimage.file splitimage.file.root --alias splitimage
    hyperve init splitimage c
    hyperve delete c
    hyperve image delete splitimage
}

test_image_import_alias_description() {
    # shellcheck disable=2039,3043,SC2153
    local sock="${HYPERVE_DIR}/unix.socket"

    ensure_import_testimage
    mkdir desc
    hyperve image export testimage desc/
    hyperve image delete testimage
    op="$(curl -s --unix-socket "${sock}" -X POST \
        -H "X-HyperVE-aliases: alias=testimage&description=Test+%26+image&alias=desc-b" \
        --data-binary "@$(ls desc/*)" "hyperve/1.0/images" | jq -r .operation)"
    [ "$(curl -s --unix-socket "${sock}" "hyperve${op}/wait" | jq -r .metadata.status)" = "Success" ]
    [ "$(hyperve query /1.0/images/aliases/testimage | jq -r .description)" = "Test & image" ]
    [ "$(hyperve query /1.0/images/aliases/desc-b | jq -r .description)" = "" ]
    hyperve image alias delete desc-b
    rm -rf desc
}
