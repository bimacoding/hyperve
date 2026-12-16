test_hyperve_user() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve-user --group nogroup &
    USER_PID="$!"
    while :; do
        [ -S "${HYPERVE_DIR}/unix.socket.user" ] && break
        sleep 0.5
    done

    USER_TEMPDIR="${TEST_DIR}/user"
    mkdir "${USER_TEMPDIR}"
    chown nobody:nogroup "${USER_TEMPDIR}"

    cmd=$(
        unset -f hyperve
        command -v hyperve
    )
    sudo -u nobody -Es -- env HYPERVE_CONF="${USER_TEMPDIR}" "${cmd}" project list

    # A home directory that isn't the user's own doesn't give access to host paths.
    useradd -M -N -g nogroup -d / -s /bin/sh hyperve-test-user
    USER_ID="$(id -u hyperve-test-user)"
    mkdir "${TEST_DIR}/user-root"
    chown hyperve-test-user:nogroup "${TEST_DIR}/user-root"
    sudo -u hyperve-test-user -Es -- env HYPERVE_CONF="${TEST_DIR}/user-root" "${cmd}" project list
    userdel hyperve-test-user

    [ "$(hyperve project get "user-${USER_ID}" restricted.devices.disk.paths)" = "" ]
    [ "$(hyperve project get "user-${USER_ID}" restricted.devices.disk)" != "allow" ]

    # Confirm that a user moved to another project isn't reset on restart.
    USER_UID="$(id -u nobody)"
    USER_FINGERPRINT="$(hyperve config trust list --format csv --columns nf | grep -F "hyperve-user-${USER_UID}" | cut -d, -f2)"
    hyperve project create user-moved
    hyperve config trust show "${USER_FINGERPRINT}" | sed -e "s/- user-${USER_UID}/- user-moved/" | hyperve config trust edit "${USER_FINGERPRINT}"
    hyperve project delete "user-${USER_UID}"

    kill -9 "${USER_PID}"
    rm -f "${HYPERVE_DIR}/unix.socket.user"

    hyperve-user --group nogroup &
    USER_PID="$!"
    while :; do
        [ -S "${HYPERVE_DIR}/unix.socket.user" ] && break
        sleep 0.5
    done

    sudo -u nobody -Es -- env HYPERVE_CONF="${USER_TEMPDIR}" "${cmd}" project list --format csv | grep -F user-moved
    [ -f "${HYPERVE_DIR}/users/${USER_UID}/client.key" ]

    kill -9 "${USER_PID}"
}
