test_fdleak() {
    HYPERVE_FDLEAK_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_FDLEAK_DIR}"
    spawn_hyperve "${HYPERVE_FDLEAK_DIR}" true
    pid=$(cat "${HYPERVE_FDLEAK_DIR}/hyperve.pid")

    beforefds=$(/bin/ls "/proc/${pid}/fd" | wc -l)
    (
        set -e
        # shellcheck disable=SC2034
        HYPERVE_DIR=${HYPERVE_FDLEAK_DIR}

        ensure_import_testimage

        for i in $(seq 5); do
            hyperve init testimage "leaktest${i}"
            hyperve info "leaktest${i}"
            hyperve start "leaktest${i}"
            hyperve exec "leaktest${i}" -- ps -ef
            hyperve stop "leaktest${i}" --force
            hyperve delete "leaktest${i}"
        done

        hyperve list
        hyperve query /internal/debug/gc

        exit 0
    )

    # Check for open handles to liblxc lxc.log files.
    ! find "/proc/${pid}/fd" -ls | grep lxc.log || false

    for i in $(seq 20); do
        afterfds=$(/bin/ls "/proc/${pid}/fd" | wc -l)
        leakedfds=$((afterfds - beforefds))

        [ "${leakedfds}" -gt 5 ] || break
        sleep 0.5
    done

    bad=0
    # shellcheck disable=SC2015
    [ "${leakedfds}" -gt 5 ] && bad=1 || true
    if [ ${bad} -eq 1 ]; then
        echo "${leakedfds} FDS leaked"
        ls "/proc/${pid}/fd" -al
        netstat -anp 2>&1 | grep "${pid}/"
        false
    fi

    kill_hyperve "${HYPERVE_FDLEAK_DIR}"
}
