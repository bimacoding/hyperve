assert_systemd_credentials_entries() {
    entries=$(hyperve exec foo -- ls -A1 /dev/.hyperve-systemd-credentials | wc -l)
    if [ "$entries" != "$1" ]; then
        printf "Expected %s entries in systemd credentials directory; got %s\n" "$1" "$entries"
        false
    fi
}

assert_systemd_credentials_value() {
    value=$(hyperve exec foo cat "/dev/.hyperve-systemd-credentials/$1")
    if [ "$value" != "$2" ]; then
        printf "Expected %s for systemd credential %s; got %s\n" "$2" "$1" "$value"
        false
    fi
}

test_systemd() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve launch testimage foo
    stat=$(hyperve exec foo -- stat -c%a /dev/.hyperve-systemd-credentials)
    if [ "$stat" != "100" ]; then
        echo "Wrong permissions on systemd credentials directory"
        false
    fi

    assert_systemd_credentials_entries 0

    # Regular credential
    hyperve config set foo systemd.credential.foo bar
    assert_systemd_credentials_entries 1
    assert_systemd_credentials_value foo bar

    # Base64 credential
    hyperve config set foo systemd.credential-binary.xxx eXl5
    assert_systemd_credentials_entries 2
    assert_systemd_credentials_value foo bar
    assert_systemd_credentials_value xxx yyy

    # Mutually exclusive credential and credential-binary keys
    ! hyperve config set foo systemd.credential-binary.foo=YmF6========= || false
    hyperve config unset foo systemd.credential.foo

    # Base64 credential with superfluous padding
    hyperve config set foo systemd.credential-binary.foo=YmF6=========
    assert_systemd_credentials_entries 2
    assert_systemd_credentials_value foo baz
    assert_systemd_credentials_value xxx yyy

    # Consistency after reboot
    hyperve restart foo --force
    assert_systemd_credentials_entries 2
    assert_systemd_credentials_value foo baz
    assert_systemd_credentials_value xxx yyy

    # Credential deletion
    hyperve config unset foo systemd.credential-binary.foo
    assert_systemd_credentials_entries 1
    assert_systemd_credentials_value xxx yyy

    hyperve rm -f foo
}
