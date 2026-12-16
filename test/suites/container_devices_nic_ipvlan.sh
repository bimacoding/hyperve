test_container_devices_nic_ipvlan() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    if ! hyperve info | grep 'network_ipvlan: "true"'; then
        echo "==> SKIP: No IPVLAN support"
        return
    fi

    ctName="nt$$"
    ipRand=$(shuf -i 0-9 -n 1)

    # Test ipvlan support to offline container (hot plugging not supported).
    ip link add "${ctName}" type dummy

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    # Check that starting IPVLAN container.
    sysctl net.ipv6.conf."${ctName}".proxy_ndp=1
    sysctl net.ipv6.conf."${ctName}".forwarding=1
    sysctl net.ipv4.conf."${ctName}".forwarding=1
    hyperve init testimage "${ctName}"
    hyperve config device add "${ctName}" eth0 nic \
        nictype=ipvlan \
        parent=${ctName} \
        ipv4.address="192.0.2.1${ipRand}" \
        ipv6.address="2001:db8::1${ipRand}" \
        ipv4.gateway=auto \
        ipv6.gateway=auto \
        mtu=1400
    hyperve start "${ctName}"

    # Check custom MTU is applied.
    if ! hyperve exec "${ctName}" -- ip link show eth0 | grep "mtu 1400"; then
        echo "mtu invalid"
        false
    fi

    hyperve stop "${ctName}" --force

    # Check that MTU is inherited from parent device when not specified on device.
    ip link set "${ctName}" mtu 1405
    hyperve config device unset "${ctName}" eth0 mtu
    hyperve start "${ctName}"
    if ! hyperve exec "${ctName}" -- grep "1405" /sys/class/net/eth0/mtu; then
        echo "mtu not inherited from parent"
        false
    fi

    #Spin up another container with multiple IPs.
    hyperve init testimage "${ctName}2"
    hyperve config device add "${ctName}2" eth0 nic \
        nictype=ipvlan \
        parent=${ctName} \
        ipv4.address="192.0.2.2${ipRand}, 192.0.2.3${ipRand}" \
        ipv6.address="2001:db8::2${ipRand}, 2001:db8::3${ipRand}"
    hyperve start "${ctName}2"

    # Check comms between containers.
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.2${ipRand}"
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.3${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::2${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::3${ipRand}"
    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.1${ipRand}"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::1${ipRand}"
    hyperve stop -f "${ctName}2"

    # Check IPVLAN on top of VLAN parent with custom routing tables.
    hyperve stop -f "${ctName}"
    hyperve config device set "${ctName}" eth0 vlan 1234
    hyperve config device set "${ctName}" eth0 ipv4.host_table=100
    hyperve config device set "${ctName}" eth0 ipv6.host_table=101

    # Check gateway settings don't accept IPs in default l3s mode.
    ! hyperve config device set "${ctName}" eth0 ipv4.gateway=192.0.2.254
    ! hyperve config device set "${ctName}" eth0 ipv6.gateway=2001:db8::FFFF

    hyperve start "${ctName}"

    # Check VLAN interface created
    if ! grep "1" "/sys/class/net/${ctName}.1234/carrier"; then
        echo "vlan interface not created"
        false
    fi

    # Check static routes added to custom routing table
    ip -4 route show table 100 | grep "192.0.2.1${ipRand}"
    ip -6 route show table 101 | grep "2001:db8::1${ipRand}"

    # Check volatile cleanup on stop.
    hyperve stop -f "${ctName}"
    if hyperve config show "${ctName}" | grep volatile.eth0 | grep -v volatile.eth0.hwaddr | grep -v volatile.eth0.name; then
        echo "unexpected volatile key remains"
        false
    fi

    # Check parent device is still up.
    if ! grep "1" "/sys/class/net/${ctName}/carrier"; then
        echo "parent is down"
        false
    fi

    # Check static routes are removed from custom routing table
    ! ip -4 route show table 100 | grep "192.0.2.1${ipRand}"
    ! ip -6 route show table 101 | grep "2001:db8::1${ipRand}"

    # Check ipvlan l2 mode with mixture of singular and CIDR IPs, and gateway IPs.
    hyperve config device remove "${ctName}" eth0
    hyperve config device add "${ctName}" eth0 nic \
        nictype=ipvlan \
        mode=l2 \
        parent=${ctName} \
        ipv4.address="192.0.2.1${ipRand},192.0.2.2${ipRand}/32" \
        ipv6.address="2001:db8::1${ipRand},2001:db8::2${ipRand}/128" \
        ipv4.gateway=192.0.2.254 \
        ipv6.gateway=2001:db8::FFFF \
        mtu=1400
    hyperve start "${ctName}"

    hyperve config device remove "${ctName}2" eth0
    hyperve config device add "${ctName}2" eth0 nic \
        nictype=ipvlan \
        parent=${ctName} \
        ipv4.address="192.0.2.3${ipRand}" \
        ipv6.address="2001:db8::3${ipRand}" \
        mtu=1400
    hyperve start "${ctName}2"

    # Add an internally configured address (only possible in l2 mode).
    hyperve exec "${ctName}2" -- ip -4 addr add "192.0.2.4${ipRand}/32" dev eth0
    hyperve exec "${ctName}2" -- ip -6 addr add "2001:db8::4${ipRand}/128" dev eth0
    wait_for_dad "${ctName}2" eth0

    # Check comms between containers.
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.3${ipRand}"
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.4${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::3${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::4${ipRand}"
    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.1${ipRand}"
    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.2${ipRand}"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::1${ipRand}"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::2${ipRand}"

    hyperve stop -f "${ctName}"
    hyperve stop -f "${ctName}2"

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    # Cleanup ipvlan checks
    hyperve delete "${ctName}" -f
    hyperve delete "${ctName}2" -f
    ip link delete "${ctName}" type dummy
}
