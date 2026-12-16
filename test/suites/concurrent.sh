test_concurrent() {
    if [ -z "${HYPERVE_CONCURRENT:-}" ]; then
        echo "==> SKIP: HYPERVE_CONCURRENT isn't set"
        return
    fi

    ensure_import_testimage

    spawn_container() {
        set -e

        name=concurrent-${1}

        hyperve launch testimage "${name}"
        hyperve info "${name}" | grep RUNNING
        echo abc | hyperve exec "${name}" -- cat | grep abc
        hyperve stop "${name}" --force
        hyperve delete "${name}"
    }

    PIDS=""

    for id in $(seq $(($(find /sys/bus/cpu/devices/ -type l | wc -l) * 8))); do
        spawn_container "${id}" 2>&1 | tee "${HYPERVE_DIR}/hyperve-${id}.out" &
        PIDS="${PIDS} $!"
    done

    for pid in ${PIDS}; do
        wait "${pid}"
    done

    ! hyperve list | grep -q concurrent || false
}
