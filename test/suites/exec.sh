test_exec() {
    ensure_import_testimage

    name=x1
    hyperve launch testimage x1
    hyperve list ${name} | grep RUNNING

    exec_container_noninteractive() {
        echo "abc${1}" | hyperve exec "${name}" --force-noninteractive -- cat | grep abc
    }

    exec_container_interactive() {
        echo "abc${1}" | hyperve exec "${name}" -- cat | grep abc
    }

    for i in $(seq 1 25); do
        exec_container_interactive "${i}" > "${HYPERVE_DIR}/exec-${i}.out" 2>&1
    done

    for i in $(seq 1 25); do
        exec_container_noninteractive "${i}" > "${HYPERVE_DIR}/exec-${i}.out" 2>&1
    done

    # Check non-websocket based exec works.
    opID=$(hyperve query -X POST -d '{\"command\":[\"touch\",\"/root/foo1\"],\"record-output\":false}' /1.0/instances/x1/exec | jq -r .id)
    sleep 1
    hyperve query /1.0/operations/"${opID}" | jq .metadata.return | grep -F "0"
    hyperve exec x1 -- stat /root/foo1

    opID=$(hyperve query -X POST -d '{\"command\":[\"missingcmd\"],\"record-output\":false}' /1.0/instances/x1/exec | jq -r .id)
    sleep 1
    hyperve query /1.0/operations/"${opID}" | jq .metadata.return | grep -F "127"

    echo "hello" | hyperve exec x1 -- tee /root/foo1
    opID=$(hyperve query -X POST -d '{\"command\":[\"cat\",\"/root/foo1\"],\"record-output\":true}' /1.0/instances/x1/exec | jq -r .id)
    sleep 1
    stdOutURL=$(hyperve query /1.0/operations/"${opID}" | jq '.metadata.output["1"]')
    hyperve query "${stdOutURL}" | grep -F "hello"

    hyperve stop "${name}" --force
    hyperve delete "${name}"
}

test_concurrent_exec() {
    if [ -z "${HYPERVE_CONCURRENT:-}" ]; then
        echo "==> SKIP: HYPERVE_CONCURRENT isn't set"
        return
    fi

    ensure_import_testimage

    name=x1
    hyperve launch testimage x1
    hyperve list ${name} | grep RUNNING

    exec_container_noninteractive() {
        echo "abc${1}" | hyperve exec "${name}" --force-noninteractive -- cat | grep abc
    }

    exec_container_interactive() {
        echo "abc${1}" | hyperve exec "${name}" -- cat | grep abc
    }

    PIDS=""
    for i in $(seq 1 25); do
        exec_container_interactive "${i}" > "${HYPERVE_DIR}/exec-${i}.out" 2>&1 &
        PIDS="${PIDS} $!"
    done

    for i in $(seq 1 25); do
        exec_container_noninteractive "${i}" > "${HYPERVE_DIR}/exec-${i}.out" 2>&1 &
        PIDS="${PIDS} $!"
    done

    for pid in ${PIDS}; do
        wait "${pid}"
    done

    hyperve stop "${name}" --force
    hyperve delete "${name}"
}

test_exec_exit_code() {
    ensure_import_testimage
    hyperve launch testimage x1

    hyperve exec x1 -- true || exitCode=$?
    [ "${exitCode:-0}" -eq 0 ]

    hyperve exec x1 -- false || exitCode=$?
    [ "${exitCode:-0}" -eq 1 ]

    hyperve exec x1 -- invalid-command || exitCode=$?
    [ "${exitCode:-0}" -eq 127 ]

    # Failures without a command exit status.
    hyperve exec missing -- true || exitCode=$?
    [ "${exitCode:-0}" -eq 255 ]

    hyperve stop --force x1
    exitCode=0
    hyperve exec x1 -- true || exitCode=$?
    [ "${exitCode:-0}" -eq 255 ]

    hyperve delete --force x1
}
