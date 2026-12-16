test_tls_restrictions() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    gen_cert_and_key "${HYPERVE_CONF}/metrics.key" "${HYPERVE_CONF}/metrics.crt" "metrics.local"

    # Ensure type=metrics certificates cannot access anything besides /1.0/metrics.
    curl -k -s --cert "${HYPERVE_CONF}/metrics.crt" --key "${HYPERVE_CONF}/metrics.key" "https://${HYPERVE_ADDR}/1.0/metrics" | grep -F '"error_code":403'
    hyperve config trust add-certificate "${HYPERVE_CONF}/metrics.crt" --type=metrics
    curl -k -s --cert "${HYPERVE_CONF}/metrics.crt" --key "${HYPERVE_CONF}/metrics.key" "https://${HYPERVE_ADDR}/1.0/metrics" | grep -Fx '# EOF'

    curl -k -s --cert "${HYPERVE_CONF}/metrics.crt" --key "${HYPERVE_CONF}/metrics.key" "https://${HYPERVE_ADDR}/1.0/certificates" | grep -F '"error_code":403'

    # Cleanup type=metrics certificate.
    METRICS_FINGERPRINT="$(hyperve config trust list --format csv --columns cf | grep -F metrics.local | cut -d, -f2)"
    hyperve config trust remove "${METRICS_FINGERPRINT}"

    FINGERPRINT="$(hyperve config trust list --format csv --columns nf | grep -F foo | cut -d, -f2)"

    # Validate admin rights with no restrictions
    hyperve_remote project create localhost:blah

    # Validate normal view with no restrictions
    hyperve_remote project list localhost: | grep -q default
    hyperve_remote project list localhost: | grep -q blah

    # Apply restrictions
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/restricted: false/restricted: true/" | hyperve config trust edit "${FINGERPRINT}"

    # Confirm no project visible when none listed
    [ "$(hyperve_remote project list localhost: --format csv | wc -l)" = 0 ]

    # Allow access to project blah
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/projects: \[\]/projects: ['blah']/" -e "s/restricted: false/restricted: true/" | hyperve config trust edit "${FINGERPRINT}"

    # Validate restricted view
    ! hyperve_remote project list localhost: | grep -q default || false
    hyperve_remote project list localhost: | grep -q blah

    ! hyperve_remote project create localhost:blah1 || false

    # Confirm inability to change certificate type
    ! hyperve query "/1.0/certificates/${FINGERPRINT}" -X PATCH -d '{"type": "server"}' || false

    # Certificates issued by a trusted CA certificate are trusted as the CA's entry.
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -keyout "${HYPERVE_CONF}/ca.key" -nodes -out "${HYPERVE_CONF}/ca.crt" -days 1 -subj "/CN=ca.local"
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -nodes -keyout "${HYPERVE_CONF}/leaf.key" -out "${HYPERVE_CONF}/leaf.csr" -subj "/CN=leaf.local"
    openssl x509 -req -in "${HYPERVE_CONF}/leaf.csr" -CA "${HYPERVE_CONF}/ca.crt" -CAkey "${HYPERVE_CONF}/ca.key" -CAcreateserial -sha384 -days 1 -out "${HYPERVE_CONF}/leaf.crt"
    CA_FINGERPRINT="$(cert_fingerprint "${HYPERVE_CONF}/ca.crt")"

    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" "https://${HYPERVE_ADDR}/1.0/projects" | grep -F '"error_code":403'
    hyperve config trust add-certificate "${HYPERVE_CONF}/ca.crt" --name ca.local --restricted --projects blah
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" "https://${HYPERVE_ADDR}/1.0" | grep -F "\"auth_user_name\":\"${CA_FINGERPRINT}\""
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" "https://${HYPERVE_ADDR}/1.0/projects" | grep -F '"/1.0/projects/blah"'
    ! curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" "https://${HYPERVE_ADDR}/1.0/projects" | grep -F '"/1.0/projects/default"' || false

    # The issued certificate cannot alter or renew the CA entry.
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" -X PATCH -d '{"restricted": false}' "https://${HYPERVE_ADDR}/1.0/certificates/${CA_FINGERPRINT}" | grep -F '"error_code":403'
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" -X PATCH -d "{\"certificate\":\"$(sed ':a;N;$!ba;s/\n/\\n/g' "${HYPERVE_CONF}/leaf.crt")\"}" "https://${HYPERVE_ADDR}/1.0/certificates/${CA_FINGERPRINT}" | grep -F '"error_code":403'
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" -X DELETE "https://${HYPERVE_ADDR}/1.0/certificates/${CA_FINGERPRINT}" | grep -F '"error_code":403'

    hyperve config trust remove "${CA_FINGERPRINT}"
    curl -k -s --cert "${HYPERVE_CONF}/leaf.crt" --key "${HYPERVE_CONF}/leaf.key" "https://${HYPERVE_ADDR}/1.0/projects" | grep -F '"error_code":403'
    rm -f "${HYPERVE_CONF}/ca.key" "${HYPERVE_CONF}/ca.crt" "${HYPERVE_CONF}/ca.srl" "${HYPERVE_CONF}/leaf.key" "${HYPERVE_CONF}/leaf.csr" "${HYPERVE_CONF}/leaf.crt"

    # Long-running sessions end once the client loses access.
    hyperve project set blah features.images=false features.profiles=false
    hyperve launch testimage c1 --project blah
    (INC_LOCAL="" hyperve_remote exec localhost:c1 --project blah -- sleep 300) &
    EXEC_PID=$!
    sleep 5
    kill -0 "${EXEC_PID}"

    hyperve config trust show "${FINGERPRINT}" | sed -e ':a;N;$!ba;s/projects:\n *- blah/projects: []/' | hyperve config trust edit "${FINGERPRINT}"
    for _ in $(seq 40); do
        kill -0 "${EXEC_PID}" 2> /dev/null || break
        sleep 1
    done
    ! kill -0 "${EXEC_PID}" 2> /dev/null || false
    ! hyperve exec c1 --project blah -- ps | grep -q "sleep 300" || false
    hyperve delete c1 --project blah --force

    # Cleanup
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/restricted: true/restricted: false/" | hyperve config trust edit "${FINGERPRINT}"
    hyperve project delete blah
}

test_certificate_edit() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Generate a certificate
    gen_cert_and_key "${HYPERVE_CONF}/client.key.new" "${HYPERVE_CONF}/client.crt.new" "test.local"

    FINGERPRINT="$(hyperve config trust list --format csv --columns f)"

    # Try replacing the old certificate with a new one.
    # This should succeed as the user is listed as an admin.
    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" -X PATCH -d "{\"certificate\":\"$(sed ':a;N;$!ba;s/\n/\\n/g' "${HYPERVE_CONF}/client.crt.new")\"}" "https://${HYPERVE_ADDR}/1.0/certificates/${FINGERPRINT}"

    # Record new fingerprint
    FINGERPRINT="$(hyperve config trust list --format csv --columns f)"

    # Move new certificate and key to HYPERVE_CONF and back up old files.
    mv "${HYPERVE_CONF}/client.crt" "${HYPERVE_CONF}/client.crt.bak"
    mv "${HYPERVE_CONF}/client.key" "${HYPERVE_CONF}/client.key.bak"
    mv "${HYPERVE_CONF}/client.crt.new" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/client.key.new" "${HYPERVE_CONF}/client.key"

    hyperve_remote project create localhost:blah

    # Apply restrictions
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/restricted: false/restricted: true/" | hyperve config trust edit "${FINGERPRINT}"

    # Add created project to the list of restricted projects. This way, the user will be listed as
    # a normal user instead of an admin.
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/projects: \[\]/projects: \[blah\]/" | hyperve config trust edit "${FINGERPRINT}"

    # Try replacing the new certificate with the old one.
    # This should succeed as well as the certificate may be changed.
    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" -X PATCH -d "{\"certificate\":\"$(sed ':a;N;$!ba;s/\n/\\n/g' "${HYPERVE_CONF}/client.crt.bak")\"}" "https://${HYPERVE_ADDR}/1.0/certificates/${FINGERPRINT}"

    # Move new certificate and key to HYPERVE_CONF.
    mv "${HYPERVE_CONF}/client.crt.bak" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/client.key.bak" "${HYPERVE_CONF}/client.key"

    # Record new fingerprint
    FINGERPRINT="$(hyperve config trust list --format csv --columns f)"

    # Trying to change other fields should fail as a non-admin.
    ! hyperve_remote config trust show "${FINGERPRINT}" | sed -e "s/restricted: true/restricted: false/" | hyperve_remote config trust edit localhost:"${FINGERPRINT}" || false

    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" -X PATCH -d "{\"restricted\": false}" "https://${HYPERVE_ADDR}/1.0/certificates/${FINGERPRINT}" | grep -F '"error_code":403'

    ! hyperve_remote config trust show "${FINGERPRINT}" | sed -e "s/name:.*/name: bar/" | hyperve_remote config trust edit localhost:"${FINGERPRINT}" || false

    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" -X PATCH -d "{\"name\": \"bar\"}" "https://${HYPERVE_ADDR}/1.0/certificates/${FINGERPRINT}" | grep -F '"error_code":403'

    ! hyperve_remote config trust show "${FINGERPRINT}" | sed -e ':a;N;$!ba;s/projects:\n  - blah/projects: \[\]/' | hyperve_remote config trust edit localhost:"${FINGERPRINT}" || false

    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" -X PATCH -d "{\"projects\": []}" "https://${HYPERVE_ADDR}/1.0/certificates/${FINGERPRINT}" | grep -F '"error_code":403'

    # Cleanup
    hyperve config trust show "${FINGERPRINT}" | sed -e "s/restricted: true/restricted: false/" | hyperve config trust edit "${FINGERPRINT}"

    hyperve config trust show "${FINGERPRINT}" | sed -e ':a;N;$!ba;s/projects:\n  - blah/projects: \[\]/' | hyperve config trust edit "${FINGERPRINT}"

    hyperve project delete blah
}
