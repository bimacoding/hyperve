test_pki() {
    if [ ! -d "/usr/share/easy-rsa/" ]; then
        echo "==> SKIP: The pki test requires easy-rsa to be installed"
        return
    fi

    # Setup the PKI.
    cp -R /usr/share/easy-rsa "${TEST_DIR}/pki"
    (
        set -e
        cd "${TEST_DIR}/pki"
        export EASYRSA_KEY_SIZE=4096

        # shellcheck disable=SC1091
        if [ -e pkitool ]; then
            . ./vars
            ./clean-all
            ./pkitool --initca
            ./pkitool hyperve-client
            ./pkitool hyperve-client-revoked
            # This will revoke the certificate but fail in the end as it tries to then verify the revoked certificate.
            ./revoke-full hyperve-client-revoked || true
        else
            ./easyrsa init-pki
            echo "hyperve" | ./easyrsa build-ca nopass
            ./easyrsa gen-crl
            echo "yes" | ./easyrsa build-client-full hyperve-client nopass
            echo "yes" | ./easyrsa build-client-full hyperve-client-revoked nopass
            echo "yes" | ./easyrsa --subject-alt-name="IP:127.0.0.1" build-server-full hyperve-server-a nopass
            echo "yes" | ./easyrsa --subject-alt-name="IP:127.0.0.1" build-server-full hyperve-server-b nopass
            mkdir keys
            cp pki/private/* keys/
            cp pki/issued/* keys/
            cp pki/ca.crt keys/
            echo "yes" | ./easyrsa revoke hyperve-client-revoked
            ./easyrsa gen-crl
            cp pki/crl.pem keys/
        fi
    )

    # Setup the daemon in normal mode
    HYPERVE5_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE5_DIR}"
    spawn_hyperve "${HYPERVE5_DIR}" true
    HYPERVE5_ADDR=$(cat "${HYPERVE5_DIR}/hyperve.addr")

    # Generate, trust and test a client certificate
    openssl req -x509 -newkey rsa:4096 -sha384 -keyout "${HYPERVE_CONF}/simple-client.key" -nodes -out "${HYPERVE_CONF}/simple-client.crt" -days 1 -subj "/CN=test.local"
    HYPERVE_DIR="${HYPERVE5_DIR}" hyperve config trust add-certificate "${HYPERVE_CONF}/simple-client.crt"
    HYPERVE_DIR="${HYPERVE5_DIR}" hyperve config set user.test foo
    curl -k -s --cert "${HYPERVE_CONF}/simple-client.crt" --key "${HYPERVE_CONF}/simple-client.key" "https://${HYPERVE5_ADDR}/1.0" | grep -q "user.test.*foo" || false

    # Restart the daemon in PKI mode
    shutdown_hyperve "${HYPERVE5_DIR}"
    cp "${TEST_DIR}/pki/keys/ca.crt" "${HYPERVE5_DIR}/server.ca"
    cp "${TEST_DIR}/pki/keys/crl.pem" "${HYPERVE5_DIR}/ca.crl"
    respawn_hyperve "${HYPERVE5_DIR}" true

    # Setup the client.
    INC5_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    cp "${TEST_DIR}/pki/keys/hyperve-client.crt" "${INC5_DIR}/client.crt"
    cp "${TEST_DIR}/pki/keys/hyperve-client.key" "${INC5_DIR}/client.key"
    cp "${TEST_DIR}/pki/keys/ca.crt" "${INC5_DIR}/client.ca"

    # Re-test the regular client certificate
    curl -k -s --cert "${HYPERVE_CONF}/simple-client.crt" --key "${HYPERVE_CONF}/simple-client.key" "https://${HYPERVE5_ADDR}/1.0" hyperve/1.0 | grep -q "user.test.*foo" && false
    fingerprint="$(HYPERVE_DIR="${HYPERVE5_DIR}" hyperve config trust list -cf -fcsv)"
    HYPERVE_DIR="${HYPERVE5_DIR}" hyperve config trust remove "${fingerprint}"

    # Confirm that a valid client certificate works.
    (
        set -e
        # shellcheck disable=SC2030
        export HYPERVE_CONF="${INC5_DIR}"

        # Try adding remote using an incorrect token.
        # This should fail, as if the certificate is unknown and token is wrong then no access should be allowed.
        ! hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token=bar || false

        # Add remote using the correct token.
        # This should work because the client certificate is signed by the CA.
        token="$(HYPERVE_DIR=${HYPERVE5_DIR} hyperve config trust add foo -q)"
        hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token "${token}"
        hyperve_remote config trust list pki-hyperve: -cc -fcsv | grep hyperve-client
        fingerprint="$(hyperve_remote config trust list pki-hyperve: -cf -fcsv)"
        hyperve_remote config trust remove pki-hyperve:"${fingerprint}"
        hyperve_remote remote remove pki-hyperve

        # Add remote using a CA-signed client certificate, and not providing a token.
        # This should succeed and tests that the CA trust is working, as adding the client certificate to the trust
        # store without a token would normally fail.
        HYPERVE_DIR=${HYPERVE5_DIR} hyperve config set core.trust_ca_certificates true
        hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate
        ! hyperve_remote config trust list pki-hyperve: -cc -fcsv | grep hyperve-client || false
        hyperve_remote remote remove pki-hyperve

        # Add remote using a CA-signed client certificate, and providing an incorrect token.
        # This should succeed as is the same as the test above but with an incorrect token rather than no token.
        hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token=bar
        ! hyperve_remote config trust list pki-hyperve: -cc -fcsv | grep hyperve-client || false
        hyperve_remote remote remove pki-hyperve

        # Replace the client certificate with a revoked certificate in the CRL.
        cp "${TEST_DIR}/pki/keys/hyperve-client-revoked.crt" "${INC5_DIR}/client.crt"
        cp "${TEST_DIR}/pki/keys/hyperve-client-revoked.key" "${INC5_DIR}/client.key"

        # Try adding a remote using a revoked client certificate, and the correct token.
        # This should fail, as although revoked certificates can be added to the trust store, they will not be usable.
        token="$(HYPERVE_DIR=${HYPERVE5_DIR} hyperve config trust add foo -q)"
        ! hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token "${token}" || false

        # Try adding a remote using a revoked client certificate, and an incorrect token.
        # This should fail, as if the certificate is revoked and token is wrong then no access should be allowed.
        ! hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token=incorrect || false
    )

    # Confirm that a CA-signed certificate limited to server authentication doesn't.
    if [ -e "${TEST_DIR}/pki/keys/hyperve-server-b.crt" ]; then
        [ "$(curl -k -s --cert "${TEST_DIR}/pki/keys/hyperve-client.crt" --key "${TEST_DIR}/pki/keys/hyperve-client.key" "https://${HYPERVE5_ADDR}/1.0" | jq -r .metadata.auth)" = "trusted" ]
        [ "$(curl -k -s --cert "${TEST_DIR}/pki/keys/hyperve-server-b.crt" --key "${TEST_DIR}/pki/keys/hyperve-server-b.key" "https://${HYPERVE5_ADDR}/1.0" | jq -r .metadata.auth)" = "untrusted" ]
    fi

    # Confirm that a normal, non-PKI certificate doesn't.
    # As HYPERVE_CONF is not set to INC5_DIR where the CA signed client certs are, this will cause the hyperve command to
    # generate a new certificate that isn't trusted by the CA certificate and thus will not be allowed, even with a
    # correct token. This is because the HyperVE TLS listener in CA mode will not consider a client cert that
    # is not signed by the CA as valid.
    token="$(HYPERVE_DIR=${HYPERVE5_DIR} hyperve config trust add foo -q)"
    ! hyperve_remote remote add pki-hyperve "${HYPERVE5_ADDR}" --accept-certificate --token "${token}" || false

    # The same applies to a certificate sent in the request body, only a CA-signed one gets through.
    gen_cert_and_key "${TEST_DIR}/pki-body.key" "${TEST_DIR}/pki-body.crt" "hyperve.local"
    cert="$(sed ':a;N;$!ba;s/\n/\\n/g' "${TEST_DIR}/pki-body.crt")"
    [ "$(curl -k -s -X POST -d "{\"trust_token\":\"${token}\",\"certificate\":\"${cert}\"}" "https://${HYPERVE5_ADDR}/1.0/certificates" | jq '.error_code')" -eq 403 ]
    token="$(HYPERVE_DIR=${HYPERVE5_DIR} hyperve config trust add foo -q)"
    cert="$(sed ':a;N;$!ba;s/\n/\\n/g' "${TEST_DIR}/pki/keys/hyperve-client.crt")"
    [ "$(curl -k -s -X POST -d "{\"trust_token\":\"${token}\",\"certificate\":\"${cert}\"}" "https://${HYPERVE5_ADDR}/1.0/certificates" | jq '.status_code')" -eq 200 ]
    HYPERVE_DIR="${HYPERVE5_DIR}" hyperve config trust show "$(cert_fingerprint "${TEST_DIR}/pki/keys/hyperve-client.crt")" | grep -xF "name: foo"

    # Copies between two servers with CA-issued certificates, validated by the client through the CA alone.
    if [ -e "${TEST_DIR}/pki/keys/hyperve-server-a.crt" ]; then
        shutdown_hyperve "${HYPERVE5_DIR}"
        cp "${TEST_DIR}/pki/keys/hyperve-server-a.crt" "${HYPERVE5_DIR}/server.crt"
        cp "${TEST_DIR}/pki/keys/hyperve-server-a.key" "${HYPERVE5_DIR}/server.key"
        respawn_hyperve "${HYPERVE5_DIR}" true

        HYPERVE6_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE6_DIR}"
        cp "${TEST_DIR}/pki/keys/hyperve-server-b.crt" "${HYPERVE6_DIR}/server.crt"
        cp "${TEST_DIR}/pki/keys/hyperve-server-b.key" "${HYPERVE6_DIR}/server.key"
        cp "${TEST_DIR}/pki/keys/ca.crt" "${HYPERVE6_DIR}/server.ca"
        spawn_hyperve "${HYPERVE6_DIR}" true
        HYPERVE6_ADDR=$(cat "${HYPERVE6_DIR}/hyperve.addr")
        HYPERVE_DIR="${HYPERVE6_DIR}" hyperve config set core.trust_ca_certificates true

        cp "${TEST_DIR}/pki/keys/hyperve-client.crt" "${INC5_DIR}/client.crt"
        cp "${TEST_DIR}/pki/keys/hyperve-client.key" "${INC5_DIR}/client.key"
        (
            set -e
            # shellcheck disable=SC2031
            export HYPERVE_CONF="${INC5_DIR}"

            hyperve_remote remote add pki-a "${HYPERVE5_ADDR}"
            hyperve_remote remote add pki-b "${HYPERVE6_ADDR}"
            [ ! -e "${INC5_DIR}/servercerts/pki-a.crt" ]
            [ ! -e "${INC5_DIR}/servercerts/pki-b.crt" ]

            HYPERVE_DIR="${HYPERVE5_DIR}" ensure_import_testimage
            hyperve_remote init pki-a:testimage pki-a:c1
            hyperve_remote copy pki-a:c1 pki-b:c1
            hyperve_remote info pki-b:c1 | grep -q "Status: STOPPED"

            hyperve_remote image copy pki-a:testimage pki-b: --alias testimage
            hyperve_remote image info pki-b:testimage | grep -q "Fingerprint"

            hyperve_remote storage volume create pki-a:"hypervetest-$(basename "${HYPERVE5_DIR}")" vol1
            hyperve_remote storage volume copy pki-a:"hypervetest-$(basename "${HYPERVE5_DIR}")/vol1" pki-b:"hypervetest-$(basename "${HYPERVE6_DIR}")/vol1"
            hyperve_remote storage volume delete pki-b:"hypervetest-$(basename "${HYPERVE6_DIR}")" vol1
            hyperve_remote storage volume delete pki-a:"hypervetest-$(basename "${HYPERVE5_DIR}")" vol1

            hyperve_remote delete pki-a:c1 pki-b:c1
            hyperve_remote image delete pki-a:testimage pki-b:testimage
            hyperve_remote remote remove pki-a
            hyperve_remote remote remove pki-b
        )

        kill_hyperve "${HYPERVE6_DIR}"
    fi

    kill_hyperve "${HYPERVE5_DIR}"
}
