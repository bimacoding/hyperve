test_network() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve init testimage nettest

    # Test DNS resolution of instance names
    hyperve network create inct$$
    hyperve launch testimage 0abc -n inct$$
    hyperve launch testimage def0 -n inct$$
    v4_addr="$(hyperve network get inct$$ ipv4.address | cut -d/ -f1)"
    sleep 2
    dig @"${v4_addr}" 0abc.hyperve
    dig @"${v4_addr}" def0.hyperve
    hyperve delete -f 0abc
    hyperve delete -f def0

    # Test disabling host /etc/hosts records
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    ! tr '\0' ' ' < "/proc/${dnsmasq_pid}/cmdline" | grep -q -- "--no-hosts" || false
    hyperve network set inct$$ dns.include_hosts=false
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    tr '\0' ' ' < "/proc/${dnsmasq_pid}/cmdline" | grep -q -- "--no-hosts"

    # Test that a stale dnsmasq.pid never results in an unrelated process being signalled
    sleep infinity &
    victim_pid=$!
    kill -9 "${dnsmasq_pid}"
    sed -i "s/^pid: .*/pid: ${victim_pid}/" "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid"
    hyperve network set inct$$ dns.include_hosts=true
    kill -0 "${victim_pid}"
    [ "$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")" != "${victim_pid}" ]

    # Same with a pid file lacking the process identity (written by older versions)
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    kill -9 "${dnsmasq_pid}"
    sed -i -e "s/^pid: .*/pid: ${victim_pid}/" -e "/^start_time:/d" -e "/^boot_id:/d" "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid"
    hyperve network set inct$$ dns.include_hosts=false
    kill -0 "${victim_pid}"
    kill -9 "${victim_pid}"
    wait "${victim_pid}" || true

    # Test that an empty dnsmasq.pid (left by a power loss) doesn't prevent the network from starting
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    kill -9 "${dnsmasq_pid}"
    : > "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid"
    hyperve network set inct$$ dns.include_hosts=true
    [ -s "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid" ]
    hyperve network delete inct$$

    # Test that an explicit default MTU isn't raised by a larger external interface
    ip link add "inct$$ext" mtu 9000 type dummy
    hyperve network create inct$$ ipv4.address=none ipv6.address=none bridge.mtu=1500 bridge.external_interfaces="inct$$ext"
    [ "$(cat /sys/class/net/inct$$/mtu)" = "1500" ]
    hyperve network delete inct$$
    ip link delete "inct$$ext"

    # Standard bridge with random subnet and a bunch of options
    hyperve network create inct$$
    hyperve network set inct$$ dns.mode dynamic
    hyperve network set inct$$ dns.domain blah

    # Check "none" stops dnsmasq from advertising a domain or a search list.
    hyperve network set inct$$ dns.domain none
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    ! tr '\0' '\n' < "/proc/${dnsmasq_pid}/cmdline" | grep -xF -- "-s" || false
    hyperve network set inct$$ dns.domain blah dns.search none
    dnsmasq_pid="$(awk '/^pid/ {print $2}' "${HYPERVE_DIR}/networks/inct$$/dnsmasq.pid")"
    tr '\0' '\n' < "/proc/${dnsmasq_pid}/cmdline" | grep -xF -- "--dhcp-option-force=119"
    hyperve network unset inct$$ dns.search
    hyperve network set inct$$ ipv4.routing false
    hyperve network set inct$$ ipv6.routing false
    hyperve network set inct$$ ipv6.dhcp.stateful true
    hyperve network set inct$$ bridge.hwaddr 00:11:22:33:44:55
    [ "$(cat /sys/class/net/inct$$/address)" = "00:11:22:33:44:55" ]

    # validate unset and patch
    [ "$(hyperve network get inct$$ ipv6.dhcp.stateful)" = "true" ]
    hyperve network unset inct$$ ipv6.dhcp.stateful
    [ "$(hyperve network get inct$$ ipv6.dhcp.stateful)" = "" ]
    hyperve query -X PATCH -d "{\\\"config\\\": {\\\"ipv6.dhcp.stateful\\\": \\\"true\\\"}}" /1.0/networks/inct$$
    [ "$(hyperve network get inct$$ ipv6.dhcp.stateful)" = "true" ]

    # check ipv4.address and ipv6.address can be unset without triggering random subnet generation.
    hyperve network unset inct$$ ipv4.address
    ! hyperve network show inct$$ | grep ipv4.address || false
    hyperve network unset inct$$ ipv6.address
    ! hyperve network show inct$$ | grep ipv6.address || false

    # check ipv4.address and ipv6.address can be regenerated on update using "auto" value.
    hyperve network set inct$$ ipv4.address auto
    hyperve network show inct$$ | grep ipv4.address
    hyperve network set inct$$ ipv6.address auto
    hyperve network show inct$$ | grep ipv6.address

    # delete the network
    hyperve network delete inct$$

    # edit network description
    hyperve network create inct$$ --description "Test description"
    hyperve network list | grep -q 'Test description'
    hyperve network show inct$$ | grep -q 'description: Test description'
    hyperve network show inct$$ | sed 's/^description:.*/description: foo/' | hyperve network edit inct$$
    hyperve network list | grep -q 'foo'
    hyperve network show inct$$ | grep -q 'description: foo'
    hyperve network delete inct$$

    # rename network
    hyperve network create inct$$
    hyperve network rename inct$$ newnet$$
    hyperve network list | grep -qv inct$$ # the old name is gone
    hyperve network delete newnet$$

    # Unconfigured bridge
    hyperve network create inct$$ ipv4.address=none ipv6.address=none
    hyperve network delete inct$$

    # Configured bridge with static assignment
    hyperve network create inct$$ dns.domain=test dns.mode=managed ipv6.dhcp.stateful=true
    hyperve network attach inct$$ nettest eth0
    v4_addr="$(hyperve network get inct$$ ipv4.address | cut -d/ -f1)0"
    v6_addr="$(hyperve network get inct$$ ipv6.address | cut -d/ -f1)00"
    hyperve config device set nettest eth0 ipv4.address "${v4_addr}"
    hyperve config device set nettest eth0 ipv6.address "${v6_addr}"
    grep -q "${v4_addr}.*nettest" "${HYPERVE_DIR}/networks/inct$$/dnsmasq.hosts/nettest.eth0"
    grep -q "${v6_addr}.*nettest" "${HYPERVE_DIR}/networks/inct$$/dnsmasq.hosts/nettest.eth0"
    hyperve start nettest

    hyperve network list-leases inct$$ | grep STATIC | grep -q "${v4_addr}"
    hyperve network list-leases inct$$ | grep STATIC | grep -q "${v6_addr}"

    # Request DHCPv6 lease (if udhcpc6 is in busybox image).
    busyboxUdhcpc6=1
    if ! hyperve exec nettest -- busybox --list | grep udhcpc6; then
        busyboxUdhcpc6=0
    fi

    if [ "$busyboxUdhcpc6" = "1" ]; then
        hyperve exec nettest -- udhcpc6 -f -i eth0 -n -q -t5 2>&1 | grep 'IPv6 obtained'
    fi

    # Check IPAM information
    net_ipv4="$(hyperve network get inct$$ ipv4.address)"
    net_ipv6="$(hyperve network get inct$$ ipv6.address)"

    hyperve network list-allocations | grep -e "${net_ipv4}" -e "${net_ipv6}"
    hyperve network list-allocations | grep -e "/1.0/networks/inct$$" -e "/1.0/instances/nettest"
    hyperve network list-allocations | grep -e "${v4_addr}" -e "${v6_addr}"
    hyperve network list-allocations localhost: | grep -e "${net_ipv4}" -e "${net_ipv6}"
    hyperve network list-allocations localhost: | grep -e "/1.0/networks/inct$$" -e "/1.0/instances/nettest"
    hyperve network list-allocations localhost: | grep -e "${v4_addr}" -e "${v6_addr}"

    hyperve delete nettest -f
    hyperve network delete inct$$
}
