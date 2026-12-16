test_syslog_socket() {
    hyperve config set core.syslog_socket=true
    hyperve monitor --type=network-acl > "${TEST_DIR}/ovn.log" &
    monitorOVNPID=$!

    sleep 1
    echo "<29> ovs|ovn-controller|00017|acl_log(foo)|INFO|name=\"some-acl\"" | socat - unix-sendto:"${HYPERVE_DIR}/syslog.socket"

    sleep 1

    kill -9 ${monitorOVNPID} || true
    grep -qF "type: network-acl" "${TEST_DIR}/ovn.log"
    grep -qF "name=\"some-acl\"" "${TEST_DIR}/ovn.log"

    hyperve config unset core.syslog_socket
}
