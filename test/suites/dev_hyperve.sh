test_dev_hyperve() {
    ensure_import_testimage

    (
        cd dev_hyperve-client || return
        # Use -buildvcs=false here to prevent git complaining about untrusted directory when tests are run as root.
        go build -tags netgo -v -buildvcs=false ./...
    )

    hyperve launch testimage dev-hyperve -c security.guestapi=false

    ! hyperve exec dev-hyperve -- test -S /dev/hyperve/sock || false
    hyperve config unset dev-hyperve security.guestapi
    hyperve exec dev-hyperve -- test -S /dev/hyperve/sock
    hyperve file push --mode 0755 "dev_hyperve-client/dev_hyperve-client" dev-hyperve/bin/

    hyperve config set dev-hyperve user.foo bar
    hyperve exec dev-hyperve -- dev_hyperve-client user.foo | grep bar

    hyperve config set dev-hyperve user.foo "bar %s bar"
    hyperve exec dev-hyperve -- dev_hyperve-client user.foo | grep "bar %s bar"

    hyperve config set dev-hyperve security.nesting true
    ! hyperve exec dev-hyperve -- dev_hyperve-client security.nesting | grep true || false

    cmd=$(
        unset -f hyperve
        command -v hyperve
    )
    ${cmd} exec dev-hyperve -- dev_hyperve-client monitor-websocket > "${TEST_DIR}/dev_hyperve-websocket.log" &
    client_websocket=$!

    ${cmd} exec dev-hyperve -- dev_hyperve-client monitor-stream > "${TEST_DIR}/dev_hyperve-stream.log" &
    client_stream=$!

    (
        cat << EOF
metadata:
  key: user.foo
  old_value: bar
  value: baz
timestamp: null
type: config

metadata:
  action: added
  config:
    path: /mnt
    source: ${TEST_DIR}
    type: disk
  name: mnt
timestamp: null
type: device

metadata:
  action: removed
  config:
    path: /mnt
    source: ${TEST_DIR}
    type: disk
  name: mnt
timestamp: null
type: device

EOF
    ) > "${TEST_DIR}/dev_hyperve.expected"

    MATCH=0

    for _ in $(seq 10); do
        hyperve config set dev-hyperve user.foo bar
        hyperve config set dev-hyperve security.nesting true

        true > "${TEST_DIR}/dev_hyperve-websocket.log"
        true > "${TEST_DIR}/dev_hyperve-stream.log"

        hyperve config set dev-hyperve user.foo baz
        hyperve config set dev-hyperve security.nesting false
        hyperve config device add dev-hyperve mnt disk source="${TEST_DIR}" path=/mnt
        hyperve config device remove dev-hyperve mnt

        if [ "$(tr -d '\0' < "${TEST_DIR}/dev_hyperve-websocket.log" | md5sum | cut -d' ' -f1)" != "$(md5sum "${TEST_DIR}/dev_hyperve.expected" | cut -d' ' -f1)" ] || [ "$(tr -d '\0' < "${TEST_DIR}/dev_hyperve-stream.log" | md5sum | cut -d' ' -f1)" != "$(md5sum "${TEST_DIR}/dev_hyperve.expected" | cut -d' ' -f1)" ]; then
            sleep 0.5
            continue
        fi

        MATCH=1
        break
    done

    kill -9 "${client_websocket}"
    kill -9 "${client_stream}"

    ${cmd} monitor --type=lifecycle > "${TEST_DIR}/dev_hyperve.log" &
    monitorDevHyperVEPID=$!

    # Give the monitor a chance to subscribe.
    sleep 1

    # Test instance Ready state
    hyperve info dev-hyperve | grep -q 'Status: RUNNING'
    hyperve exec dev-hyperve -- dev_hyperve-client ready-state true
    [ "$(hyperve config get dev-hyperve volatile.last_state.ready)" = "true" ]

    grep -Fc "instance-ready" "${TEST_DIR}/dev_hyperve.log" | grep -Fx 1

    hyperve info dev-hyperve | grep -q 'Status: READY'
    hyperve exec dev-hyperve -- dev_hyperve-client ready-state false
    [ "$(hyperve config get dev-hyperve volatile.last_state.ready)" = "false" ]

    grep -Fc "instance-ready" "${TEST_DIR}/dev_hyperve.log" | grep -Fx 1

    hyperve info dev-hyperve | grep -q 'Status: RUNNING'

    kill -9 ${monitorDevHyperVEPID} || true

    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    # volatile.last_state.ready should be unset during daemon init
    [ -z "$(hyperve config get dev-hyperve volatile.last_state.ready)" ]

    ${cmd} monitor --type=lifecycle > "${TEST_DIR}/dev_hyperve.log" &
    monitorDevHyperVEPID=$!

    # Give the monitor a chance to subscribe.
    sleep 1

    hyperve exec dev-hyperve -- dev_hyperve-client ready-state true
    [ "$(hyperve config get dev-hyperve volatile.last_state.ready)" = "true" ]

    grep -Fc "instance-ready" "${TEST_DIR}/dev_hyperve.log" | grep -Fx 1

    hyperve stop -f dev-hyperve
    [ "$(hyperve config get dev-hyperve volatile.last_state.ready)" = "false" ]

    hyperve start dev-hyperve
    hyperve exec dev-hyperve -- dev_hyperve-client ready-state true
    [ "$(hyperve config get dev-hyperve volatile.last_state.ready)" = "true" ]

    grep -Fc "instance-ready" "${TEST_DIR}/dev_hyperve.log" | grep -Fx 2

    # Check device configs are available and that NIC hwaddr is available even if volatile.
    hwaddr=$(hyperve config get dev-hyperve volatile.eth0.hwaddr)
    hyperve exec dev-hyperve -- dev_hyperve-client devices | jq -r .eth0.hwaddr | grep -Fx "${hwaddr}"

    hyperve delete dev-hyperve --force
    kill -9 ${monitorDevHyperVEPID} || true

    [ "${MATCH}" = "1" ] || false
}
