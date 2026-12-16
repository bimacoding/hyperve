test_container_devices_nic_routed() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ctName="nt$$"
    ipRand=$(shuf -i 0-9 -n 1)

    # These special values are needed to be enabled in kernel.
    # No need to enable IPv4 forwarding, as HyperVE will do this on the veth host_name interface automatically.
    sysctl net.ipv6.conf.all.forwarding=1
    sysctl net.ipv6.conf.all.proxy_ndp=1

    # Standard bridge.
    hyperve network create "${ctName}" \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=2001:db8::1/64
    sysctl net.ipv6.conf."${ctName}".proxy_ndp=1
    sysctl net.ipv6.conf."${ctName}".forwarding=1
    sysctl net.ipv4.conf."${ctName}".forwarding=1

    # Wait for IPv6 DAD to complete.
    wait_for_dad "${ctName}"

    # Create container connected to bridge (which will be used for neighbor probe testing).
    hyperve init testimage "${ctName}neigh"
    hyperve config device add "${ctName}neigh" eth0 nic network="${ctName}"
    hyperve start "${ctName}neigh"
    hyperve exec "${ctName}neigh" -- ip -4 addr add 192.0.2.254/24 dev eth0
    hyperve exec "${ctName}neigh" -- ip -4 route replace default via 192.0.2.1 dev eth0
    hyperve exec "${ctName}neigh" -- ip -6 addr add 2001:db8::FFFF/64 dev eth0
    hyperve exec "${ctName}neigh" -- ip -6 route replace default via 2001:db8::1 dev eth0

    # Wait for IPv6 DAD to complete.
    wait_for_dad "${ctName}neigh" eth0

    ping -c2 -W5 192.0.2.254
    ping6 -c2 -W5 "2001:db8::FFFF"

    # Create dummy vlan parent.
    # Use slash notation when setting sysctls on vlan interface (that has period in interface name).
    ip link add link "${ctName}" name "${ctName}.1234" type vlan id 1234
    sysctl net/ipv6/conf/"${ctName}.1234"/proxy_ndp=1
    sysctl net/ipv6/conf/"${ctName}.1234"/forwarding=1
    sysctl net/ipv4/conf/"${ctName}.1234"/forwarding=1

    # Add IP addresses to parent vlan interface (this is needed for automatic gateway detection in container).
    ip link set "${ctName}.1234" up
    ip addr add 192.0.3.254/32 dev "${ctName}.1234"
    ip addr add 2001:db8:2::1/128 dev "${ctName}.1234"

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    hyperve init testimage "${ctName}"

    # Check vlan option not allowed without parent option.
    ! hyperve config device add "${ctName}" eth0 nic \
        name=eth0 \
        nictype=routed \
        vlan=1234 || false

    # Check VLAN parent interface creation and teardown.
    hyperve config device add "${ctName}" eth0 nic \
        name=eth0 \
        nictype=routed \
        parent=${ctName} \
        vlan=1235
    hyperve start "${ctName}"
    stat "/sys/class/net/${ctName}.1235"
    hyperve stop -f "${ctName}"
    ! stat "/sys/class/net/${ctName}.1235" || false
    hyperve config device remove "${ctName}" eth0

    # Add routed NIC to instance.
    hyperve config device add "${ctName}" eth0 nic \
        name=eth0 \
        nictype=routed \
        parent=${ctName}

    # Check starting routed NIC with IPs in use on parent network is prevented.
    hyperve config device set "${ctName}" eth0 ipv4.address="192.0.2.254"
    ! hyperve start "${ctName}" || false
    hyperve config device set "${ctName}" eth0 ipv4.neighbor_probe=false
    hyperve start "${ctName}"
    hyperve stop "${ctName}" -f

    hyperve config device set "${ctName}" eth0 ipv4.address="" ipv6.address="2001:db8::FFFF"

    ! hyperve start "${ctName}" || false
    hyperve config device set "${ctName}" eth0 ipv6.neighbor_probe=false
    hyperve start "${ctName}"
    hyperve stop "${ctName}" -f
    hyperve config device unset "${ctName}" eth0 ipv4.neighbor_probe
    hyperve config device unset "${ctName}" eth0 ipv6.neighbor_probe

    # Check starting routed NIC with unused IPs.
    hyperve config device set "${ctName}" eth0 \
        ipv4.address="192.0.2.1${ipRand}" \
        ipv6.address="2001:db8::1${ipRand}" \
        ipv4.routes="192.0.3.0/24" \
        ipv6.routes="2001:db7::/64" \
        mtu=1600
    hyperve start "${ctName}"

    ctHost=$(hyperve config get "${ctName}" volatile.eth0.host_name)
    # Check profile routes are applied
    if ! ip -4 r list dev "${ctHost}" | grep "192.0.3.0/24"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${ctHost}" | grep "2001:db7::/64"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check IP is assigned and doesn't have a broadcast address set.
    hyperve exec "${ctName}" -- ip a | grep "inet 192.0.2.1${ipRand}/32 scope global eth0"

    # Check neighbor proxy entries added to parent interface.
    ip neigh show proxy dev "${ctName}" | grep "192.0.2.1${ipRand}"
    ip neigh show proxy dev "${ctName}" | grep "2001:db8::1${ipRand}"

    # Check custom MTU is applied.
    if ! hyperve exec "${ctName}" -- ip link show eth0 | grep "mtu 1600"; then
        echo "mtu invalid"
        false
    fi

    # Check MAC address is applied.
    ctMAC=$(hyperve config get "${ctName}" volatile.eth0.hwaddr)
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Check the host side uses the fixed MAC, the same on all hosts.
    grep -Fx "ee:ee:ee:ee:ee:ee" "/sys/class/net/${ctHost}/address"
    hyperve exec "${ctName}" -- ping -c1 -W5 169.254.0.1
    hyperve exec "${ctName}" -- ip neigh show 169.254.0.1 | grep -F "ee:ee:ee:ee:ee:ee"

    hyperve stop "${ctName}" --force

    # Check the instance can't use the host-side MAC, also when generated.
    ! hyperve config device set "${ctName}" eth0 hwaddr=ee:ee:ee:ee:ee:ee || false
    hyperve config set network.hwaddr_pattern=ee:ee:ee:ee:ee:ee
    hyperve init testimage "${ctName}mac"
    hyperve config device add "${ctName}mac" eth0 nic nictype=routed parent="${ctName}" ipv4.address="192.0.2.2${ipRand}" 2>&1 | grep -F "reserved for the host side"
    hyperve delete -f "${ctName}mac"
    hyperve config unset network.hwaddr_pattern

    # Check neighbor proxy entries removed from parent interface.
    ! ip neigh show proxy dev "${ctName}" | grep "192.0.2.1${ipRand}" || false
    ! ip neigh show proxy dev "${ctName}" | grep "2001:db8::1${ipRand}" || false

    # Check that MTU is inherited from parent device when not specified on device.
    ip link set "${ctName}" mtu 1605
    hyperve config device unset "${ctName}" eth0 mtu
    hyperve start "${ctName}"

    if ! hyperve exec "${ctName}" -- grep "1605" /sys/class/net/eth0/mtu; then
        echo "mtu not inherited from parent"
        false
    fi

    #Spin up another container with multiple IPv4 addresses (no IPv6 to check single family operation).
    hyperve init testimage "${ctName}2"
    hyperve config device add "${ctName}2" eth0 nic \
        name=eth0 \
        nictype=routed \
        parent=${ctName} \
        ipv4.address="192.0.2.2${ipRand}, 192.0.2.3${ipRand}"
    hyperve start "${ctName}2"
    hyperve exec "${ctName}2" -- ip -4 r | grep "169.254.0.1"
    ! hyperve exec "${ctName}2" -- ip -6 r | grep "fe80::1" || false
    hyperve stop -f "${ctName}2"

    # Check single IPv6 family auto default gateway works.
    hyperve config device unset "${ctName}2" eth0 ipv4.address
    hyperve config device set "${ctName}2" eth0 ipv6.address="2001:db8::2${ipRand}, 2001:db8::3${ipRand}"
    hyperve start "${ctName}2"
    ! hyperve exec "${ctName}2" -- ip r | grep "169.254.0.1" || false
    hyperve exec "${ctName}2" -- ip -6 r | grep "fe80::1"
    hyperve stop -f "${ctName}2"

    # Enable both IP families.
    hyperve config device set "${ctName}2" eth0 ipv4.address="192.0.2.2${ipRand}, 192.0.2.3${ipRand}"
    hyperve start "${ctName}2"

    # Wait for IPv6 DAD to complete.
    wait_for_dad "${ctName}" eth0
    wait_for_dad "${ctName}2" eth0

    # Check comms between containers.
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.1"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::1"

    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.1"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::1"

    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.2${ipRand}"
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.3${ipRand}"

    hyperve exec "${ctName}" -- ping6 -c3 -W5 "2001:db8::3${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::2${ipRand}"

    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.1${ipRand}"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::1${ipRand}"

    hyperve stop -f "${ctName}2"
    hyperve stop -f "${ctName}"

    # Check neighbor proxy entries are kept until the last instance using the address is stopped.
    hyperve config device set "${ctName}2" eth0 ipv4.address="192.0.2.1${ipRand}" ipv4.host_tables=100
    hyperve start "${ctName}"
    hyperve start "${ctName}2"
    hyperve stop -f "${ctName}2"
    ip neigh show proxy dev "${ctName}" | grep "192.0.2.1${ipRand}"
    hyperve stop -f "${ctName}"
    ! ip neigh show proxy dev "${ctName}" | grep "192.0.2.1${ipRand}" || false

    # Check routed on top of VLAN parent with custom routing tables.
    hyperve config device set "${ctName}" eth0 vlan 1234
    hyperve config device set "${ctName}" eth0 ipv4.host_table=100
    hyperve config device set "${ctName}" eth0 ipv6.host_table=101
    hyperve start "${ctName}"

    # Check VLAN interface created
    if ! grep "1" "/sys/class/net/${ctName}.1234/carrier"; then
        echo "vlan interface not created"
        false
    fi

    # Check static routes added to custom routing table
    ip -4 route show table 100 | grep "192.0.2.1${ipRand}"
    ip -6 route show table 101 | grep "2001:db8::1${ipRand}"

    # Undo settings
    hyperve stop -f "${ctName}"
    hyperve config device unset "${ctName}" eth0 vlan
    hyperve config device unset "${ctName}" eth0 ipv4.host_table
    hyperve config device unset "${ctName}" eth0 ipv6.host_table

    # Add VRF
    ip link add test_vrf type vrf table 120

    # Check nic interface not in the vrf
    ! ip link show master test_vrf | grep "veth"

    # Configure VRF on nic
    hyperve config device set "${ctName}" eth0 vrf="test_vrf"
    hyperve start "${ctName}"

    # Check nic interface is in the vrf
    ip link show master test_vrf | grep "veth"

    # Check routes are in the vrf
    ip -4 route show vrf test_vrf | grep "192.0.2.1${ipRand}"
    ip -6 route show vrf test_vrf | grep "2001:db8::1${ipRand}"

    # Check no routes in the main table
    ! ip -4 route show table main | grep "192.0.2.1${ipRand}"
    ! ip -6 route show table main | grep "2001:db8::1${ipRand}"

    # Delete test VRF
    ip link delete test_vrf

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

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    hyperve config device remove "${ctName}" eth0
    hyperve start "${ctName}"

    # Test attached and connected keys.
    hyperve config device add "${ctName}" eth0 nic network="${ctName}" name=eth0
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "up" ]
    hyperve config device set "${ctName}" eth0 connected=false
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "down" ]
    hyperve config device set "${ctName}" eth0 attached=false
    ! hyperve file pull "${ctName}/sys/class/net/eth0/operstate" - || false
    hyperve config device set "${ctName}" eth0 connected=true
    ! hyperve file pull "${ctName}/sys/class/net/eth0/operstate" - || false
    hyperve config device set "${ctName}" eth0 attached=true
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "up" ]
    hyperve config device set "${ctName}" eth0 connected=false
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "down" ]
    # Check that it survives a reboot.
    hyperve restart "${ctName}"
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "down" ]

    # Test address assignment from a managed routed network.
    hyperve network create "${ctName}r" --type=routed ipv4.subnets=198.51.100.0/30 ipv6.subnets=2001:db8:5::/64
    hyperve init testimage "${ctName}a"
    hyperve config device add "${ctName}a" eth0 nic network="${ctName}r" name=eth0
    hyperve copy "${ctName}a" "${ctName}b"
    hyperve copy "${ctName}a" "${ctName}c"
    hyperve start "${ctName}a"
    [ "$(hyperve config get "${ctName}a" volatile.eth0.ipv4.address)" = "198.51.100.1" ]
    [ "$(hyperve config get "${ctName}a" volatile.eth0.ipv6.address)" = "2001:db8:5::1" ]
    hyperve exec "${ctName}a" -- ip -4 addr show eth0 | grep -F "198.51.100.1/32"
    wait_for_dad "${ctName}a" eth0
    ping -c2 -W5 198.51.100.1
    ping6 -c2 -W5 2001:db8:5::1

    # Test the next free address is used and running out of addresses.
    hyperve start "${ctName}b"
    [ "$(hyperve config get "${ctName}b" volatile.eth0.ipv4.address)" = "198.51.100.2" ]
    [ "$(hyperve config get "${ctName}b" volatile.eth0.ipv6.address)" = "2001:db8:5::2" ]
    ! hyperve start "${ctName}c" || false

    # Test the address is kept on restart and released with the instance.
    hyperve restart -f "${ctName}a"
    [ "$(hyperve config get "${ctName}a" volatile.eth0.ipv4.address)" = "198.51.100.1" ]
    [ "$(hyperve config get "${ctName}a" volatile.eth0.ipv6.address)" = "2001:db8:5::1" ]
    hyperve delete -f "${ctName}a"
    hyperve start "${ctName}c"
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv4.address)" = "198.51.100.1" ]
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv6.address)" = "2001:db8:5::1" ]

    # Test copies get new addresses.
    hyperve stop -f "${ctName}c"
    hyperve copy "${ctName}c" "${ctName}d"
    [ -z "$(hyperve config get "${ctName}d" volatile.eth0.ipv4.address)" ]
    hyperve delete "${ctName}d"

    # Test a configured address replaces the assigned one.
    hyperve stop -f "${ctName}b"
    hyperve config device set "${ctName}b" eth0 ipv6.address=2001:db8:5::99
    hyperve start "${ctName}b"
    [ -z "$(hyperve config get "${ctName}b" volatile.eth0.ipv6.address)" ]
    [ "$(hyperve config get "${ctName}b" volatile.eth0.ipv4.address)" = "198.51.100.2" ]
    hyperve exec "${ctName}b" -- ip -6 addr show eth0 | grep -F "2001:db8:5::99/128"

    # Test a new address is assigned when the subnets no longer contain the assigned one.
    hyperve network set "${ctName}r" ipv4.subnets=203.0.113.0/30
    hyperve start "${ctName}c"
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv4.address)" = "203.0.113.1" ]
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv6.address)" = "2001:db8:5::1" ]
    hyperve exec "${ctName}c" -- ip -4 addr show eth0 | grep -F "203.0.113.1/32"

    # Test addresses can't be used twice and the network's routing keys can't be overridden.
    hyperve init testimage "${ctName}e"
    hyperve config device add "${ctName}e" eth0 nic network="${ctName}r" name=eth0 ipv4.address=203.0.113.1
    ! hyperve start "${ctName}e" || false
    ! hyperve config device set "${ctName}e" eth0 ipv4.routes=192.0.2.0/24 || false
    ! hyperve config device set "${ctName}e" eth0 ipv4.host_address=192.0.2.1 || false
    ! hyperve config device set "${ctName}e" eth0 ipv4.address=203.0.113.1,203.0.113.2 || false
    ! hyperve config device set "${ctName}e" eth0 ipv6.address=2001:db8:5:0::77 || false

    # Test an assigned address is kept when another NIC configured it.
    hyperve restart -f "${ctName}c"
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv4.address)" = "203.0.113.1" ]
    [ "$(hyperve config get "${ctName}c" volatile.eth0.ipv6.address)" = "2001:db8:5::1" ]
    ! hyperve start "${ctName}e" || false
    hyperve config device set "${ctName}e" eth0 ipv4.address=203.0.113.2
    hyperve start "${ctName}e"

    # Test addresses of unmanaged routed NICs aren't assigned.
    hyperve network set "${ctName}r" ipv4.subnets=203.0.113.0/24
    hyperve init testimage "${ctName}f"
    hyperve config device add "${ctName}f" eth0 nic nictype=routed name=eth0 ipv4.address=203.0.113.3
    hyperve init testimage "${ctName}g"
    hyperve config device add "${ctName}g" eth0 nic network="${ctName}r" name=eth0
    hyperve start "${ctName}g"
    [ "$(hyperve config get "${ctName}g" volatile.eth0.ipv4.address)" = "203.0.113.4" ]

    # Test only one NIC per instance can use the automatic gateways.
    ! hyperve config device add "${ctName}g" eth1 nic network="${ctName}r" name=eth1 || false
    hyperve config device add "${ctName}g" eth1 nic network="${ctName}r" name=eth1 ipv4.gateway=none ipv6.gateway=none

    # Test NICs from a shared profile get their own addresses.
    hyperve profile create "${ctName}p"
    hyperve profile device add "${ctName}p" eth0 nic network="${ctName}r" name=eth0
    hyperve init testimage "${ctName}h" --profile default --profile "${ctName}p"
    hyperve init testimage "${ctName}i" --profile default --profile "${ctName}p"
    hyperve start "${ctName}h" "${ctName}i"
    [ -n "$(hyperve config get "${ctName}h" volatile.eth0.ipv4.address)" ]
    [ "$(hyperve config get "${ctName}h" volatile.eth0.ipv4.address)" != "$(hyperve config get "${ctName}i" volatile.eth0.ipv4.address)" ]
    [ "$(hyperve config get "${ctName}h" volatile.eth0.ipv6.address)" != "$(hyperve config get "${ctName}i" volatile.eth0.ipv6.address)" ]

    # Test an assigned address restored from a snapshot is replaced when another NIC got it.
    hyperve init testimage "${ctName}j"
    hyperve config device add "${ctName}j" eth0 nic network="${ctName}r" name=eth0
    hyperve start "${ctName}j"
    heldV4="$(hyperve config get "${ctName}j" volatile.eth0.ipv4.address)"
    hyperve snapshot create "${ctName}j" snap0
    hyperve stop -f "${ctName}j"
    hyperve config device set "${ctName}j" eth0 ipv4.address=203.0.113.200
    hyperve start "${ctName}j"
    hyperve init testimage "${ctName}k"
    hyperve config device add "${ctName}k" eth0 nic network="${ctName}r" name=eth0
    hyperve start "${ctName}k"
    [ "$(hyperve config get "${ctName}k" volatile.eth0.ipv4.address)" = "${heldV4}" ]
    hyperve stop -f "${ctName}j"
    hyperve snapshot restore "${ctName}j" snap0
    hyperve start "${ctName}j"
    [ -n "$(hyperve config get "${ctName}j" volatile.eth0.ipv4.address)" ]
    [ "$(hyperve config get "${ctName}j" volatile.eth0.ipv4.address)" != "${heldV4}" ]
    [ "$(hyperve config get "${ctName}k" volatile.eth0.ipv4.address)" = "${heldV4}" ]

    # Test an address set by hand is replaced when another NIC holds it.
    hyperve stop -f "${ctName}j"
    hyperve config set "${ctName}j" volatile.eth0.ipv4.address="${heldV4}"
    hyperve start "${ctName}j"
    [ "$(hyperve config get "${ctName}j" volatile.eth0.ipv4.address)" != "${heldV4}" ]

    hyperve delete -f "${ctName}b" "${ctName}c" "${ctName}e" "${ctName}f" "${ctName}g" "${ctName}h" "${ctName}i" "${ctName}j" "${ctName}k"
    hyperve profile delete "${ctName}p"
    hyperve network delete "${ctName}r"

    # Test addresses configured on the host aren't assigned.
    hyperve network create "${ctName}r" --type=routed ipv4.subnets=198.51.100.0/29
    ip addr add 198.51.100.1/32 dev lo
    hyperve init testimage "${ctName}a"
    hyperve config device add "${ctName}a" eth0 nic network="${ctName}r" name=eth0
    hyperve start "${ctName}a"
    [ "$(hyperve config get "${ctName}a" volatile.eth0.ipv4.address)" = "198.51.100.2" ]
    ip addr del 198.51.100.1/32 dev lo

    # Test the state of a network without a parent can be queried.
    hyperve network info "${ctName}r"

    # Test the VRF can't be changed while a running instance uses the network.
    ! hyperve network set "${ctName}r" vrf="${ctName}v" || false
    hyperve delete -f "${ctName}a"
    hyperve network set "${ctName}r" vrf="${ctName}v"
    hyperve network delete "${ctName}r"

    # Test routed network validation.
    ! hyperve network create "${ctName}r" --type=routed ipv4.subnets=203.0.113.1/24 || false
    ! hyperve network create "${ctName}r" --type=routed ipv4.host_table=100 || false
    ! hyperve network create "${ctName}r" --type=routed vlan=10 || false

    # Test renaming and deleting the network also handles its AppArmor profile.
    hyperve network create "${ctName}r" --type=routed
    profiles="${HYPERVE_DIR}/security/apparmor/profiles"
    if [ -e "${profiles}/hyperve_dnsmasq-${ctName}r" ]; then
        hyperve network rename "${ctName}r" "${ctName}s"
        [ ! -e "${profiles}/hyperve_dnsmasq-${ctName}r" ]
        [ -e "${profiles}/hyperve_dnsmasq-${ctName}s" ]
        hyperve network delete "${ctName}s"
        [ ! -e "${profiles}/hyperve_dnsmasq-${ctName}s" ]
    else
        hyperve network delete "${ctName}r"
    fi

    # Cleanup routed checks
    hyperve delete "${ctName}" -f
    hyperve delete "${ctName}2" -f
    hyperve delete "${ctName}neigh" -f
    ip link delete "${ctName}.1234"
    hyperve network show "${ctName}"
    hyperve network delete "${ctName}"
}
