# hyperve CLI related test helpers.

hyperve() {
    set +x
    INC_LOCAL=1 hyperve_remote "$@"
}

hyperve_remote() {
    set +x
    # shellcheck disable=SC2039,3043
    local injected cmd arg

    injected=0
    # find the path to hyperve binary, not the shell wrapper function
    cmd=$(
        unset -f hyperve
        command -v hyperve
    )

    # shellcheck disable=SC2048,SC2068
    for arg in "$@"; do
        if [ "${arg}" = "--" ]; then
            injected=1
            cmd="${cmd} ${DEBUG:-}"
            [ -n "${INC_LOCAL}" ] && cmd="${cmd} --force-local"
            cmd="${cmd} --"
        elif [ "${arg}" = "--force-local" ]; then
            continue
        else
            cmd="${cmd} \"${arg}\""
        fi
    done

    if [ "${injected}" = "0" ]; then
        cmd="${cmd} ${DEBUG-}"
    fi
    if [ -n "${DEBUG:-}" ]; then
        eval "set -x;timeout --foreground ${HYPERVE_CLI_TIMEOUT:-120} ${cmd}"
    else
        eval "timeout --foreground ${HYPERVE_CLI_TIMEOUT:-120} ${cmd}"
    fi
}

gen_cert() {
    # Temporarily move the existing cert to trick hyperve into generating a
    # second cert.  hyperve will only generate a cert when adding a remote
    # server with a HTTPS scheme.  The remote server URL just needs to
    # be syntactically correct to get past initial checks; in fact, we
    # don't want it to succeed, that way we don't have to delete it later.
    [ -f "${HYPERVE_CONF}/${1}.crt" ] && return
    mv "${HYPERVE_CONF}/client.crt" "${HYPERVE_CONF}/client.crt.bak"
    mv "${HYPERVE_CONF}/client.key" "${HYPERVE_CONF}/client.key.bak"
    echo y | hyperve_remote remote add "remote-placeholder-$$" https://0.0.0.0 || true
    mv "${HYPERVE_CONF}/client.crt" "${HYPERVE_CONF}/${1}.crt"
    mv "${HYPERVE_CONF}/client.key" "${HYPERVE_CONF}/${1}.key"
    mv "${HYPERVE_CONF}/client.crt.bak" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/client.key.bak" "${HYPERVE_CONF}/client.key"
}
