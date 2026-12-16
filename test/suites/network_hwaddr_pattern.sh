test_network_hwaddr_pattern() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve network create "inct$$"
    hyperve init testimage nettest -n "inct$$"
    hyperve start nettest

    # First, check for the default Zabbly MAC
    ip link show "inct$$" | grep -q 'link/ether 10:66:6a:'
    hyperve exec nettest -- ip link show eth0 | grep -q 'link/ether 10:66:6a:'
    hyperve stop -f nettest

    # Then, override the MAC pattern globally
    hyperve config set network.hwaddr_pattern=00:11:22:xx:xx:xx
    hyperve config unset nettest volatile.eth0.hwaddr
    # Refresh the bridge
    hyperve network set "inct$$" bridge.mtu=1500
    ip link show "inct$$" | grep -q 'link/ether 00:11:22:'
    hyperve start nettest
    hyperve exec nettest -- ip link show eth0 | grep -q 'link/ether 00:11:22:'
    hyperve stop -f nettest

    # Finally, create a project and override its MAC pattern
    hyperve project create foo
    hyperve project switch foo
    ensure_import_testimage
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve project switch default
    hyperve project set foo network.hwaddr_pattern=00:33:44:xx:xx:xx
    hyperve config unset nettest volatile.eth0.hwaddr
    hyperve start nettest
    hyperve exec nettest -- ip link show eth0 | grep -q 'link/ether 00:11:22:'
    hyperve stop -f nettest
    hyperve init --project foo testimage nettest-foo -n "inct$$"
    hyperve start --project foo nettest-foo
    hyperve exec --project foo nettest-foo -- ip link show eth0 | grep -q 'link/ether 00:33:44:'
    hyperve stop --project foo -f nettest-foo
    hyperve delete --project foo -f nettest-foo

    if hyperve project set foo features.networks=true && hyperve network create --project foo "inct$$-foo"; then
        ip link show "inct$$-foo" | grep -q 'link/ether 00:33:44:'
        hyperve network delete --project foo "inct$$-foo"
    else
        echo "==> SKIP: Skipping OVN tests"
    fi

    hyperve image remove --project foo testimage
    hyperve project delete foo
    hyperve delete -f nettest
    hyperve network delete "inct$$"
}
