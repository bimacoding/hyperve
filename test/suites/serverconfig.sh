test_server_config() {
    HYPERVE_SERVERCONFIG_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    spawn_hyperve "${HYPERVE_SERVERCONFIG_DIR}" true
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    test_server_config_access
    test_server_config_storage
    test_server_config_defaults
    test_server_config_ovn

    kill_hyperve "${HYPERVE_SERVERCONFIG_DIR}"
}

test_server_config_access() {
    # test untrusted server GET
    my_curl -X GET "https://$(cat "${HYPERVE_SERVERCONFIG_DIR}/hyperve.addr")/1.0" | grep -v -q environment

    # test authentication type
    curl --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0" | jq .metadata.auth_methods | grep tls

    # test fetch metadata validation.
    [ "$(curl --silent --unix-socket "$HYPERVE_DIR/unix.socket" -w "%{http_code}" -o /dev/null -H 'Sec-Fetch-Site: same-origin' "hyperve/1.0")" = "200" ]
    [ "$(curl --silent --unix-socket "$HYPERVE_DIR/unix.socket" -w "%{http_code}" -o /dev/null -H 'Sec-Fetch-Site: cross-site' "hyperve/1.0")" = "403" ]
    [ "$(curl --silent --unix-socket "$HYPERVE_DIR/unix.socket" -w "%{http_code}" -o /dev/null -H 'Sec-Fetch-Site: same-site' "hyperve/1.0")" = "403" ]
}

test_server_config_storage() {
    # shellcheck disable=2039,3043
    local hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" = "ceph" ]; then
        return
    fi

    ensure_import_testimage
    pool=$(hyperve profile device get default root pool)

    hyperve init testimage foo
    hyperve query --wait /1.0/instances/foo/backups -X POST -d '{\"expires_at\": \"2100-01-01T10:00:00-05:00\"}'

    # Record before
    BACKUPS_BEFORE=$(find "${HYPERVE_DIR}/backups/" | sort)
    IMAGES_BEFORE=$(find "${HYPERVE_DIR}/images/" | sort)

    hyperve storage volume create "${pool}" backups
    hyperve storage volume create "${pool}" images

    # Validate errors
    ! hyperve config set storage.backups_volume foo/bar
    ! hyperve config set storage.images_volume foo/bar
    ! hyperve config set storage.backups_volume "${pool}/bar"
    ! hyperve config set storage.images_volume "${pool}/bar"

    hyperve storage volume snapshot create "${pool}" backups
    hyperve storage volume snapshot create "${pool}" images
    ! hyperve config set storage.backups_volume "${pool}/backups"
    ! hyperve config set storage.images_volume "${pool}/images"

    hyperve storage volume snapshot delete "${pool}" backups snap0
    hyperve storage volume snapshot delete "${pool}" images snap0

    # Set the configuration
    hyperve config set storage.backups_volume "${pool}/backups"
    hyperve config set storage.images_volume "${pool}/images"

    # Record after
    BACKUPS_AFTER=$(find "${HYPERVE_DIR}/backups/" | sort)
    IMAGES_AFTER=$(find "${HYPERVE_DIR}/images/" | sort)

    # Validate content
    if [ "${BACKUPS_BEFORE}" != "${BACKUPS_AFTER}" ]; then
        echo "Backups dir content mismatch"
        false
    fi

    if [ "${IMAGES_BEFORE}" != "${IMAGES_AFTER}" ]; then
        echo "Images dir content mismatch"
        false
    fi

    # Validate more errors
    ! hyperve storage volume delete "${pool}" backups
    ! hyperve storage volume delete "${pool}" images
    ! hyperve storage volume rename "${pool}" backups backups1
    ! hyperve storage volume rename "${pool}" images images1
    ! hyperve storage volume snapshot create "${pool}" backups
    ! hyperve storage volume snapshot create "${pool}" images

    # Modify container and publish to image on custom volume.
    hyperve start foo
    hyperve exec foo -- touch /root/foo
    hyperve stop -f foo
    hyperve publish foo --alias fooimage

    # Launch container from published image on custom volume.
    hyperve init fooimage foo2
    hyperve delete -f foo2
    hyperve image delete fooimage

    # Reset and cleanup
    hyperve config unset storage.backups_volume
    hyperve config unset storage.images_volume
    hyperve storage volume delete "${pool}" backups
    hyperve storage volume delete "${pool}" images
    hyperve delete -f foo
}

test_server_config_defaults() {
    # Explicitly setting a key to its default value is kept.
    hyperve config set images.compression_algorithm=gzip
    hyperve config show | grep -qF "images.compression_algorithm: gzip"
    hyperve admin sql global "SELECT key FROM config" | grep -qF images.compression_algorithm

    # It survives unrelated changes.
    hyperve config set user.foo=bar
    hyperve config show | grep -qF "images.compression_algorithm: gzip"
    hyperve config unset user.foo

    # Clearing it removes it entirely.
    hyperve config unset images.compression_algorithm
    ! hyperve config show | grep -qF images.compression_algorithm || false
    ! hyperve admin sql global "SELECT key FROM config" | grep -qF images.compression_algorithm || false

    # Clearing a non-default value doesn't pin the default.
    hyperve config set images.compression_algorithm=xz
    hyperve config unset images.compression_algorithm
    ! hyperve admin sql global "SELECT key FROM config" | grep -qF images.compression_algorithm || false
}

test_server_config_ovn() {
    # Configuring OVN must fail when it can't be reached and leave no trace in the database.
    ! HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve config set network.ovn.northbound_connection=tcp:127.0.0.1:1 || false
    [ "$(HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve config get network.ovn.northbound_connection)" = "" ]
    ! HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve admin sql global "SELECT key FROM config" | grep -qF network.ovn.northbound_connection || false

    # Clearing the key must work without OVN as long as no OVN network exists.
    # The daemon caches the global config so it must be restarted after the direct database write.
    HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve admin sql global "INSERT INTO config (key, value) VALUES ('network.ovn.northbound_connection', 'tcp:127.0.0.1:1')"
    shutdown_hyperve "${HYPERVE_SERVERCONFIG_DIR}"
    respawn_hyperve "${HYPERVE_SERVERCONFIG_DIR}" true
    [ "$(HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve config get network.ovn.northbound_connection)" = "tcp:127.0.0.1:1" ]
    HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve config unset network.ovn.northbound_connection
    [ "$(HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve config get network.ovn.northbound_connection)" = "" ]
    ! HYPERVE_DIR="${HYPERVE_SERVERCONFIG_DIR}" hyperve admin sql global "SELECT key FROM config" | grep -qF network.ovn.northbound_connection || false
}
