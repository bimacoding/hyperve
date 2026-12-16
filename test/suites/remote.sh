test_remote_url() {
    # shellcheck disable=2153
    for url in "${HYPERVE_ADDR}" "https://${HYPERVE_ADDR}"; do
        token="$(hyperve config trust add foo -q)"
        hyperve_remote remote add test "${url}" --accept-certificate --token "${token}"
        hyperve_remote info test:
        hyperve_remote config trust list -cf -fcsv | while read -r line; do
            hyperve_remote config trust remove "\"${line}\""
        done
        hyperve_remote remote remove test
    done

    # shellcheck disable=2153
    urls="${HYPERVE_DIR}/unix.socket unix:${HYPERVE_DIR}/unix.socket unix://${HYPERVE_DIR}/unix.socket"
    if [ -z "${HYPERVE_OFFLINE:-}" ]; then
        urls="https://images.linuxcontainers.org ${urls}"
    fi

    for url in ${urls}; do
        # an invalid protocol returns an error
        ! hyperve_remote remote add test "${url}" --accept-certificate --token foo --protocol foo || false

        if echo "${url}" | grep -q linuxcontainers.org; then
            hyperve_remote remote add test "${url}" --protocol=simplestreams
        else
            hyperve_remote remote add test "${url}"
        fi

        hyperve_remote remote remove test
    done
}

test_remote_generate_certificate() {
    # shellcheck disable=SC2039,3043
    local HYPERVE_CONF token cert_path key_path

    # Use separate configurations to preserve the suite's client credentials.
    HYPERVE_CONF=$(mktemp -d -p "${TEST_DIR}" XXX)
    export HYPERVE_CONF

    # Generate and use an unencrypted shared key.
    hyperve_remote remote generate-certificate

    [ -f "${HYPERVE_CONF}/client.crt" ]
    [ "$(stat -c '%a' "${HYPERVE_CONF}/client.key")" = 600 ]

    token="$(hyperve config trust add foo -q)"
    hyperve_remote remote add test "https://${HYPERVE_ADDR}" \
        --accept-certificate --token "${token}"

    hyperve_remote list test:

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/client.crt")"
    hyperve_remote remote remove test
    rm -rf "${HYPERVE_CONF}"

    # Generate and import an unencrypted key from an arbitrary path.
    HYPERVE_CONF=$(mktemp -d -p "${TEST_DIR}" XXX)
    cert_path="${HYPERVE_CONF}/certificates/client.pem"
    key_path="${HYPERVE_CONF}/keys/private.pem"

    ! hyperve_remote remote generate-certificate --tls-cert "${cert_path}" || false
    ! hyperve_remote remote generate-certificate --tls-key "${key_path}" || false

    (
        cd "${HYPERVE_CONF}" || exit 1
        hyperve_remote remote generate-certificate \
            --tls-cert certificates/client.pem --tls-key keys/private.pem
    )

    [ ! -e "${HYPERVE_CONF}/client.key" ]
    [ "$(stat -c '%a' "${key_path}")" = 600 ]

    ! hyperve_remote remote generate-certificate --tls-cert "${cert_path}" --tls-key "${key_path}" || false

    token="$(hyperve config trust add foo -q)"
    hyperve_remote remote add test "https://${HYPERVE_ADDR}" \
        --accept-certificate --token "${token}" \
        --tls-cert "${cert_path}" --tls-key "${key_path}"

    hyperve_remote list test:

    hyperve config trust remove "$(cert_fingerprint "${cert_path}")"
    hyperve_remote remote remove test
    rm -rf "${HYPERVE_CONF}"

    # Generate and use an encrypted shared key.
    HYPERVE_CONF=$(mktemp -d -p "${TEST_DIR}" XXX)
    printf '%s\n' test-password test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve remote generate-certificate --encrypt" /dev/null

    grep -Fx -- "-----BEGIN OPENSSH PRIVATE KEY-----" "${HYPERVE_CONF}/client.key"
    [ "$(stat -c '%a' "${HYPERVE_CONF}/client.key")" = 600 ]

    token="$(hyperve config trust add foo -q)"
    printf '%s\n' test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve remote add test 'https://${HYPERVE_ADDR}' --accept-certificate --token '${token}'" \
            /dev/null

    printf '%s\n' test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve list test:" /dev/null

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/client.crt")"
    hyperve_remote remote remove test
    rm -rf "${HYPERVE_CONF}"

    # Generate and import an encrypted key from an arbitrary path.
    HYPERVE_CONF=$(mktemp -d -p "${TEST_DIR}" XXX)
    cert_path="${HYPERVE_CONF}/certificates/client.pem"
    key_path="${HYPERVE_CONF}/keys/private.pem"
    printf '%s\n' test-password test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve remote generate-certificate --tls-cert '${cert_path}' --tls-key '${key_path}' --encrypt" /dev/null

    [ ! -e "${HYPERVE_CONF}/client.key" ]
    grep -Fx -- "-----BEGIN OPENSSH PRIVATE KEY-----" "${key_path}"
    [ "$(stat -c '%a' "${key_path}")" = 600 ]

    ! printf '%s\n' wrong-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve remote add test 'https://${HYPERVE_ADDR}' --accept-certificate --tls-cert '${cert_path}' --tls-key '${key_path}'" \
            /dev/null || false
    [ ! -e "${HYPERVE_CONF}/clientcerts/test.key" ]

    token="$(hyperve config trust add foo -q)"
    printf '%s\n' test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve remote add test '${token}' --tls-cert '${cert_path}' --tls-key '${key_path}'" \
            /dev/null

    printf '%s\n' test-password |
        timeout --preserve-status "${HYPERVE_CLI_TIMEOUT:-120}" script -qefc \
            "hyperve list test:" /dev/null

    [ "$(stat -c '%a' "${HYPERVE_CONF}/clientcerts/test.key")" = 600 ]

    hyperve config trust remove "$(cert_fingerprint "${cert_path}")"
    hyperve_remote remote remove test
    rm -rf "${HYPERVE_CONF}"
}

test_remote_url_with_token() {
    # Try adding remote using a correctly constructed but invalid token
    invalid_token="eyJjbGllbnRfbmFtZSI6IiIsImZpbmdlcnByaW50IjoiMWM0MmMzOTgxOWIyNGJiYjQxNGFhYTY2NDUwNzlmZGY2NDQ4MTUzMDcxNjA0YTFjODJjMjVhN2JhNjBkZmViMCIsImFkZHJlc3NlcyI6WyIxOTIuMTY4LjE3OC4yNDo4NDQzIiwiWzIwMDM6Zjc6MzcxMToyMzAwOmQ5ZmY6NWRiMDo3ZTA2OmQ1ODldOjg0NDMiLCIxMC41OC4yLjE6ODQ0MyIsIjEwLjAuMy4xOjg0NDMiLCIxOTIuMTY4LjE3OC43MDo4NDQzIiwiWzIwMDM6Zjc6MzcxMToyMzAwOjQwMTY6ODVkNDo2M2FlOjNhYWVdOjg0NDMiLCIxMC4xMjQuODYuMTo4NDQzIiwiW2ZkNDI6ZTY5Zjo3OTczOjIyMjU6OjFdOjg0NDMiXSwic2VjcmV0IjoiODVlMGU5YmViODk0ZTFhMTU3YmYxODI4YTk0Y2IwYTdjY2YxMzQ4NzMyN2ZjMTY3MDcyY2JlNjQ3NmVmOGJkMiJ9"
    ! hyperve_remote remote add test "${invalid_token}" || false

    # Revoke the pending tokens left behind by other tests
    hyperve config trust list-tokens -f json | jq -r '.[].client_name' | while read -r name; do
        hyperve config trust revoke-token "${name}"
    done

    # Generate token for client foo
    hyperve config trust add foo -q

    # Listing all tokens should show only a single one
    [ "$(hyperve config trust list-tokens -f json | jq '[.[] | select(.client_name == "foo")] |  length')" -eq 1 ]

    # Extract token
    token="$(hyperve config trust list-tokens -f csv -c t)"

    # Invalidate token so that it cannot be used again
    hyperve config trust revoke-token foo

    # Ensure the token is invalidated
    [ "$(hyperve config trust list-tokens -f json | jq 'length')" -eq 0 ]

    # Try adding the remote using the invalidated token
    ! hyperve_remote remote add test "${token}" || false

    # Generate token for client foo
    hyperve project create foo
    hyperve config trust add -q --projects foo --restricted foo

    # Extract the token
    token="$(hyperve config trust list-tokens -f csv -c t)"

    # Add the valid token
    hyperve_remote remote add test "${token}"

    # Ensure the token is invalidated
    [ "$(hyperve config trust list-tokens -f json | jq 'length')" -eq 0 ]

    # List instances as the remote has been added
    hyperve_remote ls test:

    # Clean up
    hyperve_remote remote remove test
    hyperve config trust list -cf -fcsv | while read -r line; do
        hyperve config trust remove "${line}"
    done

    # Generate new token
    hyperve config trust add -q foo

    # Extract token
    token="$(hyperve config trust list-tokens -f csv -c t)"

    # create new certificate
    gen_cert_and_key "${TEST_DIR}/token-client.key" "${TEST_DIR}/token-client.crt" "hyperve.local"

    # Try accessing instances (this should fail)
    [ "$(curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" "https://${HYPERVE_ADDR}/1.0/instances" | jq '.error_code')" -eq 403 ]

    # Add valid token
    curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" -X POST -d "{\"trust_token\": \"${token}\"}" "https://${HYPERVE_ADDR}/1.0/certificates"

    # Check if we can see instances
    [ "$(curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" "https://${HYPERVE_ADDR}/1.0/instances" | jq '.status_code')" -eq 200 ]

    hyperve config trust list -cf -fcsv | while read -r line; do
        hyperve config trust remove "${line}"
    done

    # Generate new token
    hyperve config trust add -q --projects foo --restricted foo

    # Extract token
    token="$(hyperve config trust list-tokens -f csv -c t)"

    # Add valid token but override projects
    curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" -X POST -d "{\"trust_token\":\"${token}\",\"projects\":[\"default\",\"foo\"],\"restricted\":false}" "https://${HYPERVE_ADDR}/1.0/certificates"

    # Check if we can see instances in the foo project
    [ "$(curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" "https://${HYPERVE_ADDR}/1.0/instances?project=foo" | jq '.status_code')" -eq 200 ]

    # The restrictions come from the token, not from the request
    hyperve config trust show "$(cert_fingerprint "${TEST_DIR}/token-client.crt")" | grep -xF "restricted: true"
    [ "$(curl -k -s --key "${TEST_DIR}/token-client.key" --cert "${TEST_DIR}/token-client.crt" "https://${HYPERVE_ADDR}/1.0/projects/default" | jq '.error_code')" -eq 403 ]

    hyperve config trust list -cf -fcsv | while read -r line; do
        hyperve config trust remove "${line}"
    done

    # Generate new token
    hyperve config trust add -q foo

    # Extract token
    token="$(hyperve config trust list-tokens -f csv -c t)"

    # Enroll a certificate sent in the request body over a connection without a client certificate
    gen_cert_and_key "${TEST_DIR}/token-client2.key" "${TEST_DIR}/token-client2.crt" "hyperve.local"
    cert="$(sed ':a;N;$!ba;s/\n/\\n/g' "${TEST_DIR}/token-client2.crt")"
    [ "$(curl -k -s -X POST -d "{\"trust_token\":\"${token}\",\"certificate\":\"${cert}\"}" "https://${HYPERVE_ADDR}/1.0/certificates" | jq '.status_code')" -eq 200 ]
    hyperve config trust show "$(cert_fingerprint "${TEST_DIR}/token-client2.crt")" | grep -xF "name: foo"

    # The enrolled certificate can authenticate and the token is gone
    [ "$(curl -k -s --key "${TEST_DIR}/token-client2.key" --cert "${TEST_DIR}/token-client2.crt" "https://${HYPERVE_ADDR}/1.0/instances" | jq '.status_code')" -eq 200 ]
    [ "$(curl -k -s -X POST -d "{\"trust_token\":\"${token}\",\"certificate\":\"${cert}\"}" "https://${HYPERVE_ADDR}/1.0/certificates" | jq '.error_code')" -eq 403 ]

    hyperve config trust list -cf -fcsv | while read -r line; do
        hyperve config trust remove "${line}"
    done

    # Set token expiry to 5 seconds
    hyperve config set core.remote_token_expiry 5S

    # Generate new token
    token="$(hyperve config trust add foo | tail -n1)"

    # Try adding remote. This should succeed.
    hyperve_remote remote add test "${token}"

    # Remove all trusted clients
    hyperve config trust list -cf -fcsv | while read -r line; do
        hyperve config trust remove "${line}"
    done

    # Remove remote
    hyperve_remote remote rm test

    # Generate new token
    token="$(hyperve config trust add foo | tail -n1)"

    # This will cause the token to expire
    sleep 5

    # Try adding remote. This should fail.
    ! hyperve_remote remote add test "${token}" || false

    # Unset token expiry
    hyperve config unset core.remote_token_expiry
}

test_remote_admin() {
    # Clear all certificates
    for fp in $(hyperve config trust list -fcsv -cf); do hyperve config trust remove "${fp}"; done

    ! hyperve_remote remote add badpass "${HYPERVE_ADDR}" --accept-certificate --token badtoken || false
    ! hyperve_remote list badpass: || false

    token="$(hyperve config trust add foo -q)"
    hyperve_remote remote add foo "${HYPERVE_ADDR}" --accept-certificate --token "${token}"
    hyperve_remote remote list | grep 'foo'

    # The pprof profiles are served to trusted clients only.
    hyperve_remote query --raw "foo:/internal/debug/pprof/heap?debug=1" | grep -F "heap profile:"
    hyperve_remote query --raw foo:/internal/debug/pprof/ | grep -F "goroutine"
    [ "$(curl -k -s "https://${HYPERVE_ADDR}/internal/debug/pprof/heap" | jq '.error_code')" -eq 403 ]

    # The held locks are served to trusted clients only.
    hyperve_remote query foo:/internal/debug/locks | jq -e '(.instance_operations | type) == "array" and (.named | type) == "array"'
    [ "$(curl -k -s "https://${HYPERVE_ADDR}/internal/debug/locks" | jq '.error_code')" -eq 403 ]

    hyperve_remote remote set-default foo
    [ "$(hyperve_remote remote get-default)" = "foo" ]

    hyperve_remote remote rename foo bar
    hyperve_remote remote list | grep 'bar'
    hyperve_remote remote list | grep -v 'foo'

    # Filtering
    [ "$(hyperve_remote remote list -f csv -c n ba)" = "bar (current)" ]
    [ "$(hyperve_remote remote list -f csv -c n 'name=^b.*')" = "bar (current)" ]
    hyperve_remote remote list -f csv -c n "url=https://${HYPERVE_ADDR}" | grep -q "^bar "
    ! hyperve_remote remote list -f csv -c n "url=https://${HYPERVE_ADDR}" | grep -qx local || false
    hyperve_remote remote list -f csv -c n protocol=hyperve auth_type=tls | grep -q "^bar "
    ! hyperve_remote remote list -f csv -c n protocol=hyperve auth_type=tls | grep -qx local || false
    ! hyperve_remote remote list -f csv -c n public=true | grep -q "^bar " || false
    [ "$(hyperve_remote remote list -f csv -c n static=false 'name=^b.*')" = "bar (current)" ]
    ! hyperve_remote remote list bogus=true || false
    [ "$(hyperve_remote remote get-default)" = "bar" ]

    ! hyperve_remote remote remove bar || false
    hyperve_remote remote set-default local
    hyperve_remote remote remove bar

    # This is a test for #91, we expect this to block asking for a token if we
    # tried to re-add our cert.
    echo y | hyperve_remote remote add foo "${HYPERVE_ADDR}"
    hyperve_remote remote remove foo

    # we just re-add our cert under a different name to test the cert
    # manipulation mechanism.
    gen_cert client2

    # Test for #623
    token="$(hyperve config trust add foo -q)"
    hyperve_remote remote add test-623 "${HYPERVE_ADDR}" --accept-certificate --token "${token}"
    hyperve_remote remote remove test-623

    # now re-add under a different alias
    hyperve_remote config trust add-certificate "${HYPERVE_CONF}/client2.crt"
    if [ "$(hyperve_remote config trust list -fcsv -cn | wc -l)" -ne 2 ]; then
        echo "wrong number of certs"
        false
    fi

    # Check that we can add domains with valid certs without confirmation:
    if [ -z "${HYPERVE_OFFLINE:-}" ]; then
        hyperve_remote remote add images1 https://images.linuxcontainers.org --protocol=simplestreams
        hyperve_remote remote remove images1
    fi
}

test_remote_usage() {
    # Clear all certificates
    for fp in $(hyperve config trust list -fcsv -cf); do hyperve config trust remove "${fp}"; done

    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR
    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve_remote remote add hyperve2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"

    # we need a public image on localhost

    hyperve_remote image export localhost:testimage "${HYPERVE_DIR}/foo"
    hyperve_remote image delete localhost:testimage
    sum=$(sha256sum "${HYPERVE_DIR}/foo.tar.xz" | cut -d' ' -f1)
    hyperve_remote image import "${HYPERVE_DIR}/foo.tar.xz" localhost: --public
    hyperve_remote image alias create localhost:testimage "${sum}"

    hyperve_remote image delete "hyperve2:${sum}" || true

    hyperve_remote image copy localhost:testimage hyperve2: --copy-aliases --public
    hyperve_remote image delete "localhost:${sum}"
    hyperve_remote image copy "hyperve2:${sum}" local: --copy-aliases --public
    hyperve_remote image info localhost:testimage
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2:
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:$(echo "${sum}" | colrm 3)" hyperve2:
    hyperve_remote image delete "hyperve2:${sum}"

    # test a private image
    hyperve_remote image copy "localhost:${sum}" hyperve2:
    hyperve_remote image delete "localhost:${sum}"
    hyperve_remote init "hyperve2:${sum}" localhost:c1
    hyperve_remote delete localhost:c1

    hyperve_remote image alias create localhost:testimage "${sum}"

    # test remote publish
    hyperve_remote init testimage pub
    hyperve_remote publish pub hyperve2: --alias bar --public a=b
    hyperve_remote image show hyperve2:bar | grep -q "a: b"
    hyperve_remote image show hyperve2:bar | grep -q "public: true"
    ! hyperve_remote image show bar || false
    hyperve_remote delete pub

    # test spawn from public server
    hyperve_remote remote add hyperve2-public "${HYPERVE2_ADDR}" --public --accept-certificate
    hyperve_remote init hyperve2-public:bar pub
    hyperve_remote image delete hyperve2:bar
    hyperve_remote delete pub

    # Double launch to test if the image downloads only once.
    hyperve_remote init localhost:testimage hyperve2:c1 &
    C1PID=$!

    hyperve_remote init localhost:testimage hyperve2:c2
    hyperve_remote delete hyperve2:c2

    wait "${C1PID}"
    hyperve_remote delete hyperve2:c1

    # launch testimage stored on localhost as container c1 on hyperve2
    hyperve_remote launch localhost:testimage hyperve2:c1

    # make sure it is running
    hyperve_remote list hyperve2: | grep c1 | grep RUNNING
    hyperve_remote info hyperve2:c1
    hyperve_remote stop hyperve2:c1 --force
    hyperve_remote delete hyperve2:c1

    # Test that local and public servers can be accessed without a client cert
    mv "${HYPERVE_CONF}/client.crt" "${HYPERVE_CONF}/client.crt.bak"
    mv "${HYPERVE_CONF}/client.key" "${HYPERVE_CONF}/client.key.bak"

    # testimage should still exist on the local server.
    hyperve_remote image list local: | grep -q testimage

    # Skip the truly remote servers in offline mode.  There should always be
    # Ubuntu images in the results for the remote servers.
    if [ -z "${HYPERVE_OFFLINE:-}" ]; then
        hyperve_remote image list images: | grep -i -c ubuntu
    fi

    mv "${HYPERVE_CONF}/client.crt.bak" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/client.key.bak" "${HYPERVE_CONF}/client.key"

    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image alias create localhost:foo "${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=push
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:"${sum}" | grep -q 'public: false'
    ! hyperve_remote image show hyperve2:foo || false
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=push --copy-aliases --public
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:"${sum}" | grep -q 'public: true'
    hyperve_remote image show hyperve2:foo
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=push --copy-aliases --alias=bar
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:foo
    hyperve_remote image show hyperve2:bar
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=relay
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:"${sum}" | grep -q 'public: false'
    ! hyperve_remote image show hyperve2:foo || false
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=relay --copy-aliases --public
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:"${sum}" | grep -q 'public: true'
    hyperve_remote image show hyperve2:foo
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --mode=relay --copy-aliases --alias=bar
    hyperve_remote image show hyperve2:"${sum}"
    hyperve_remote image show hyperve2:foo
    hyperve_remote image show hyperve2:bar
    hyperve_remote image delete "hyperve2:${sum}"

    # Test image copy between projects
    hyperve_remote project create hyperve2:foo
    hyperve_remote image copy "localhost:${sum}" hyperve2: --target-project foo
    hyperve_remote image show hyperve2:"${sum}" --project foo
    hyperve_remote image delete "hyperve2:${sum}" --project foo
    hyperve_remote image copy "localhost:${sum}" hyperve2: --target-project foo --mode=push
    hyperve_remote image show hyperve2:"${sum}" --project foo
    hyperve_remote image delete "hyperve2:${sum}" --project foo
    hyperve_remote image copy "localhost:${sum}" hyperve2: --target-project foo --mode=relay
    hyperve_remote image show hyperve2:"${sum}" --project foo
    hyperve_remote image delete "hyperve2:${sum}" --project foo
    hyperve_remote project delete hyperve2:foo

    # Test image copy with --profile option
    hyperve_remote profile create hyperve2:foo
    hyperve_remote image copy "localhost:${sum}" hyperve2: --profile foo
    hyperve_remote image show hyperve2:"${sum}" | grep -q '\- foo'
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --profile foo --mode=push
    hyperve_remote image show hyperve2:"${sum}" | grep -q '\- foo'
    hyperve_remote image delete "hyperve2:${sum}"

    hyperve_remote image copy "localhost:${sum}" hyperve2: --profile foo --mode=relay
    hyperve_remote image show hyperve2:"${sum}" | grep -q '\- foo'
    hyperve_remote image delete "hyperve2:${sum}"
    hyperve_remote profile delete hyperve2:foo

    hyperve_remote image alias delete localhost:foo

    hyperve_remote remote remove hyperve2
    hyperve_remote remote remove hyperve2-public

    kill_hyperve "$HYPERVE2_DIR"

    # Cleanup the image from the original remote
    hyperve image delete testimage
}

test_list_all_remotes() {
    ensure_import_testimage
    # shellcheck disable=2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Spawn a second daemon and add it as a remote.
    # shellcheck disable=2039,3043
    local HYPERVE2_DIR HYPERVE2_ADDR
    HYPERVE2_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE2_DIR}"
    spawn_hyperve "${HYPERVE2_DIR}" true
    HYPERVE2_ADDR=$(cat "${HYPERVE2_DIR}/hyperve.addr")

    token="$(HYPERVE_DIR=${HYPERVE2_DIR} hyperve config trust add foo -q)"
    hyperve_remote remote add hyperve2 "${HYPERVE2_ADDR}" --accept-certificate --token "${token}"

    # Create an instance on each remote.
    hyperve_remote init localhost:testimage localhost:c1
    hyperve_remote init localhost:testimage hyperve2:c2

    # Both instances show up with their remote.
    hyperve_remote list --all-remotes | grep -q "REMOTE"
    hyperve_remote list --all-remotes -f csv -c Rn | grep -q "^localhost,c1$"
    hyperve_remote list --all-remotes -f csv -c Rn | grep -q "^hyperve2,c2$"

    # Custom columns don't get the remote column added.
    ! hyperve_remote list --all-remotes -c ns | grep -q "REMOTE" || false

    # JSON output includes the remote name.
    [ "$(hyperve_remote list --all-remotes -f json | jq -r '.[] | select(.name == "c2") | .remote')" = "hyperve2" ]

    # Combining with --all-projects.
    hyperve_remote list --all-remotes --all-projects | grep -q "PROJECT"

    # A remote can't be specified together with --all-remotes.
    ! hyperve_remote list localhost: --all-remotes || false

    # Cleanup.
    hyperve_remote delete localhost:c1
    hyperve_remote delete hyperve2:c2
    hyperve_remote remote remove hyperve2
    kill_hyperve "${HYPERVE2_DIR}"
}

test_remote_keepalive() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve_remote launch testimage localhost:c1
    hyperve_remote remote set-keepalive localhost 10

    # Concurrent commands without a running proxy share a single one.
    for _ in 1 2 3 4 5; do
        hyperve exec localhost:c1 -- true &
    done
    sleep 5
    hyperve exec localhost:c1 -- true
    [ "$(pgrep -fc "hyperve remote proxy localhost: ${HYPERVE_CONF}/keepalive/localhost.socket")" -eq 1 ]

    # Input, output and exit codes go through the proxy.
    [ "$(echo hello | hyperve exec localhost:c1 -- cat)" = "hello" ]
    hyperve exec localhost:c1 -- sh -c 'echo err >&2' 2> "${TEST_DIR}/keepalive.err"
    grep -qx err "${TEST_DIR}/keepalive.err"
    ! hyperve exec localhost:c1 -- false || false

    # Event streams are served from the proxy's shared upstream connection.
    hyperve_remote monitor localhost: --type=lifecycle > "${TEST_DIR}/keepalive.log" &
    monitorPID=$!
    sleep 1
    hyperve exec localhost:c1 -- true
    for _ in $(seq 20); do
        if grep -q instance-exec "${TEST_DIR}/keepalive.log"; then
            break
        fi

        sleep 0.5
    done
    grep -q instance-exec "${TEST_DIR}/keepalive.log"
    kill -9 ${monitorPID} || true

    # The proxy keeps working once an events client is gone.
    hyperve exec localhost:c1 -- true
    [ "$(pgrep -fc "hyperve remote proxy localhost: ${HYPERVE_CONF}/keepalive/localhost.socket")" -eq 1 ]

    # Image commands go through the proxy too, so an unusable client key doesn't matter.
    cp "${HYPERVE_CONF}/client.key" "${TEST_DIR}/keepalive.key"
    echo garbage > "${HYPERVE_CONF}/client.key"
    hyperve_remote image list localhost: -f csv -c l | grep -qx testimage
    cp "${TEST_DIR}/keepalive.key" "${HYPERVE_CONF}/client.key"

    hyperve_remote remote set-keepalive localhost 0
    for pid in $(pgrep -f "hyperve remote proxy localhost: ${HYPERVE_CONF}/keepalive/localhost.socket"); do
        kill -9 "${pid}" || true
    done

    hyperve_remote delete -f localhost:c1
}
