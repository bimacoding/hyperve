s3cmdrun() {
    # shellcheck disable=2039,3043
    local backend accessKey secreyKey
    backend="${1}"
    accessKey="${2}"
    secreyKey="${3}"
    shift 3

    if [ "$backend" = "ceph" ]; then
        timeout -k 5 5 s3cmd \
            --access_key="${accessKey}" \
            --secret_key="${secreyKey}" \
            --host="${s3Endpoint}" \
            --host-bucket="${s3Endpoint}" \
            --no-ssl \
            "$@"
    else
        timeout -k 5 5 s3cmd \
            --access_key="${accessKey}" \
            --secret_key="${secreyKey}" \
            --host="${s3Endpoint}" \
            --host-bucket="${s3Endpoint}" \
            --ssl \
            --no-check-certificate \
            "$@"
    fi
}

s3listkeys() {
    # shellcheck disable=2039,3043
    local accessKey secretKey bucket listType nextTag next out
    accessKey="${1}"
    secretKey="${2}"
    bucket="${3}"
    listType="${4}"
    nextTag="NextMarker"
    next=""

    if [ "${listType}" = "2" ]; then
        nextTag="NextContinuationToken"
    fi

    # List one key per page, following NextMarker (v1) or NextContinuationToken (v2).
    for _ in 1 2 3 4 5; do
        set -- -sS -k -f -G --aws-sigv4 "aws:amz:us-east-1:s3" --user "${accessKey}:${secretKey}" --data-urlencode "prefix=page/" --data-urlencode "max-keys=1"
        if [ "${listType}" = "2" ]; then
            set -- "$@" --data-urlencode "list-type=2"
            [ -z "${next}" ] || set -- "$@" --data-urlencode "continuation-token=${next}"
        else
            [ -z "${next}" ] || set -- "$@" --data-urlencode "marker=${next}"
        fi

        out=$(curl "$@" "${s3Endpoint}/${bucket}")
        echo "${out}" | sed -n "s:.*<Key>\([^<]*\)</Key>.*:\1:p"
        next=$(echo "${out}" | sed -n "s:.*<${nextTag}>\([^<]*\)</${nextTag}>.*:\1:p")
        [ -n "${next}" ] || break
    done
}

test_storage_buckets() {
    # shellcheck disable=2039,3043
    local hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    if [ "$hyperve_backend" = "ceph" ]; then
        if [ -z "${HYPERVE_CEPH_CEPHOBJECT_RADOSGW:-}" ]; then
            # Check HYPERVE_CEPH_CEPHOBJECT_RADOSGW specified for ceph bucket tests.
            export TEST_UNMET_REQUIREMENT="HYPERVE_CEPH_CEPHOBJECT_RADOSGW not specified"
            return
        fi
    elif [ "${hyperve_backend}" = "linstor" ]; then
        # Skip linstor driver, as it does not support storage buckets
        export TEST_UNMET_REQUIREMENT="linstor driver does not support storage buckets"
        return 0
    fi

    poolName=$(hyperve profile device get default root pool)
    bucketPrefix="inc$$"

    # Check cephobject.radosgw.endpoint is required for cephobject pools.
    if [ "$hyperve_backend" = "ceph" ]; then
        ! hyperve storage create s3 cephobject || false
        hyperve storage create s3 cephobject cephobject.radosgw.endpoint="${HYPERVE_CEPH_CEPHOBJECT_RADOSGW}"
        hyperve storage show s3
        poolName="s3"
        s3Endpoint="${HYPERVE_CEPH_CEPHOBJECT_RADOSGW}"
    else
        # Create a loop device for dir pools (the test suite may otherwise run on tmpfs).
        if [ "$hyperve_backend" = "dir" ]; then
            configure_loop_device loop_file_1 loop_device_1
            # shellcheck disable=SC2154
            mkfs.ext4 "${loop_device_1}"
            mkdir "${TEST_DIR}/${bucketPrefix}"
            mount "${loop_device_1}" "${TEST_DIR}/${bucketPrefix}"
            losetup -d "${loop_device_1}"
            mkdir "${TEST_DIR}/${bucketPrefix}/s3"
            hyperve storage create s3 dir source="${TEST_DIR}/${bucketPrefix}/s3"
            poolName="s3"
        fi

        buckets_addr="127.0.0.1:$(local_tcp_port)"
        hyperve config set core.storage_buckets_address "${buckets_addr}"
        s3Endpoint="https://${buckets_addr}"
    fi

    # Check bucket name validation.
    ! hyperve storage bucket create "${poolName}" .foo || false
    ! hyperve storage bucket create "${poolName}" fo || false # codespell:ignore fo
    ! hyperve storage bucket create "${poolName}" fooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooooo || false
    ! hyperve storage bucket create "${poolName}" "foo bar" || false

    # Create bucket.
    initCreds=$(hyperve storage bucket create "${poolName}" "${bucketPrefix}.foo" user.foo=comment --description "Test description")
    initAccessKey=$(echo "${initCreds}" | awk '{ if ($2 == "access" && $3 == "key:") {print $4}}')
    initSecretKey=$(echo "${initCreds}" | awk '{ if ($2 == "secret" && $3 == "key:") {print $4}}')
    s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" ls "s3://${bucketPrefix}.foo"

    hyperve storage bucket list "${poolName}" | grep -F "${bucketPrefix}.foo"
    hyperve storage bucket list "${poolName}" | grep -F "Test description"
    hyperve storage bucket show "${poolName}" "${bucketPrefix}.foo"

    # Create bucket keys.

    # Create admin key with randomly generated credentials.
    creds=$(hyperve storage bucket key create "${poolName}" "${bucketPrefix}.foo" admin-key --role=admin --description "Test description")
    adAccessKey=$(echo "${creds}" | awk '{ if ($1 == "Access" && $2 == "key:") {print $3}}')
    adSecretKey=$(echo "${creds}" | awk '{ if ($1 == "Secret" && $2 == "key:") {print $3}}')

    # Create read-only key with manually specified credentials.
    creds=$(hyperve storage bucket key create "${poolName}" "${bucketPrefix}.foo" ro-key --role=read-only --access-key="${bucketPrefix}.foo.ro" --secret-key="password")
    roAccessKey=$(echo "${creds}" | awk '{ if ($1 == "Access" && $2 == "key:") {print $3}}')
    roSecretKey=$(echo "${creds}" | awk '{ if ($1 == "Secret" && $2 == "key:") {print $3}}')

    hyperve storage bucket key list "${poolName}" "${bucketPrefix}.foo" | grep -F "admin-key"
    hyperve storage bucket key list "${poolName}" "${bucketPrefix}.foo" | grep -F "ro-key"
    hyperve storage bucket key list "${poolName}" "${bucketPrefix}.foo" | grep -F "Test description"
    hyperve storage bucket key show "${poolName}" "${bucketPrefix}.foo" admin-key
    hyperve storage bucket key show "${poolName}" "${bucketPrefix}.foo" ro-key

    # Test making buckets via S3 is blocked.
    ! s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" mb "s3://${bucketPrefix}.foo2" || false
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" mb "s3://${bucketPrefix}.foo2" || false

    # Test putting a file into a bucket.
    hyperveTestFile="bucketfile_${bucketPrefix}.txt"
    head -c 5M /dev/urandom > "${hyperveTestFile}"
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" put "${hyperveTestFile}" "s3://${bucketPrefix}.foo"
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" put "${hyperveTestFile}" "s3://${bucketPrefix}.foo" || false

    # Test listing bucket files via S3.
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" ls "s3://${bucketPrefix}.foo"
    s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" ls "s3://${bucketPrefix}.foo"

    # Test getting a file from a bucket.
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" get "s3://${bucketPrefix}.foo/${hyperveTestFile}" "${hyperveTestFile}.get"
    rm "${hyperveTestFile}.get"
    s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" get "s3://${bucketPrefix}.foo/${hyperveTestFile}" "${hyperveTestFile}.get"
    rm "${hyperveTestFile}.get"

    if [ "$hyperve_backend" != "ceph" ]; then
        # Test using a presigned URL.
        signedURL=$(s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" signurl "s3://${bucketPrefix}.foo/${hyperveTestFile}" "+60" | tr -d '[:space:]')
        signedURL="https://${signedURL#http://}"
        curl -sS -k -f "${signedURL}" -o "${hyperveTestFile}.signed"
        cmp "${hyperveTestFile}" "${hyperveTestFile}.signed"
        rm "${hyperveTestFile}.signed"

        # A missing object must report NoSuchKey rather than NoSuchBucket.
        missingURL=$(s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" signurl "s3://${bucketPrefix}.foo/missing" "+60" | tr -d '[:space:]')
        missingURL="https://${missingURL#http://}"
        curl -sS -k "${missingURL}" | grep -q "<Code>NoSuchKey</Code>"

        # An expired presigned URL must be rejected.
        expiredEpoch=$(($(date +%s) - 60))
        expiredURL=$(s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" signurl "s3://${bucketPrefix}.foo/${hyperveTestFile}" "${expiredEpoch}" | tr -d '[:space:]')
        expiredURL="https://${expiredURL#http://}"
        ! curl -sS -k -f "${expiredURL}" -o /dev/null || false

        # Unsupported sub-resources must be refused and leave the object alone.
        objectURL="${s3Endpoint}/${bucketPrefix}.foo/${hyperveTestFile}"
        curl -sS -k --aws-sigv4 "aws:amz:us-east-1:s3" --user "${adAccessKey}:${adSecretKey}" -X PUT -d "<Tagging/>" "${objectURL}?tagging" | grep -q "<Code>NotImplemented</Code>"
        curl -sS -k --aws-sigv4 "aws:amz:us-east-1:s3" --user "${adAccessKey}:${adSecretKey}" -X DELETE "${objectURL}?tagging" | grep -q "<Code>NotImplemented</Code>"
        curl -sS -k --aws-sigv4 "aws:amz:us-east-1:s3" --user "${adAccessKey}:${adSecretKey}" -X DELETE "${objectURL}?versionId=abc" | grep -q "<Code>NotImplemented</Code>"
        s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" get "s3://${bucketPrefix}.foo/${hyperveTestFile}" "${hyperveTestFile}.get"
        cmp "${hyperveTestFile}" "${hyperveTestFile}.get"
        rm "${hyperveTestFile}.get"

        # Test paginated listing (ListObjects and ListObjectsV2).
        echo "page" > "${hyperveTestFile}.page"
        for i in 1 2 3; do
            s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" put "${hyperveTestFile}.page" "s3://${bucketPrefix}.foo/page/${i}"
        done

        curl -sS -k -f --aws-sigv4 "aws:amz:us-east-1:s3" --user "${adAccessKey}:${adSecretKey}" "${s3Endpoint}/${bucketPrefix}.foo?list-type=2" | grep -F "<Name>${bucketPrefix}.foo</Name>"
        [ "$(s3listkeys "${adAccessKey}" "${adSecretKey}" "${bucketPrefix}.foo" 1)" = "$(printf "page/1\npage/2\npage/3")" ]
        [ "$(s3listkeys "${roAccessKey}" "${roSecretKey}" "${bucketPrefix}.foo" 2)" = "$(printf "page/1\npage/2\npage/3")" ]

        for i in 1 2 3; do
            s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" del "s3://${bucketPrefix}.foo/page/${i}"
        done

        rm "${hyperveTestFile}.page"
    fi

    # Test copying a file within a bucket (S3 CopyObject).
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" cp "s3://${bucketPrefix}.foo/${hyperveTestFile}" "s3://${bucketPrefix}.foo/${hyperveTestFile}.copy"
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" ls "s3://${bucketPrefix}.foo" | grep -F "${hyperveTestFile}.copy"
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" get "s3://${bucketPrefix}.foo/${hyperveTestFile}.copy" "${hyperveTestFile}.copy.get"
    cmp "${hyperveTestFile}" "${hyperveTestFile}.copy.get"
    rm "${hyperveTestFile}.copy.get"
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" cp "s3://${bucketPrefix}.foo/${hyperveTestFile}" "s3://${bucketPrefix}.foo/${hyperveTestFile}.rocopy" || false
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" del "s3://${bucketPrefix}.foo/${hyperveTestFile}.copy"

    # Test deleting a file from a bucket.
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" del "s3://${bucketPrefix}.foo/${hyperveTestFile}" || false
    s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" del "s3://${bucketPrefix}.foo/${hyperveTestFile}"

    # Test bucket quota (except dir driver which doesn't support quotas so check that its prevented).
    if [ "$hyperve_backend" = "dir" ]; then
        ! hyperve storage bucket create "${poolName}" "${bucketPrefix}.foo2" size=1MiB || false
    else
        initCreds=$(hyperve storage bucket create "${poolName}" "${bucketPrefix}.foo2" size=1MiB)
        initAccessKey=$(echo "${initCreds}" | awk '{ if ($2 == "access" && $3 == "key:") {print $4}}')
        initSecretKey=$(echo "${initCreds}" | awk '{ if ($2 == "secret" && $3 == "key:") {print $4}}')
        ! s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" put "${hyperveTestFile}" "s3://${bucketPrefix}.foo2" || false

        # Grow bucket quota.
        hyperve storage bucket set "${poolName}" "${bucketPrefix}.foo2" size=150MiB
        s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" put "${hyperveTestFile}" "s3://${bucketPrefix}.foo2"
        s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" del "s3://${bucketPrefix}.foo2/${hyperveTestFile}"
        hyperve storage bucket delete "${poolName}" "${bucketPrefix}.foo2"
    fi

    # Cleanup test file used earlier.
    rm "${hyperveTestFile}"

    # Test deleting bucket via s3.
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" rb "s3://${bucketPrefix}.foo" || false
    ! s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" rb "s3://${bucketPrefix}.foo"

    # Delete bucket keys.
    hyperve storage bucket key delete "${poolName}" "${bucketPrefix}.foo" admin-key
    hyperve storage bucket key delete "${poolName}" "${bucketPrefix}.foo" ro-key
    ! hyperve storage bucket key list "${poolName}" "${bucketPrefix}.foo" | grep -F "admin-key" || false
    ! hyperve storage bucket key list "${poolName}" "${bucketPrefix}.foo" | grep -F "ro-key" || false
    ! hyperve storage bucket key show "${poolName}" "${bucketPrefix}.foo" admin-key || false
    ! hyperve storage bucket key show "${poolName}" "${bucketPrefix}.foo" ro-key || false
    ! s3cmdrun "${hyperve_backend}" "${adAccessKey}" "${adSecretKey}" ls "s3://${bucketPrefix}.foo" || false
    ! s3cmdrun "${hyperve_backend}" "${roAccessKey}" "${roSecretKey}" ls "s3://${bucketPrefix}.foo" || false

    # Delete bucket.
    hyperve storage bucket delete "${poolName}" "${bucketPrefix}.foo"
    ! hyperve storage bucket list "${poolName}" | grep -F "${bucketPrefix}.foo" || false
    ! hyperve storage bucket show "${poolName}" "${bucketPrefix}.foo" || false

    if [ "$hyperve_backend" = "ceph" ] || [ "$hyperve_backend" = "dir" ]; then
        hyperve storage delete "${poolName}"
    fi

    if [ "$hyperve_backend" = "dir" ]; then
        umount "${TEST_DIR}/${bucketPrefix}"
        rmdir "${TEST_DIR}/${bucketPrefix}"

        # shellcheck disable=SC2154
        deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    fi
}

test_storage_bucket_export() {
    # shellcheck disable=2039,3043
    local hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    # Skip the test if we are not using a Ceph or Dir backend.
    if [ ! "$hyperve_backend" = "ceph" ] && [ ! "$hyperve_backend" = "dir" ]; then
        return
    fi

    if [ "$hyperve_backend" = "ceph" ]; then
        if [ -z "${HYPERVE_CEPH_CEPHOBJECT_RADOSGW:-}" ]; then
            # Check HYPERVE_CEPH_CEPHOBJECT_RADOSGW specified for ceph bucket tests.
            export TEST_UNMET_REQUIREMENT="HYPERVE_CEPH_CEPHOBJECT_RADOSGW not specified"
            return
        fi
    fi

    poolName=$(hyperve profile device get default root pool)
    bucketPrefix="inc$$"

    # Check cephobject.radosgw.endpoint is required for cephobject pools.
    if [ "$hyperve_backend" = "ceph" ]; then
        ! hyperve storage create s3 cephobject || false
        hyperve storage create s3 cephobject cephobject.radosgw.endpoint="${HYPERVE_CEPH_CEPHOBJECT_RADOSGW}"
        hyperve storage show s3
        poolName="s3"
        s3Endpoint="${HYPERVE_CEPH_CEPHOBJECT_RADOSGW}"
    else
        # Create a loop device for dir pools (the test suite may otherwise run on tmpfs).
        if [ "$hyperve_backend" = "dir" ]; then
            configure_loop_device loop_file_1 loop_device_1
            # shellcheck disable=SC2154
            mkfs.ext4 "${loop_device_1}"
            mkdir "${TEST_DIR}/${bucketPrefix}"
            mount "${loop_device_1}" "${TEST_DIR}/${bucketPrefix}"
            losetup -d "${loop_device_1}"
            mkdir "${TEST_DIR}/${bucketPrefix}/s3"
            # shellcheck disable=SC2034
            hyperve storage create s3 dir source="${TEST_DIR}/${bucketPrefix}/s3"
            poolName="s3"
        fi

        buckets_addr="127.0.0.1:$(local_tcp_port)"
        hyperve config set core.storage_buckets_address "${buckets_addr}"
        s3Endpoint="https://${buckets_addr}"
    fi

    # Create test bucket
    initCreds=$(hyperve storage bucket create "${poolName}" "${bucketPrefix}.foo" user.foo=comment)
    initAccessKey=$(echo "${initCreds}" | awk '{ if ($2 == "access" && $3 == "key:") {print $4}}')
    initSecretKey=$(echo "${initCreds}" | awk '{ if ($2 == "secret" && $3 == "key:") {print $4}}')
    s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" ls "s3://${bucketPrefix}.foo"

    # Test putting a file into a bucket.
    hyperveTestFile="bucketfile_${bucketPrefix}.txt"
    echo "hello world" > "${hyperveTestFile}"
    s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" put "${hyperveTestFile}" "s3://${bucketPrefix}.foo"

    # Export test bucket
    hyperve storage bucket export "${poolName}" "${bucketPrefix}.foo" "${HYPERVE_DIR}/testbucket.tar.gz"
    [ -f "${HYPERVE_DIR}/testbucket.tar.gz" ]

    # Extract storage backup tarball.
    mkdir "${HYPERVE_DIR}/storage-bucket-export"
    tar -xzf "${HYPERVE_DIR}/testbucket.tar.gz" -C "${HYPERVE_DIR}/storage-bucket-export"

    # Check tarball content.
    [ -f "${HYPERVE_DIR}/storage-bucket-export/backup/index.yaml" ]
    [ -f "${HYPERVE_DIR}/storage-bucket-export/backup/bucket/${hyperveTestFile}" ]
    [ "$(cat "${HYPERVE_DIR}/storage-bucket-export/backup/bucket/${hyperveTestFile}")" = "hello world" ]

    # Delete bucket and import exported bucket
    hyperve storage bucket delete "${poolName}" "${bucketPrefix}.foo"
    hyperve storage bucket import "${poolName}" "${HYPERVE_DIR}/testbucket.tar.gz" "${bucketPrefix}.bar"
    rm "${HYPERVE_DIR}/testbucket.tar.gz"

    # Test listing bucket files via S3.
    s3cmdrun "${hyperve_backend}" "${initAccessKey}" "${initSecretKey}" ls "s3://${bucketPrefix}.bar" | grep -F "${hyperveTestFile}"

    # Test getting admin key from bucket.
    hyperve storage bucket key list "${poolName}" "${bucketPrefix}.bar" | grep -F "admin"

    # Export to stdout / import from stdin
    hyperve storage bucket export "${poolName}" "${bucketPrefix}.bar" - > "${HYPERVE_DIR}/testbucket.tar.gz"
    hyperve storage bucket delete "${poolName}" "${bucketPrefix}.bar"
    hyperve storage bucket import "${poolName}" - "${bucketPrefix}.bar" < "${HYPERVE_DIR}/testbucket.tar.gz"

    # Clean up.
    hyperve storage bucket delete "${poolName}" "${bucketPrefix}.bar"
    ! hyperve storage bucket list "${poolName}" | grep -F "${bucketPrefix}.bar" || false
    ! hyperve storage bucket show "${poolName}" "${bucketPrefix}.bar" || false

    if [ "$hyperve_backend" = "ceph" ] || [ "$hyperve_backend" = "dir" ]; then
        hyperve storage delete "${poolName}"
    fi

    if [ "$hyperve_backend" = "dir" ]; then
        umount "${TEST_DIR}/${bucketPrefix}"
        rmdir "${TEST_DIR}/${bucketPrefix}"

        # shellcheck disable=SC2154
        deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    fi

    rm -rf "${HYPERVE_DIR}/storage-bucket-export/"*
    rmdir "${HYPERVE_DIR}/storage-bucket-export"
}
