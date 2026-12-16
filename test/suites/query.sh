test_query() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve init testimage querytest
    hyperve query --wait -X POST -d "{\\\"name\\\": \\\"snap-test\\\"}" /1.0/instances/querytest/snapshots
    hyperve info querytest | grep snap-test

    # Bad --header values are rejected.
    ! hyperve query -H "bogus" /1.0 || false
    ! hyperve query -H ": value" /1.0 || false

    # --header allows uploading a file through the raw API.
    hyperve start querytest

    echo "hello" > "${TEST_DIR}/query-upload.txt"
    hyperve query -X POST --data-file "${TEST_DIR}/query-upload.txt" \
        -H "X-HyperVE-type: file" -H "X-HyperVE-mode: 0600" -H "X-HyperVE-uid: 0" -H "X-HyperVE-gid: 0" \
        "/1.0/instances/querytest/files?path=/root/query-upload.txt"
    [ "$(hyperve exec querytest -- stat -c "%a %u %g" /root/query-upload.txt)" = "600 0 0" ]
    [ "$(hyperve file pull querytest/root/query-upload.txt -)" = "hello" ]
    rm "${TEST_DIR}/query-upload.txt"

    hyperve delete -f querytest
}
