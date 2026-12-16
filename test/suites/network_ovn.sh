network_ovn_supported() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return 1
    fi

    if ! command -v ovn-nbctl > /dev/null 2>&1 || ! command -v ovs-vsctl > /dev/null 2>&1; then
        echo "==> SKIP: OVN tools not available"
        export TEST_UNMET_REQUIREMENT="OVN tools not available"
        return 1
    fi

    if ! ovn-nbctl --timeout=10 show > /dev/null 2>&1; then
        echo "==> SKIP: OVN northbound database not available"
        export TEST_UNMET_REQUIREMENT="OVN northbound database not available"
        return 1
    fi

    return 0
}

network_ovn_wait_ping() {
    # OVN can take tens of seconds to program new ACL flows and the first blocked
    # packet of a flow is committed to conntrack as blocked, so retry with fresh flows.
    for _ in 1 2 3 4 5 6; do
        if hyperve exec "$@"; then
            return 0
        fi

        sleep 2
    done

    return 1
}

network_ovn_wait_no_ping() {
    # Retry until the flows blocking the traffic have been programmed.
    for _ in 1 2 3 4 5 6; do
        if ! hyperve exec "$@"; then
            return 0
        fi

        sleep 2
    done

    return 1
}

test_network_ovn_basic() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network without specifying uplink parent network (check default selection works).
    hyperve network create ovn-virtual-network --type=ovn
    sleep 2
    hyperve network list | grep ovn-virtual-network

    echo "==> Check the network is still listed when OVN can't be reached"
    ovnRemote="$(ovs-vsctl get open_vswitch . external_ids:ovn-remote)"
    ovs-vsctl remove open_vswitch . external_ids ovn-remote
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true
    hyperve network list -f csv -c ns | grep -xF "ovn-virtual-network,UNAVAILABLE"
    hyperve network show ovn-virtual-network | grep -xF "status: Unavailable"
    ! hyperve network info ovn-virtual-network || false
    ovs-vsctl set open_vswitch . external_ids:ovn-remote="${ovnRemote}"
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true
    hyperve network list -f csv -c ns | grep -xF "ovn-virtual-network,CREATED"

    echo "==> Check we can get the network state (MAC address and MTU are reported in network info)"
    hyperve network info ovn-virtual-network | grep -P 'MAC address: [0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}'
    hyperve network info ovn-virtual-network | grep -P 'MTU: \d+'
    hyperve network info ovn-virtual-network | grep -P "Chassis: $(hostname)"

    echo "==> Check host connectivity to linuxcontainers.org"
    hostHasIPv4Internet=0
    hostHasIPv6Internet=0
    if ping -c1 -4 -w5 linuxcontainers.org; then
        hostHasIPv4Internet=1
    fi

    if ping -c1 -6 -w5 linuxcontainers.org; then
        hostHasIPv6Internet=1
    fi

    echo "==> Launching a test container on hypervebr0"
    hyperve init "${instanceImage}" u1 -s "${poolName}"
    hyperve config device add u1 eth0 nic network=hypervebr0 name=eth0
    hyperve start u1

    echo "==> Launching a first test container on ovn-virtual-network"
    hyperve init "${instanceImage}" u2 -s "${poolName}"
    hyperve config device add u2 eth0 nic network=ovn-virtual-network name=eth0
    hyperve start u2

    echo "==> Launching a second test container on ovn-virtual-network"
    hyperve init "${instanceImage}" u3 -s "${poolName}"
    hyperve config device add u3 eth0 nic network=ovn-virtual-network name=eth0
    hyperve start u3

    echo "==> Wait for addresses"
    sleep 10
    hyperve list

    echo "==> Testing connectivity"
    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    U1_IPV6="$(hyperve list u1 -c6 --format=csv | cut -d' ' -f1)"
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"
    U3_IPV4="$(hyperve list u3 -c4 --format=csv | cut -d' ' -f1)"
    U3_IPV6="$(hyperve list u3 -c6 --format=csv | cut -d' ' -f1)"

    echo "==> hypervebr0 to internet"
    if [ "${hostHasIPv4Internet}" = "1" ]; then
        hyperve exec u1 -- ping -c1 -4 -w5 linuxcontainers.org
    fi

    if [ "${hostHasIPv6Internet}" = "1" ]; then
        hyperve exec u1 -- ping -c1 -6 -w5 linuxcontainers.org
    fi

    echo "==> hypervebr0 to OVN gateway"
    hyperve exec u1 -- ping -c1 -4 -w5 10.10.10.200
    hyperve exec u1 -- ping -c1 -6 -w5 fd42:4242:4242:1010::200

    echo "==> OVN to OVN"
    hyperve exec u2 -- ping -c1 -4 -w5 "${U3_IPV4}"
    hyperve exec u2 -- ping -c1 -6 -w5 "${U3_IPV6}"

    echo "==> OVN to hypervebr0 instance"
    hyperve exec u3 -- ping -c1 -4 -w5 "${U1_IPV4}"
    hyperve exec u3 -- ping -c1 -6 -w5 "${U1_IPV6}"

    echo "==> DNS resolution on OVN"
    hyperve exec u3 -- ping -c1 -4 -w5 u2.hyperve
    hyperve exec u3 -- ping -c1 -6 -w5 u2.hyperve

    echo "==> OVN to hypervebr0 gateway"
    hyperve exec u2 -- ping -c1 -w5 10.10.10.1
    hyperve exec u2 -- ping -c1 -w5 fd42:4242:4242:1010::1

    echo "==> OVN to internet"
    if [ "${hostHasIPv4Internet}" = "1" ]; then
        hyperve exec u2 -- ping -c1 -4 -w5 linuxcontainers.org
    fi

    if [ "${hostHasIPv6Internet}" = "1" ]; then
        hyperve exec u2 -- ping -c1 -6 -w5 linuxcontainers.org
    fi

    echo "==> Testing port security filtering"
    U3_MAC="$(hyperve config get u3 volatile.eth0.hwaddr)"
    SPOOF_IPV4="$(hyperve network get ovn-virtual-network ipv4.address | cut -d/ -f1 | sed 's/\.1$/.250/')"
    SPOOF_IPV6="$(hyperve network get ovn-virtual-network ipv6.address | cut -d/ -f1 | sed 's/1$/250/')"

    # Spoofed addresses work without filtering.
    hyperve exec u3 -- ip -4 addr add "${SPOOF_IPV4}/24" dev eth0
    hyperve exec u3 -- ip -6 addr add "${SPOOF_IPV6}/64" dev eth0 nodad
    network_ovn_wait_ping u3 -- ping -c1 -4 -w5 -I "${SPOOF_IPV4}" "${U2_IPV4}"
    network_ovn_wait_ping u3 -- ping -c1 -6 -w5 -I "${SPOOF_IPV6}" "${U2_IPV6}"

    # Filtering is mutually exclusive with promiscuous mode.
    ! hyperve config device set u3 eth0 security.mac_filtering=true security.promiscuous=true || false

    # MAC filtering alone only pins the MAC address.
    hyperve config device set u3 eth0 security.mac_filtering=true
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "${U3_MAC}"

    # Filtering a single family leaves the other one unrestricted.
    hyperve config device set u3 eth0 security.mac_filtering=false security.ipv4_filtering=true
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "${U3_MAC} ${U3_IPV4} ::/0"
    hyperve config device set u3 eth0 security.ipv4_filtering=false security.ipv6_filtering=true
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "${U3_MAC} 0.0.0.0/0 ${U3_IPV6}"

    # Filtering both families pins the dynamically allocated addresses.
    hyperve config device set u3 eth0 security.ipv4_filtering=true security.ipv6_filtering=true
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "${U3_MAC} ${U3_IPV4} ${U3_IPV6}"

    # Legitimate traffic still works and spoofed addresses are dropped (the source is pinned as Linux prefers newer addresses).
    network_ovn_wait_ping u3 -- ping -c1 -4 -w5 -I "${U3_IPV4}" "${U2_IPV4}"
    network_ovn_wait_ping u3 -- ping -c1 -6 -w5 -I "${U3_IPV6}" "${U2_IPV6}"
    network_ovn_wait_no_ping u3 -- ping -c1 -4 -w5 -I "${SPOOF_IPV4}" "${U2_IPV4}"
    network_ovn_wait_no_ping u3 -- ping -c1 -6 -w5 -I "${SPOOF_IPV6}" "${U2_IPV6}"
    hyperve exec u3 -- ip -4 addr del "${SPOOF_IPV4}/24" dev eth0
    hyperve exec u3 -- ip -6 addr del "${SPOOF_IPV6}/64" dev eth0

    # Static routes are added to the allowed addresses.
    hyperve config device set u3 eth0 ipv4.routes=192.0.2.0/24 ipv6.routes=2001:db8::/64
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "${U3_MAC} ${U3_IPV4} 192.0.2.0/24 ${U3_IPV6} 2001:db8::/64"
    hyperve config device unset u3 eth0 ipv4.routes
    hyperve config device unset u3 eth0 ipv6.routes

    # Disabling filtering clears the port security.
    hyperve config device set u3 eth0 security.ipv4_filtering=false security.ipv6_filtering=false
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -cF "${U3_MAC}" | grep -xF 0

    # Filtering without any address blocks all IP traffic rather than falling back to MAC filtering.
    hyperve init "${instanceImage}" u4 -s "${poolName}"
    hyperve config device add u4 eth0 nic network=ovn-virtual-network name=eth0 ipv4.address=none ipv6.address=none security.ipv4_filtering=true security.ipv6_filtering=true
    hyperve start u4
    ovn-nbctl --bare --format=csv --column=port_security find logical_switch_port | grep -xF "$(hyperve config get u4 volatile.eth0.hwaddr) 0.0.0.0"
    hyperve delete -f u4

    # A second record of the same instance, as made by near-live migration, leaves its port alone.
    U3_PORT="$(ovn-nbctl --bare --column=name list logical_switch_port | grep -F "$(hyperve config get u3 volatile.uuid)-eth0")"
    hyperve export u3 "${TEST_DIR}/u3.tar.gz"
    hyperve import "${TEST_DIR}/u3.tar.gz" u3-copy --copy
    # Imports refuse a used volatile.uuid, so share it the way the near-live temp copy does.
    hyperve admin sql global "UPDATE instances_config SET value = '$(hyperve config get u3 volatile.uuid)' WHERE key = 'volatile.uuid' AND instance_id = (SELECT id FROM instances WHERE name = 'u3-copy')"
    rm "${TEST_DIR}/u3.tar.gz"
    ovn-nbctl get logical_switch_port "${U3_PORT}" enabled | grep -xF true
    hyperve delete u3-copy
    ovn-nbctl get logical_switch_port "${U3_PORT}" enabled | grep -xF true
    network_ovn_wait_ping u3 -- ping -c1 -4 -w5 "${U2_IPV4}"

    # Check sticky DHCPv4 allocations, so that when deleting an instance with a lower dynamic IP that restarting a
    # later instance doesn't cause it to be allocated the (now available) lower IP and instead it should keep the
    # IP it was already allocated. Also check that the newly launched instance that replaces the deleted one claims
    # the lower available IP that the deleted instance was using.
    echo "===> Testing sticky DHCPv4"
    U2_IPV4_OLD=${U2_IPV4}
    U3_IPV4_OLD=${U3_IPV4}

    hyperve delete -f u2
    hyperve restart -f u3
    hyperve init "${instanceImage}" u2 -s "${poolName}"
    hyperve config device add u2 eth0 nic network=ovn-virtual-network name=eth0
    hyperve start u2

    echo "==> Wait for new addresses"
    sleep 10
    hyperve list

    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"
    U3_IPV4="$(hyperve list u3 -c4 --format=csv | cut -d' ' -f1)"
    U3_IPV6="$(hyperve list u3 -c6 --format=csv | cut -d' ' -f1)"

    [ "${U2_IPV4_OLD}" = "${U2_IPV4}" ]
    [ "${U3_IPV4_OLD}" = "${U3_IPV4}" ]

    echo "===> Testing project restrictions"
    hyperve project create testovn -c features.networks=true -c features.images=false -c restricted=true
    hyperve profile device add default root disk path=/ pool="${poolName}" --project testovn

    # Test we cannot create network in restricted project with no defined uplinks.
    ! hyperve network create ovn-virtual-network --project testovn || false

    # Test we can create network with a single restricted uplink network defined without specifying it (or type).
    hyperve project set testovn restricted.networks.uplinks=hypervebr0
    hyperve network create ovn-virtual-network --project testovn
    hyperve network delete ovn-virtual-network --project testovn

    # Test we have to specify uplink network if multiple are allowed.
    hyperve network create hypervebr1 --project default ipv4.address=10.10.11.1/24 ipv4.dhcp.ranges=10.10.11.2-10.10.11.199 ipv4.ovn.ranges=10.10.11.200-10.10.11.254 ipv6.address=none
    hyperve project set testovn restricted.networks.uplinks=hypervebr0,hypervebr1
    ! hyperve network create ovn-virtual-network --project testovn || false
    hyperve network create ovn-virtual-network network=hypervebr0 --project testovn
    hyperve network delete ovn-virtual-network --project testovn

    # Test the uplink's OVN bridge mapping is removed on deletion while other mappings remain.
    hyperve network create ovn-virtual-network network=hypervebr1 --project testovn
    ovs-vsctl get open_vswitch . external_ids:ovn-bridge-mappings | grep -q "hypervebr1:"
    hyperve network delete ovn-virtual-network --project testovn
    ! ovs-vsctl get open_vswitch . external_ids:ovn-bridge-mappings | grep -q "hypervebr1:" || false
    ovs-vsctl get open_vswitch . external_ids:ovn-bridge-mappings | grep -q "hypervebr0:"
    hyperve network delete hypervebr1 --project default

    # Test networks shared from the default project through restricted.networks.access.
    hyperve network create hypervebr-shared --project default
    hyperve project set testovn restricted.networks.access=hypervebr-shared

    # Shared network is visible in the project.
    hyperve network list --project testovn | grep -F hypervebr-shared
    hyperve network show hypervebr-shared --project testovn

    # Shared network name is reserved in the project.
    ! hyperve network create hypervebr-shared --project testovn || false

    # Shared network can't be modified or deleted from the project.
    ! hyperve network set hypervebr-shared user.foo=bar --project testovn || false
    ! hyperve network delete hypervebr-shared --project testovn || false

    # Shared network can be used by instances in the project.
    hyperve init "${instanceImage}" u-shared --project testovn -s "${poolName}"
    hyperve config device add u-shared eth0 nic network=hypervebr-shared name=eth0 --project testovn

    # Usage from the sharing project is visible and blocks deletion.
    hyperve network show hypervebr-shared --project default | grep -F "/1.0/instances/u-shared?project=testovn"
    ! hyperve network delete hypervebr-shared --project default || false

    hyperve delete -f u-shared --project testovn

    # Names of project networks can't be added to restricted.networks.access.
    hyperve network create ovn-virtual-network network=hypervebr0 --project testovn
    ! hyperve project set testovn restricted.networks.access=hypervebr-shared,ovn-virtual-network || false
    hyperve network delete ovn-virtual-network --project testovn

    hyperve project unset testovn restricted.networks.access
    hyperve network delete hypervebr-shared --project default

    # Deleting a network removes the VLAN interface created from the extended external interface syntax.
    ip link add dummy0 type dummy
    hyperve network create ovn-ext --type=ovn network=none bridge.external_interfaces=ovnvlan222/dummy0/222 ipv4.address=10.222.222.1/24 ipv4.nat=false ipv6.address=none
    ip link show ovnvlan222
    hyperve network delete ovn-ext
    ! ip link show ovnvlan222 || false

    # Test physical uplink with external IPs.
    hyperve network create dummy --type=physical --project default \
        parent=dummy0 \
        ipv4.gateway=192.0.2.1/24 \
        ipv6.gateway=2001:db8:1:1::1/64 \
        ipv4.ovn.ranges=192.0.2.10-192.0.2.19 \
        ipv4.routes=198.51.100.0/24 \
        ipv6.routes=2001:db8:1:2::/64 \
        dns.nameservers=192.0.2.53

    # Test using external subnets using physical uplink.
    hyperve project set testovn restricted.networks.uplinks=dummy
    hyperve network create ovn-virtual-network --type=ovn --project testovn network=dummy \
        ipv4.address=198.51.100.1/24 \
        ipv6.address=2001:db8:1:2::1/64 \
        ipv4.nat=false \
        ipv6.nat=false

    # Check network external subnet overlap is prevented.
    ! hyperve network create ovn-virtual-network2 --type=ovn --project default network=dummy \
        ipv4.address=198.51.100.1/26 \
        ipv4.nat=false || false

    # Check uplink dns.nameservers changes are applied to dependent OVN networks.
    ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=198.51.100.0/24 | grep -F "dns_server={192.0.2.53}"
    hyperve network set dummy dns.nameservers=192.0.2.54 --project default
    ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=198.51.100.0/24 | grep -F "dns_server={192.0.2.54}"
    hyperve network set dummy dns.nameservers=192.0.2.53 --project default

    # Check network external subnet overlap check relaxation when uplink has anycast routed ingress mode enabled.
    hyperve network set dummy ovn.ingress_mode=routed ipv4.routes.anycast=true ipv6.routes.anycast=true --project default

    hyperve network create ovn-virtual-network2 --type=ovn --project default network=dummy \
        ipv4.address=198.51.100.1/26 \
        ipv4.nat=false

    hyperve network delete ovn-virtual-network2 --project default
    hyperve network unset dummy ovn.ingress_mode --project default
    hyperve network unset dummy ipv4.routes.anycast --project default
    hyperve network unset dummy ipv6.routes.anycast --project default

    hyperve init "${instanceImage}" u1 --project testovn -s "${poolName}"
    hyperve config device add u1 eth0 nic network=ovn-virtual-network name=eth0 --project testovn

    hyperve start u1 --project testovn

    # Test external IPs allocated and published using ARP proxy.
    sleep 5
    U1_EXT_IPV4="$(hyperve list u1 --project testovn -c4 --format=csv | cut -d' ' -f1)"
    U1_EXT_IPV6="$(hyperve list u1 --project testovn -c6 --format=csv | cut -d' ' -f1)"
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "${U1_EXT_IPV4}/32"
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "${U1_EXT_IPV6}/128"
    hyperve stop -f u1 --project testovn

    # Check ARP proxy entries got cleaned up.
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Test external IPs routed to OVN NIC.
    hyperve network set ovn-virtual-network --project testovn \
        ipv4.address=auto \
        ipv6.address=auto \
        ipv4.nat=true \
        ipv6.nat=true

    # Record NAT rules count before u1 started again.
    natRulesBefore=$(ovn-nbctl --bare --format=csv --column=external_ip,logical_ip,type find nat | wc -l)

    # Check external routes are not too big (when using l2proxy uplink ingress mode).
    ! hyperve config device set u1 eth0 ipv4.routes.external=198.51.100.0/24 --project testovn || false
    ! hyperve config device set u1 eth0 ipv6.routes.external=2001:db8:1:2::/64 --project testovn || false

    # Check external routes are ensured to be within uplink's external routes.
    ! hyperve config device set u1 eth0 ipv4.routes.external=203.0.113.0/26 --project testovn || false
    ! hyperve config device set u1 eth0 ipv6.routes.external=2001:db8:2:2::/122  --project testovn || false
    hyperve config device set u1 eth0 ipv4.routes.external=198.51.100.0/26 --project testovn
    hyperve config device set u1 eth0 ipv6.routes.external=2001:db8:1:2::/122 --project testovn

    # Check NIC external route overlap detection.
    hyperve init "${instanceImage}" u2 --project testovn -s "${poolName}"
    hyperve config device add u2 eth0 nic network=ovn-virtual-network name=eth0 --project testovn
    ! hyperve config device set u2 eth0 ipv4.routes.external=198.51.100.1/32 --project testovn || false
    ! hyperve config device set u2 eth0 ipv6.routes.external=2001:db8:1:2::1/128 --project testovn || false

    # Check NIC external route overlap check relaxation when uplink has anycast routed ingress mode enabled.
    hyperve network set dummy ovn.ingress_mode=routed ipv4.routes.anycast=true ipv6.routes.anycast=true --project default
    hyperve config device set u2 eth0 ipv4.routes.external=198.51.100.1/32 --project testovn
    hyperve config device set u2 eth0 ipv6.routes.external=2001:db8:1:2::1/128 --project testovn
    hyperve delete -f u2 --project testovn
    hyperve network unset dummy ovn.ingress_mode --project default
    hyperve network unset dummy ipv4.routes.anycast --project default
    hyperve network unset dummy ipv6.routes.anycast --project default

    # Check ARP proxy entries get added when starting instance port with external routes.
    hyperve start u1 --project testovn
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "arp_proxy=198.51.100.0/26 2001:db8:1:2::/122"

    # Add internal static route to instance NIC.
    hyperve config device set u1 eth0 ipv4.routes=203.0.113.1/32 ipv6.routes=2001:db8:2:2::1/128 --project testovn

    # Check static routes get added when starting instance port with external and internal routes, and that they remain
    # when the network is modified while the instance NIC is running.
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "198.51.100.0/26,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "2001:db8:1:2::/122,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "203.0.113.1/32,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "2001:db8:2:2::1/128,"
    hyperve network set ovn-virtual-network --project testovn ipv4.dhcp=false
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "198.51.100.0/26,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "2001:db8:1:2::/122,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "203.0.113.1/32,"
    ovn-nbctl --bare --format=csv --column=ip_prefix,nexthop find logical_router_static_route | grep -F "2001:db8:2:2::1/128,"

    # Check instance can be started with DHCP disabled when using device routes.
    # We expect OVN to still allow dynamic IPs to the switch port so that device routes can work correctly.
    hyperve network set ovn-virtual-network --project testovn ipv4.dhcp=false ipv6.dhcp=false
    hyperve stop -f u1 --project testovn
    hyperve start u1 --project testovn
    hyperve stop -f u1 --project testovn
    hyperve network unset ovn-virtual-network --project testovn ipv4.dhcp
    hyperve network unset ovn-virtual-network --project testovn ipv6.dhcp
    hyperve start u1 --project testovn

    # Check ARP proxy entries get removed when switching to routed ingress mode.
    hyperve network set dummy ovn.ingress_mode=routed
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Check ARP proxy entries are re-added when switching to l2proxy ingress mode.
    hyperve network unset dummy ovn.ingress_mode
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "arp_proxy=198.51.100.0/26 2001:db8:1:2::/122"

    hyperve stop -f u1 --project testovn

    # Check ARP proxy entries got cleaned up.
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Check routed ingress mode allows larger subnets and doesn't add ARP proxy entries.
    hyperve network set dummy ovn.ingress_mode=routed
    hyperve config device set u1 eth0 ipv4.routes.external=198.51.100.0/24 --project testovn
    hyperve config device set u1 eth0 ipv6.routes.external=2001:db8:1:2::/64 --project testovn
    hyperve start u1 --project testovn

    # Check no NAT rules or ARP proxy entries got added.
    natRulesAfter=$(ovn-nbctl --bare --format=csv --column=external_ip,logical_ip,type find nat | wc -l)
    if [ "$natRulesBefore" -ne "$natRulesAfter" ]; then
        echo "NAT rules got added in routed ingress mode. Started with ${natRulesBefore} now have ${natRulesAfter}"
        false
    fi

    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    hyperve delete -f u1 --project testovn
    hyperve network unset dummy ovn.ingress_mode

    # Set custom domain to allow identification of DHCP options.
    hyperve network set ovn-virtual-network dns.domain=testdhcp --project testovn

    # Look for DHCP options mentioning our testdhcp domain name, there should be two.
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options | grep -cF testdhcp | grep -xF 2

    # Check "none" stops the domain and the search list from being advertised (other networks keep theirs).
    ovnNetID=$(hyperve admin sql global "SELECT id FROM networks WHERE name='ovn-virtual-network' AND project_id=(SELECT id FROM projects WHERE name='testovn')" | grep -Po '\d+')
    hyperve network set ovn-virtual-network dns.domain=none --project testovn
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options "external_ids:hyperve_switch=hyperve-net${ovnNetID}-ls-int" | grep -cF domain | grep -xF 0
    hyperve network set ovn-virtual-network dns.domain=testdhcp dns.search=none --project testovn
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options "external_ids:hyperve_switch=hyperve-net${ovnNetID}-ls-int" | grep -cF domain_search | grep -xF 0
    hyperve network unset ovn-virtual-network dns.search --project testovn

    # Only enable IPv6 DHCP.
    hyperve init "${instanceImage}" u1 --project testovn -s "${poolName}"
    hyperve network set ovn-virtual-network ipv4.dhcp=false ipv6.dhcp=true --project testovn

    # Look for DHCP options mentioning our testdhcp domain name, there should be one.
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options | grep -cF testdhcp | grep -xF 1

    # Check container can start with IPv4 DHCP disabled.
    hyperve start u1 --project testovn
    hyperve stop -f u1 --project testovn

    # Only enable IPv4 DHCP.
    hyperve network set ovn-virtual-network ipv4.dhcp=true ipv6.dhcp=false --project testovn

    # Look for DHCP options mentioning our testdhcp domain name, there should be one.
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options | grep -cF testdhcp | grep -xF 1

    # Check container can start with IPv6 DHCP disabled.
    hyperve start u1 --project testovn
    hyperve delete -f u1 --project testovn

    # Disable both IPv4 and IPv6 DHCP.
    hyperve network set ovn-virtual-network ipv4.dhcp=false ipv6.dhcp=false --project testovn

    # Look for DHCP options mentioning our testdhcp domain name, there shouldn't be any.
    ovn-nbctl --format=csv --no-headings --data=bare --colum=_uuid,options find dhcp_options | grep -cF testdhcp | grep -xF 0

    hyperve network delete ovn-virtual-network --project testovn
    hyperve project delete testovn

    hyperve network delete dummy --project default
    ip link delete dummy0

    echo "===> Testing projects"
    hyperve project create testovn -c features.networks=true -c features.images=false -c limits.networks=1
    hyperve project switch testovn
    hyperve profile device add default root disk path=/ pool="${poolName}"

    # Create network inside project with same name and subnet as network in default project.
    hyperve network create ovn-virtual-network network=hypervebr0 --type=ovn \
        ipv4.address="$(hyperve network get ovn-virtual-network ipv4.address --project default)" ipv4.nat=true \
        ipv6.address="$(hyperve network get ovn-virtual-network ipv6.address --project default)" ipv6.nat=true
    sleep 2

    # Test we cannot exceed specified project limits for networks.
    ! hyperve network create ovn-virtual-network-toomany network=hypervebr0 --type=ovn || false

    echo "==> Launching a first test container on testovn project ovn-virtual-network"
    hyperve init "${instanceImage}" u2 -s "${poolName}"
    hyperve config device add u2 eth0 nic network=ovn-virtual-network name=eth0
    hyperve start u2

    echo "==> Launching a second test container on testovn project ovn-virtual-network"
    hyperve init "${instanceImage}" u3 -s "${poolName}"
    hyperve config device add u3 eth0 nic network=ovn-virtual-network name=eth0
    hyperve start u3

    echo "==> Wait for addresses"
    sleep 10
    hyperve list

    echo "==> Testing connectivity"

    U3_IPV4="$(hyperve list u3 -c4 --format=csv | cut -d' ' -f1)"
    U3_IPV6="$(hyperve list u3 -c6 --format=csv | cut -d' ' -f1)"

    echo "==> hypervebr0 to OVN gateway in project testovn"
    hyperve exec u1 --project default -- ping -c1 -w5 -4 10.10.10.201
    hyperve exec u1 --project default -- ping -c1 -w5 -6 fd42:4242:4242:1010::201

    echo "==> OVN to OVN in project testovn"
    hyperve exec u2 -- ping -c1 -4 "${U3_IPV4}"
    hyperve exec u2 -- ping -c1 -6 "${U3_IPV6}"

    echo "==> OVN to hypervebr0 instance in project testovn"
    hyperve exec u3 -- ping -c1 -4 "${U1_IPV4}"
    hyperve exec u3 -- ping -c1 -6 "${U1_IPV6}"

    echo "==> DNS resolution on OVN in project testovn"
    hyperve exec u3 -- ping -c1 -4 u2.hyperve
    hyperve exec u3 -- ping -c1 -6 u2.hyperve

    echo "==> OVN to hypervebr0 gateway in project testovn"
    hyperve exec u2 -- ping -c1 10.10.10.1
    hyperve exec u2 -- ping -c1 fd42:4242:4242:1010::1

    echo "==> OVN to internet in project testovn"
    if [ "${hostHasIPv4Internet}" = "1" ]; then
        hyperve exec u2 -- ping -c1 -4 -w5 linuxcontainers.org
    fi

    if [ "${hostHasIPv6Internet}" = "1" ]; then
        hyperve exec u2 -- ping -c1 -6 -w5 linuxcontainers.org
    fi

    echo "===> Check network in use protection from deletion"
    # Delete instances in default project first.
    hyperve delete -f u1 u2 u3 --project default

    # Check we cannot delete hypervebr0 (as it is parent of OVN networks).
    ! hyperve network delete hypervebr0 --project default || false

    # Delete OVN network in default project.
    hyperve network delete ovn-virtual-network --project default

    # Check we cannot delete hypervebr0 (as it is still parent of OVN network in project).
    ! hyperve network delete hypervebr0 --project default || false

    # Check we cannot delete OVN network in project due to instances using it.
    ! hyperve network delete ovn-virtual-network || false

    # Remove instances using OVN network in project.
    hyperve delete -f u2 u3

    # Delete OVN network in project and parent in default project.
    hyperve network delete ovn-virtual-network
    hyperve network delete hypervebr0 --project default

    # Test physical uplinks using native bridge.
    hyperve project switch default
    ip link add dummybr0 type bridge # Create dummy uplink bridge.
    ip link set dummybr0 mtu 9000 # Jumbo MTU set outside of HyperVE.
    ip address add 192.0.2.1/24 dev dummybr0
    ip address add 2001:db8:1:1::1/64 dev dummybr0
    ip link set dummybr0 up
    hyperve network create dummy --type=physical \
        parent=dummybr0 \
        ipv4.gateway=192.0.2.1/24 \
        ipv6.gateway=2001:db8:1:1::1/64 \
        ipv4.ovn.ranges=192.0.2.10-192.0.2.19
    hyperve network create ovn-virtual-network --type=ovn network=dummy
    sleep 2
    bridge link show | grep -cF dummybr0 | grep -xF 1 # Check we have one port connected to the uplink bridge.
    ovs-vsctl list-br | grep -cF ovn | grep -xF 1 # Check we have one OVS bridge.
    grep -xF 9000 /sys/class/net/hyperveovn*a/mtu # Check the uplink veth pair inherited the bridge MTU.
    grep -xF 9000 /sys/class/net/hyperveovn*b/mtu
    grep -xF 9000 /sys/class/net/dummybr0/mtu # Check the uplink bridge MTU was not lowered.
    ovnIPv4="$(hyperve network get ovn-virtual-network volatile.network.ipv4.address)"
    ovnIPv6="$(hyperve network get ovn-virtual-network volatile.network.ipv6.address)"
    ping -c1 -4 "${ovnIPv4}" # Check IPv4 connectivity over dummy bridge to OVN router.
    ping -c1 -6 "${ovnIPv6}" # Check IPv6 connectivity over dummy bridge to OVN router.
    hyperve network delete ovn-virtual-network
    hyperve network delete dummy
    bridge link show | grep -cF dummybr0 | grep -xF 0 # Check the port is removed from the uplink bridge.
    ovs-vsctl list-br | grep -cF ovn | grep -xF 0 # Check the OVS bridge is removed.
    ip link delete dummybr0 # Remove dummy uplink bridge.

    # Test physical uplinks using OVS bridge.
    ovs-vsctl add-br dummybr0 # Create dummy uplink bridge.
    ip address add 192.0.2.1/24 dev dummybr0
    ip address add 2001:db8:1:1::1/64 dev dummybr0
    ip link set dummybr0 up
    hyperve network create dummy --type=physical \
        parent=dummybr0 \
        ipv4.gateway=192.0.2.1/24 \
        ipv6.gateway=2001:db8:1:1::1/64 \
        ipv4.ovn.ranges=192.0.2.10-192.0.2.19
    hyperve network create ovn-virtual-network --type=ovn network=dummy
    sleep 2
    ovs-vsctl list-ports dummybr0 | grep -cF patch-hyperve-net | grep -xF 1 # Check bridge has an OVN patch port connected.
    ovnIPv4="$(hyperve network get ovn-virtual-network volatile.network.ipv4.address)"
    ovnIPv6="$(hyperve network get ovn-virtual-network volatile.network.ipv6.address)"
    ping -c1 -4 "${ovnIPv4}" # Check IPv4 connectivity over dummy bridge to OVN router.
    ping -c1 -6 "${ovnIPv6}" # Check IPv6 connectivity over dummy bridge to OVN router.
    hyperve network delete ovn-virtual-network
    hyperve network delete dummy
    ovs-vsctl list-ports dummybr0 | grep -cF patch-hyperve-net | grep -xF 0 # Check bridge has no OVN patch port connected.
    ovs-vsctl del-br dummybr0 # Remove dummy uplink bridge.

    # Test external SNAT address for network.
    ip link add dummybr0 type bridge # Create dummy uplink bridge.
    ip address add 192.0.2.1/24 dev dummybr0
    ip address add 2001:db8:1:1::1/64 dev dummybr0
    ip link set dummybr0 up
    hyperve network create dummy --type=physical \
        parent=dummybr0 \
        ipv4.gateway=192.0.2.1/24 \
        ipv6.gateway=2001:db8:1:1::1/64 \
        ipv4.ovn.ranges=192.0.2.10-192.0.2.19 \
        ipv4.routes=198.51.100.0/24 \
        ipv6.routes=2001:db8:1:2::/64

    hyperve network create ovn-virtual-network --type=ovn network=dummy

    # Check connectivity back to uplink bridge without SNAT address specified.
    hyperve launch "${instanceImage}" u1 -n ovn-virtual-network -s "${poolName}"
    sleep 5
    hyperve exec u1 -- ping -c1 -w5 192.0.2.1
    hyperve exec u1 -- ping -c1 -w5 2001:db8:1:1::1

    # Set external SNAT address on OVN network under (default) l2proxy uplink ingress mode.
    hyperve network set ovn-virtual-network ipv4.nat.address=198.51.100.1
    hyperve network set ovn-virtual-network ipv6.nat.address=2001:db8:1:2::1
    ovn-nbctl list nat | grep -F 198.51.100.1
    ovn-nbctl list nat | grep -F 2001:db8:1:2::1
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "arp_proxy=198.51.100.1/32 2001:db8:1:2::1/128"

    # Check connectivity back to uplink bridge using the SNAT address, which the host only reaches by resolving it through the proxy.
    ip route add 198.51.100.1/32 dev dummybr0
    ip -6 route add 2001:db8:1:2::1/128 dev dummybr0
    hyperve exec u1 -- ping -c1 -w5 192.0.2.1
    hyperve exec u1 -- ping -c1 -w5 2001:db8:1:1::1
    ip route del 198.51.100.1/32 dev dummybr0
    ip -6 route del 2001:db8:1:2::1/128 dev dummybr0

    # Remove the SNAT address and check the ARP/NDP proxy entries are cleaned up.
    hyperve network unset ovn-virtual-network ipv4.nat.address
    hyperve network unset ovn-virtual-network ipv6.nat.address
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Check a child networks own NAT address proxy entry migrates off the parents router.
    hyperve network create ovn-virtual-child --type=ovn parent=ovn-virtual-network ipv4.address=10.10.200.1/24 ipv4.nat=true ipv6.address=none
    hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.4
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "arp_proxy=198.51.100.4/32"
    hyperve network set ovn-virtual-child parent= network=dummy
    sleep 2
    [ "$(ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF "arp_proxy=198.51.100.4/32")" = "1" ]
    hyperve network delete ovn-virtual-child
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Removing parent and NAT address at the same time must not error.
    hyperve network create ovn-virtual-child --type=ovn parent=ovn-virtual-network ipv4.address=10.10.201.1/24 ipv4.nat=true ipv6.address=none
    hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.5
    hyperve network set ovn-virtual-child parent= network=dummy ipv4.nat.address=
    sleep 2
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0
    hyperve network delete ovn-virtual-child

    # Switch uplink to routed ingress mode, which requires a real route instead of ARP/NDP proxy.
    hyperve network set dummy ovn.ingress_mode=routed
    hyperve network set ovn-virtual-network ipv4.nat.address=198.51.100.1
    hyperve network set ovn-virtual-network ipv6.nat.address=2001:db8:1:2::1
    ovn-nbctl list nat | grep -F 198.51.100.1
    ovn-nbctl list nat | grep -F 2001:db8:1:2::1
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # A child network can NAT to an address of its own on the shared router.
    hyperve network create ovn-virtual-child --type=ovn parent=ovn-virtual-network ipv4.address=10.10.200.1/24 ipv4.nat=true ipv6.address=none
    ! hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.1 || false # Used by the parent.
    hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.2
    ovn-nbctl --bare --format=csv --columns=logical_ip,external_ip,type find nat | grep -xF "10.10.200.0/24,198.51.100.2,snat"
    ! hyperve network set ovn-virtual-network ipv4.nat.address=198.51.100.2 || false # Used by the child.

    # The child's NAT address isn't proxied either under routed ingress mode.
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    # Add a static route to SNAT address on uplink to OVN network's router (simulating BGP route advert to uplink).
    ovnIPv4="$(hyperve network get ovn-virtual-network volatile.network.ipv4.address)"
    ovnIPv6="$(hyperve network get ovn-virtual-network volatile.network.ipv6.address)"
    ip r add 198.51.100.1/32 via "${ovnIPv4}" dev dummybr0
    ip r add 2001:db8:1:2::1/128 via "${ovnIPv6}" dev dummybr0

    # Check connectivity back to uplink bridge with SNAT address specified.
    hyperve exec u1 -- ping -c1 -w5 192.0.2.1
    hyperve exec u1 -- ping -c1 -w5 2001:db8:1:1::1

    # Remove the routes and check that connectivity fails (indicating that SNAT is indeed rewriting packet source).
    ip r del 198.51.100.1/32 via "${ovnIPv4}" dev dummybr0
    ip r del 2001:db8:1:2::1/128 via "${ovnIPv6}" dev dummybr0
    ! hyperve exec u1 -- ping -c1 -w5 192.0.2.1 || false
    ! hyperve exec u1 -- ping -c1 -w5 2001:db8:1:1::1 || false

    # Check a NIC in the same OVN network can use a subnet containing the SNAT address in its external routes.
    hyperve config device set u1 eth0 ipv4.routes.external=198.51.100.0/24
    hyperve config device set u1 eth0 ipv6.routes.external=2001:db8:1:2::/64

    # And a child can pick a SNAT address within that route as the NIC shares its router.
    hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.3
    hyperve network set ovn-virtual-child ipv4.nat.address=198.51.100.2

    hyperve config device unset u1 eth0 ipv4.routes.external
    hyperve config device unset u1 eth0 ipv6.routes.external

    # Create another OVN network and check it cannot use an external subnet containing the SNAT address of 1st network.
    hyperve network create ovn-virtual-network2 --type=ovn network=dummy
    ! hyperve network set ovn-virtual-network2 ipv4.nat.address=198.51.100.1 || false
    ! hyperve network set ovn-virtual-network2 ipv6.nat.address=2001:db8:1:2::1 || false
    ! hyperve network set ovn-virtual-network2 ipv4.nat.address=198.51.100.2 || false
    hyperve network delete ovn-virtual-network2

    # Switching the uplink back to l2proxy advertises the NAT addresses of both the parent and the child.
    hyperve network unset dummy ovn.ingress_mode
    sleep 2
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -F "arp_proxy=198.51.100.1/32 198.51.100.2/32 2001:db8:1:2::1/128"
    hyperve network set dummy ovn.ingress_mode=routed
    sleep 2
    ovn-nbctl --bare --format=csv --column=options find logical_switch_port | grep -cF arp_proxy | grep -xF 0

    hyperve network delete ovn-virtual-child

    # A network shared into a restricted project can be the parent of that project's own networks.
    hyperve project create ovn-shared -c features.networks=true -c restricted=true -c restricted.networks.access=ovn-virtual-network
    hyperve network create ovn-shared-child --project ovn-shared --type=ovn parent=ovn-virtual-network ipv4.address=10.10.203.1/24 ipv4.nat=true ipv6.address=none
    hyperve network show ovn-virtual-network | grep -F "/1.0/networks/ovn-shared-child?project=ovn-shared"
    ! hyperve network create ovn-shared-child2 --project ovn-shared --type=ovn parent=ovn-virtual-network ipv4.address=10.10.203.1/24 ipv6.address=none || false # Overlaps the sibling.
    ! hyperve project unset ovn-shared restricted.networks.access || false # The parent must stay shared.
    ! hyperve project set ovn-shared restricted=false || false
    hyperve network delete ovn-shared-child --project ovn-shared
    hyperve project delete ovn-shared

    # Remove external SNAT address and check normal SNAT operation returns connectivity.
    hyperve network unset ovn-virtual-network ipv4.nat.address
    hyperve network unset ovn-virtual-network ipv6.nat.address
    hyperve exec u1 -- networkctl up eth0
    sleep 5
    hyperve exec u1 -- ping -c1 -w5 192.0.2.1
    hyperve exec u1 -- ping -c1 -w5 2001:db8:1:1::1

    hyperve delete -f u1
    hyperve network delete ovn-virtual-network
    hyperve network delete dummy
    ip link delete dummybr0 # Remove dummy uplink bridge.

    hyperve project switch default
    hyperve project delete testovn
}

test_network_ovn_forward() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    # Create hypervebr0 bridge to act as uplink network.
    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network using physical uplink network.
    hyperve project create testovn -c features.networks=true -c features.images=false
    hyperve project switch testovn
    hyperve network create ovn-virtual-network --type=ovn network=hypervebr0
    sleep 2
    hyperve network show ovn-virtual-network
    ip4AddressPrefix=$(hyperve network get ovn-virtual-network ipv4.address | sed 's/\.1\/24$//g')
    ip6AddressPrefix=$(hyperve network get ovn-virtual-network ipv6.address | sed 's/::1\/64$//g')

    # Check no forward can be created with a listen address set that is not in the uplink's routes.
    ! hyperve network forward create ovn-virtual-network 192.0.2.1 target_address="${ip4AddressPrefix}.2" || false
    ! hyperve network forward create ovn-virtual-network 2001:db8:1:2::1 target_address="${ip6AddressPrefix}.2" || false

    # Add routes to the uplink network and check we can create forwards.
    hyperve network set hypervebr0 ipv4.routes=192.0.2.0/24 ipv6.routes=2001:db8:1:2::/64 --project=default

    # Add a static route to SNAT address on uplink to OVN network's router (simulating BGP route advert to uplink).
    ovnIPv4="$(hyperve network get ovn-virtual-network volatile.network.ipv4.address)"
    ovnIPv6="$(hyperve network get ovn-virtual-network volatile.network.ipv6.address)"
    ip r add 192.0.2.1/32 via "${ovnIPv4}" dev hypervebr0
    ip r add 2001:db8:1:2::1/128 via "${ovnIPv6}" dev hypervebr0

    # Check forwards can be created with no target address.
    hyperve network forward create ovn-virtual-network 192.0.2.1
    hyperve network forward create ovn-virtual-network 2001:db8:1:2::1
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 0
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 0

    # Check load balancer cannot be created on same listen address as forward.
    ! hyperve network load-balancer create ovn-virtual-network 192.0.2.1 || false
    ! hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::1 || false

    # Check user config is allowed, but unknown keys are not.
    hyperve network forward set ovn-virtual-network 192.0.2.1 user.foo=bar
    hyperve network forward show ovn-virtual-network 192.0.2.1 | grep 'user.foo: bar'
    ! hyperve network forward set ovn-virtual-network 192.0.2.1 foo=bar || false

    # Check basic forward default target address can be set (to non-existent target address).
    hyperve network forward set ovn-virtual-network 192.0.2.1 target_address="${ip4AddressPrefix}.2"
    hyperve network forward set ovn-virtual-network 2001:db8:1:2::1  target_address="${ip6AddressPrefix}::2"
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 2
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 2
    hyperve network forward delete ovn-virtual-network 192.0.2.1
    hyperve network forward delete ovn-virtual-network 2001:db8:1:2::1
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 0
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 0

    # Check basic forward can be created with target address (to non-existent target address).
    hyperve network forward create ovn-virtual-network 192.0.2.1 target_address="${ip4AddressPrefix}.2"
    hyperve network forward create ovn-virtual-network 2001:db8:1:2::1 target_address="${ip6AddressPrefix}::2"
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 2
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 2

    # Check duplicate forwards cannot be created.
    ! hyperve network forward create ovn-virtual-network 192.0.2.1 target_address="${ip4AddressPrefix}.2" || false
    ! hyperve network forward create ovn-virtual-network 2001:db8:1:2::1 target_address="${ip6AddressPrefix}::2" || false

    # Check a forward on another ovn network connected to same uplink cannot conflict with an existing forward.
    hyperve network create ovn-virtual-network2 --type=ovn network=hypervebr0
    ip4AddressPrefix2=$(hyperve network get ovn-virtual-network2 ipv4.address | sed 's/\.1\/24$//g')
    ip6AddressPrefix2=$(hyperve network get ovn-virtual-network2 ipv6.address | sed 's/::1\/64$//g')

    ! hyperve network forward create ovn-virtual-network2 192.0.2.1 target_address="${ip4AddressPrefix2}.2" || false
    ! hyperve network forward create ovn-virtual-network2 2001:db8:1:2::1 target_address="${ip6AddressPrefix2}::2" || false
    hyperve network forward create ovn-virtual-network2 192.0.2.2 target_address="${ip4AddressPrefix2}.2"
    hyperve network forward create ovn-virtual-network2 2001:db8:1:2::2 target_address="${ip6AddressPrefix2}::2"

    # Check a forward on the uplink bridge network cannot conflict with an existing OVN network forward.
    ! hyperve network forward create hypervebr0 192.0.2.1 --project default || false
    ! hyperve network forward create hypervebr0 2001:db8:1:2::1 --project default || false
    hyperve network forward create hypervebr0 192.0.2.3 --project default || false
    hyperve network forward create hypervebr0 2001:db8:1:2::3 --project default || false
    ! hyperve network forward create ovn-virtual-network2 192.0.2.3 target_address="${ip4AddressPrefix2}.2" || false
    ! hyperve network forward create ovn-virtual-network2 2001:db8:1:2::3 target_address="${ip6AddressPrefix2}::2" || false
    hyperve network forward delete hypervebr0 192.0.2.3 --project default
    hyperve network forward delete hypervebr0 2001:db8:1:2::3 --project default
    hyperve network forward create ovn-virtual-network2 192.0.2.3 target_address="${ip4AddressPrefix2}.2" || false
    hyperve network forward create ovn-virtual-network2 2001:db8:1:2::3 target_address="${ip6AddressPrefix2}::2" || false
    hyperve network forward delete ovn-virtual-network2 192.0.2.3
    hyperve network forward delete ovn-virtual-network2 2001:db8:1:2::3

    # Check an external route on another network's NIC prevents another network from setting up a forward listener.
    hyperve init "${instanceImage}" u1 -n ovn-virtual-network2 -s "${poolName}"
    hyperve config device set u1 eth0 \
        ipv4.routes.external=192.0.2.3/32,192.0.2.4/32 \
        ipv6.routes.external=2001:db8:1:2::3/128,2001:db8:1:2::4/128
    ! hyperve network forward create ovn-virtual-network 192.0.2.3 || false
    ! hyperve network forward create ovn-virtual-network 2001:db8:1:2::3 || false
    hyperve delete -f u1
    hyperve network forward create ovn-virtual-network 192.0.2.3
    hyperve network forward create ovn-virtual-network 2001:db8:1:2::3

    # Check changing network's subnet(s) are prevented if forwards exist that conflict.
    ! hyperve network set ovn-virtual-network2 ipv4.address=192.168.0.1/24 || false
    ! hyperve network set ovn-virtual-network2 ipv6.address=2001:db8:1:3::1/64 || false

    # Check network forwards are removed when network is removed.
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 4
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 4
    hyperve network delete ovn-virtual-network2
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 2
    ovn-nbctl --bare --columns=type find nat type=dnat | grep -cF dnat | grep -xF 2

    # Create instance connected to ovn-virtual-network.
    hyperve launch "${instanceImage}" u1 -n ovn-virtual-network -s "${poolName}"
    sleep 5
    hyperve list
    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    U1_IPV6="$(hyperve list u1 -c6 --format=csv | cut -d' ' -f1)"

    hyperve network forward delete ovn-virtual-network 192.0.2.1
    hyperve network forward delete ovn-virtual-network 2001:db8:1:2::1

    # Check IP is unused and not working.
    ! ping -c1 -4 -w5 192.0.2.1 || false
    ! ping -c1 -6 -w5 2001:db8:1:2::1 || false

    # Add forward to u1 and test working.
    hyperve network forward create ovn-virtual-network 192.0.2.1 target_address="${U1_IPV4}"
    hyperve network forward create ovn-virtual-network 2001:db8:1:2::1 target_address="${U1_IPV6}"
    sleep 2

    # Check forward is working by pinging it.
    # Relies on static route (above) rather than neighbour adverts see https://github.com/ovn-org/ovn/issues/124
    ping -c1 -4 -w5 192.0.2.1
    ping -c1 -6 -w5 2001:db8:1:2::1

    # Check the target can reach its own forward address (hairpin).
    hyperve exec u1 -- ping -c1 -4 -w5 192.0.2.1
    hyperve exec u1 -- ping -c1 -6 -w5 2001:db8:1:2::1

    # Check DNS TCP forwarding using default target rule.
    hyperve exec u1 -- systemctl mask dnsmasq
    hyperve exec u1 -- apt-get update
    hyperve exec u1 -- apt-get install --no-install-recommends --yes dnsmasq
cat <<EOF | hyperve exec u1 -- tee /etc/dnsmasq.d/hyperve_test.conf
interface=eth0
bind-interfaces
interface-name=u1.hyperve,eth0
EOF

    hyperve exec u1 -- systemctl unmask dnsmasq
    hyperve exec u1 -- systemctl start dnsmasq
    dig a +tcp @192.0.2.1 u1.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve

    # Check stopping the DNS service and checking we get no connection using default target rule.
    hyperve exec u1 -- systemctl stop dnsmasq
    ! dig a +tcp @192.0.2.1 u1.hyperve || false
    ! dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve || false

    # Check TCP port forward of port 53 to a different host.
    hyperve launch "${instanceImage}" u2 -n ovn-virtual-network -s "${poolName}"
    sleep 5
    hyperve list
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"

    hyperve exec u2 -- systemctl mask dnsmasq
    hyperve exec u2 -- apt-get update
    hyperve exec u2 -- apt-get install --no-install-recommends --yes dnsmasq
cat <<EOF | hyperve exec u2 -- tee /etc/dnsmasq.d/hyperve_test.conf
interface=eth0
bind-interfaces
interface-name=u2.hyperve,eth0
EOF

    hyperve exec u2 -- systemctl unmask dnsmasq
    hyperve exec u2 -- systemctl start dnsmasq

    hyperve network forward port add ovn-virtual-network 192.0.2.1 tcp 53 "${U2_IPV4}"
    hyperve network forward port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 "${U2_IPV6}"

    dig a +tcp @192.0.2.1 u2.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u2.hyperve

    # Remove port forward and check it reverts to default forward rule (which shouldn't work as dnsmasq is off).
    hyperve network forward port remove ovn-virtual-network 192.0.2.1 tcp 53
    hyperve network forward port remove ovn-virtual-network 2001:db8:1:2::1 tcp 53
    ! dig a +tcp @192.0.2.1 u1.hyperve || false
    ! dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve || false

    # Check starting dnsmasq allows the default forward rule to work to u1.
    hyperve exec u1 -- systemctl start dnsmasq
    dig a +tcp @192.0.2.1 u1.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve

    # Check UDP port forwarding rules, and mixing protocols on same listen port without default target address.
    hyperve network forward unset ovn-virtual-network 192.0.2.1 target_address
    hyperve network forward unset ovn-virtual-network 2001:db8:1:2::1 target_address
    hyperve network forward port add ovn-virtual-network 192.0.2.1 udp 53 "${U1_IPV4}"
    hyperve network forward port add ovn-virtual-network 2001:db8:1:2::1 udp 53 "${U1_IPV6}"
    hyperve network forward port add ovn-virtual-network 192.0.2.1 tcp 53 "${U2_IPV4}"
    hyperve network forward port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 "${U2_IPV6}"

    # Check UDP port forwarding to u1 is working, and that TCP port forwarding to u2 is not (as dnsmasq is off).
    hyperve exec u2 -- systemctl stop dnsmasq
## NOTE: current OVN udp load-balancer bug in test environment
#    dig a @192.0.2.1 u1.hyperve
#    dig aaaa @2001:db8:1:2::1 u1.hyperve
    ! dig a +tcp @192.0.2.1 u2.hyperve || false
    ! dig aaaa +tcp @2001:db8:1:2::1 u2.hyperve || false

    # Check TCP port forwarding on same listen port as UDP port is working by starting dnsmasq on u2.
    hyperve exec u2 -- systemctl start dnsmasq
    dig a +tcp @192.0.2.1 u2.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u2.hyperve

    # Clean up.
    hyperve delete -f u1
    hyperve delete -f u2
    hyperve network delete ovn-virtual-network
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 0
    hyperve project switch default
    hyperve project delete testovn
    hyperve network delete hypervebr0
}

test_network_ovn_load_balancer() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    # Create hypervebr0 bridge to act as uplink network.
    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network using physical uplink network.
    hyperve project create testovn -c features.networks=true -c features.images=false
    hyperve project switch testovn
    hyperve network create ovn-virtual-network --type=ovn network=hypervebr0
    sleep 2
    hyperve network show ovn-virtual-network
    ip4AddressPrefix=$(hyperve network get ovn-virtual-network ipv4.address | sed 's/\.1\/24$//g')
    ip6AddressPrefix=$(hyperve network get ovn-virtual-network ipv6.address | sed 's/::1\/64$//g')

    # Check no load balancer can be created with a listen address set that is not in the uplink's routes.
    ! hyperve network load-balancer create ovn-virtual-network 192.0.2.1 || false
    ! hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::1 || false

    # Add routes to the uplink network and check we can create load balancers.
    hyperve network set hypervebr0 ipv4.routes=192.0.2.0/24 ipv6.routes=2001:db8:1:2::/64 --project=default

    # Add a static route to SNAT address on uplink to OVN network's router (simulating BGP route advert to uplink).
    ovnIPv4="$(hyperve network get ovn-virtual-network volatile.network.ipv4.address)"
    ovnIPv6="$(hyperve network get ovn-virtual-network volatile.network.ipv6.address)"
    ip r add 192.0.2.1/32 via "${ovnIPv4}" dev hypervebr0
    ip r add 2001:db8:1:2::1/128 via "${ovnIPv6}" dev hypervebr0

    # Check load balancers can be created.
    hyperve network load-balancer create ovn-virtual-network 192.0.2.1
    hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::1

    # Check no OVN config yet as not fully setup.
    ovn-nbctl list load_balancer | grep -cF name -c | grep -xF 0

    # Check forward cannot be created on same listen address as load balancer.
    ! hyperve network forward create ovn-virtual-network 192.0.2.1 || false
    ! hyperve network forward create ovn-virtual-network 2001:db8:1:2::1 || false

    # Check user config is allowed, but unknown keys are not.
    hyperve network load-balancer set ovn-virtual-network 192.0.2.1 user.foo=bar
    hyperve network load-balancer show ovn-virtual-network 192.0.2.1 | grep -F 'user.foo: bar'
    ! hyperve network load-balancer set ovn-virtual-network 192.0.2.1 foo=bar || false

    # Check duplicate load balancers cannot be created.
    ! hyperve network load-balancer create ovn-virtual-network 192.0.2.1 || false
    ! hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::1 || false

    # Check a load balancer on another ovn network connected to same uplink cannot conflict with an existing load balancer.
    hyperve network create ovn-virtual-network2 --type=ovn network=hypervebr0
    ip4AddressPrefix2=$(hyperve network get ovn-virtual-network2 ipv4.address | sed 's/\.1\/24$//g')
    ip6AddressPrefix2=$(hyperve network get ovn-virtual-network2 ipv6.address | sed 's/::1\/64$//g')

    ! hyperve network load-balancer create ovn-virtual-network2 192.0.2.1 || false
    ! hyperve network load-balancer create ovn-virtual-network2 2001:db8:1:2::1|| false
    hyperve network load-balancer create ovn-virtual-network2 192.0.2.2
    hyperve network load-balancer create ovn-virtual-network2 2001:db8:1:2::2

    # Check an external route on another network's NIC prevents another network from setting up a load balancer listener.
    hyperve init "${instanceImage}" u1 -n ovn-virtual-network2 -s "${poolName}"
    hyperve config device set u1 eth0 \
        ipv4.routes.external=192.0.2.3/32,192.0.2.4/32 \
        ipv6.routes.external=2001:db8:1:2::3/128,2001:db8:1:2::4/128
    ! hyperve network load-balancer create ovn-virtual-network 192.0.2.3 || false
    ! hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::3 || false
    hyperve delete -f u1
    hyperve network load-balancer create ovn-virtual-network 192.0.2.3
    hyperve network load-balancer create ovn-virtual-network 2001:db8:1:2::3

    # Check basic load balancer with backend and port configuration produces config in OVN.
    hyperve network load-balancer backend add ovn-virtual-network2 192.0.2.2 test-backend "${ip4AddressPrefix2}.2"
    hyperve network load-balancer backend add ovn-virtual-network2 2001:db8:1:2::2 test-backend "${ip6AddressPrefix2}::2"
    hyperve network load-balancer port add ovn-virtual-network2 192.0.2.2 tcp 53 test-backend
    hyperve network load-balancer port add ovn-virtual-network2 2001:db8:1:2::2 tcp 53 test-backend

    # Check changing network's subnet(s) are prevented if load balancers backends exist that conflict.
    ! hyperve network set ovn-virtual-network2 ipv4.address=192.168.0.1/24 || false
    ! hyperve network set ovn-virtual-network2 ipv6.address=2001:db8:1:3::1/64 || false

    # Check network load balancers are removed when network is removed.
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 2
    hyperve network delete ovn-virtual-network2
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 0

    # Create instance connected to ovn-virtual-network.
    hyperve launch "${instanceImage}" u1 -n ovn-virtual-network -s "${poolName}"
    sleep 5
    hyperve list
    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    U1_IPV6="$(hyperve list u1 -c6 --format=csv | cut -d' ' -f1)"

    # Check IP is unused and not working.
    ! ping -c1 -4 -w5 192.0.2.1 || false
    ! ping -c1 -6 -w5 2001:db8:1:2::1 || false

    # Add incompatible load balancer backend for u1.
    hyperve network load-balancer backend add ovn-virtual-network 192.0.2.1 u1 "${U1_IPV4}" 53-63,80
    hyperve network load-balancer backend add ovn-virtual-network 2001:db8:1:2::1 u1 "${U1_IPV6}" 53-63,80
    ! hyperve network load-balancer port add ovn-virtual-network 192.0.2.1 tcp 53 u1 || false
    ! hyperve network load-balancer port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 u1 || false

    # Add compatible explicit single port backend for u1.
    hyperve network load-balancer backend remove ovn-virtual-network 192.0.2.1 u1
    hyperve network load-balancer backend remove ovn-virtual-network 2001:db8:1:2::1 u1
    hyperve network load-balancer backend add ovn-virtual-network 192.0.2.1 u1 "${U1_IPV4}" 54
    hyperve network load-balancer backend add ovn-virtual-network 2001:db8:1:2::1 u1 "${U1_IPV6}" 54
    hyperve network load-balancer port add ovn-virtual-network 192.0.2.1 tcp 53 u1
    hyperve network load-balancer port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 u1

    # Check can't remove backend in use.
    ! hyperve network load-balancer backend remove ovn-virtual-network 192.0.2.1 u1 || false
    ! hyperve network load-balancer backend remove ovn-virtual-network 2001:db8:1:2::1 u1 || false
    hyperve network load-balancer port remove ovn-virtual-network 192.0.2.1 tcp 53
    hyperve network load-balancer port remove ovn-virtual-network 2001:db8:1:2::1 tcp 53
    hyperve network load-balancer backend remove ovn-virtual-network 192.0.2.1 u1
    hyperve network load-balancer backend remove ovn-virtual-network 2001:db8:1:2::1 u1

    # Add load balancer ports towards u1 using no port target.
    hyperve network load-balancer backend add ovn-virtual-network 192.0.2.1 u1 "${U1_IPV4}"
    hyperve network load-balancer backend add ovn-virtual-network 2001:db8:1:2::1 u1 "${U1_IPV6}"
    hyperve network load-balancer port add ovn-virtual-network 192.0.2.1 tcp 53 u1
    hyperve network load-balancer port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 u1

    # Check DNS TCP forwarding towards u1.
    # Relies on static route (above) rather than neighbour adverts see https://github.com/ovn-org/ovn/issues/124
    hyperve exec u1 -- systemctl mask dnsmasq
    hyperve exec u1 -- apt-get update
    hyperve exec u1 -- apt-get install --no-install-recommends --yes dnsmasq
cat <<EOF | hyperve exec u1 -- tee /etc/dnsmasq.d/hyperve_test.conf
interface=eth0
bind-interfaces
interface-name=u1.hyperve,eth0
host-record=hyperve.localdomain,127.0.0.1
EOF

    hyperve exec u1 -- systemctl unmask dnsmasq
    hyperve exec u1 -- systemctl start dnsmasq
    dig a +tcp @192.0.2.1 u1.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve

    # Check stopping the DNS service and checking we get no connection.
    hyperve exec u1 -- systemctl stop dnsmasq
    ! dig a +tcp @192.0.2.1 u1.hyperve || false
    ! dig aaaa +tcp @2001:db8:1:2::1 u1.hyperve || false
    hyperve exec u1 -- systemctl stop dnsmasq

    # Check changing DNS TCP forwarding towards u2.
    hyperve launch "${instanceImage}" u2 -n ovn-virtual-network -s "${poolName}"
    sleep 5
    hyperve list
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"

    # Add load balancer backends for u2.
    hyperve network load-balancer backend add ovn-virtual-network 192.0.2.1 u2 "${U2_IPV4}"
    hyperve network load-balancer backend add ovn-virtual-network 2001:db8:1:2::1 u2 "${U2_IPV6}"

    # Change load balancer ports towards u2.
    hyperve network load-balancer port remove ovn-virtual-network 192.0.2.1 tcp 53
    hyperve network load-balancer port remove ovn-virtual-network 2001:db8:1:2::1 tcp 53
    hyperve network load-balancer port add ovn-virtual-network 192.0.2.1 tcp 53 u2
    hyperve network load-balancer port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 u2

    # Check DNS TCP forwarding towards u2.
    hyperve exec u2 -- systemctl mask dnsmasq
    hyperve exec u2 -- apt-get update
    hyperve exec u2 -- apt-get install --no-install-recommends --yes dnsmasq
cat <<EOF | hyperve exec u2 -- tee /etc/dnsmasq.d/hyperve_test.conf
interface=eth0
bind-interfaces
interface-name=u2.hyperve,eth0
host-record=hyperve.localdomain,127.0.0.2
EOF

    hyperve exec u2 -- systemctl unmask dnsmasq
    hyperve exec u2 -- systemctl start dnsmasq

    dig a +tcp @192.0.2.1 u2.hyperve
    dig aaaa +tcp @2001:db8:1:2::1 u2.hyperve

    # Change load balancer ports towards u1 and u2.
    hyperve network load-balancer port remove ovn-virtual-network 192.0.2.1 tcp 53
    hyperve network load-balancer port remove ovn-virtual-network 2001:db8:1:2::1 tcp 53
    hyperve network load-balancer port add ovn-virtual-network 192.0.2.1 tcp 53 u1,u2
    hyperve network load-balancer port add ovn-virtual-network 2001:db8:1:2::1 tcp 53 u1,u2

    # Check OVN config mentions both backend target IPs.
    ovn-nbctl list load_balancer | grep -F "{\"192.0.2.1:53\"=\"${U1_IPV4}:53,${U2_IPV4}:53\"}"
    ovn-nbctl list load_balancer | grep -F "{\"[2001:db8:1:2::1]:53\"=\"[${U1_IPV6}]:53,[${U2_IPV6}]:53\"}"

    # Check DNS load balancing working.
    hyperve exec u1 -- systemctl start dnsmasq

    for _ in $(seq 5); do
        dig a +tcp @192.0.2.1 hyperve.localdomain
        dig aaaa +tcp @2001:db8:1:2::1 hyperve.localdomain
    done

    # Check stopping dnsmasq on both instances stop forward from working.
    hyperve exec u1 -- systemctl stop dnsmasq
    hyperve exec u2 -- systemctl stop dnsmasq

    for _ in $(seq 5); do
        ! dig a +tcp @192.0.2.1 hyperve.localdomain || false
        ! dig aaaa +tcp @2001:db8:1:2::1 hyperve.localdomain || false
    done

    # Clean up.
    hyperve delete -f u1
    hyperve delete -f u2
    hyperve network delete ovn-virtual-network
    ovn-nbctl list load_balancer | grep -cF name | grep -xF 0
    hyperve project switch default
    hyperve project delete testovn
    hyperve network delete hypervebr0
}

test_network_ovn_peering() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    # Create two projects to test cross-project peering.
    hyperve project create prj-ovn1 \
        -c features.images=false \
        -c features.profiles=false \
        -c features.storage.volumes=false \
        -c features.networks=true

    hyperve project create prj-ovn2 \
        -c features.images=false \
        -c features.profiles=false \
        -c features.storage.volumes=false \
        -c features.networks=true

    # Create hypervebr0 bridge to act as uplink network with some uplink routes that can be used.
    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254 \
        ipv4.routes=198.51.100.0/24 \
        ipv6.routes=2001:db8:1:2::/64

    # Create OVN networks in each project.
    hyperve network create ovn1 --type=ovn network=hypervebr0 --project=prj-ovn1
    hyperve network create ovn2 --type=ovn network=hypervebr0 --project=prj-ovn2
    sleep 2

    hyperve network show ovn1 --project=prj-ovn1
    hyperve network show ovn2 --project=prj-ovn2

    ovn1NetIPv4=$(hyperve network get ovn1 ipv4.address --project=prj-ovn1 | sed 's/\/24$//g')
    ovn1NetIPv6=$(hyperve network get ovn1 ipv6.address --project=prj-ovn1 | sed 's/\/64$//g')
    ovn2NetIPv4=$(hyperve network get ovn2 ipv4.address --project=prj-ovn2 | sed 's/\/24$//g')
    ovn2NetIPv6=$(hyperve network get ovn2 ipv6.address --project=prj-ovn2 | sed 's/\/64$//g')

    # Now setup peering.
    hyperve network peer create ovn1 ovn1foo prj-ovn2/ovn2 --project=prj-ovn1
    hyperve network peer ls ovn1 --project=prj-ovn1 | grep ovn1foo | grep PENDING
    hyperve network peer create ovn2 ovn2foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer ls ovn1 --project=prj-ovn1 | grep ovn1foo | grep CREATED
    hyperve network peer ls ovn2 --project=prj-ovn2 | grep ovn2foo | grep CREATED

    # Check networks show as in use by peered network.
    hyperve network show ovn1 --project=prj-ovn1 | grep ovn2
    hyperve network show ovn2 --project=prj-ovn2 | grep ovn1

    # Check network delete is protected by peer usage.
    ! hyperve network delete ovn1 --project=prj-ovn1 || false
    ! hyperve network delete ovn2 --project=prj-ovn2 || false

    # Delete peering.
    hyperve network peer delete ovn1 ovn1foo --project=prj-ovn1
    hyperve network peer ls ovn2 --project=prj-ovn2 | grep ovn2foo | grep ERRORED
    ! hyperve network show ovn1 --project=prj-ovn1 | grep ovn2 || false
    ! hyperve network show ovn2 --project=prj-ovn2 | grep ovn1 || false

    # Launch instance in each network (with one having NIC routes from uplink).
    hyperve init "${instanceImage}" ovn1 -n ovn1 -s "${poolName}" --project=prj-ovn1
    hyperve config device set ovn1 eth0 --project=prj-ovn1 \
        ipv4.routes=198.51.100.1/32 \
        ipv6.routes=2001:db8:1:2::1/128 \
        ipv4.routes.external=198.51.100.2/32 \
        ipv6.routes.external=2001:db8:1:2::2/128
    hyperve start ovn1 --project=prj-ovn1
    hyperve launch "${instanceImage}" ovn2 -n ovn2 -s "${poolName}" --project=prj-ovn2

    # Add IPs from routes to ovn1 instance.
    sleep 2
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 198.51.100.1/32 dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 198.51.100.2/32 dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 2001:db8:1:2::1/128 dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 2001:db8:1:2::2/128 dev eth0

    # Test that pinging internal addresses between networks doesn't work without peering.
    sleep 5
    ! hyperve exec ovn1 --project=prj-ovn1 -- ping -c1 -4 -w5 "${ovn2NetIPv4}" || false
    ! hyperve exec ovn1 --project=prj-ovn1 -- ping -c1 -6 -w5 "${ovn2NetIPv6}" || false
    ! hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 198.51.100.1 || false
    ! hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 2001:db8:1:2::1 || false

    # Test that pinging external addresses between networks does worth without peering (goes via uplink).
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 198.51.100.2
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 2001:db8:1:2::2

    # Remove routes on uplink manually to purposefully break uplink routing of external routes.
    ip -4 r del 198.51.100.0/24 dev hypervebr0
    ip -6 r del 2001:db8:1:2::/64 dev hypervebr0

    # Test that pinging external addresses between networks doesn't worth via uplink with removed routes.
    ! hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 198.51.100.2 || false
    ! hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 2001:db8:1:2::2 || false

    # Now setup peering again.
    hyperve network peer create ovn1 ovn1foo prj-ovn2/ovn2 --project=prj-ovn1
    ! hyperve network peer create ovn2 ovn2foo prj-ovn1/ovn1 --project=prj-ovn2 || false # Detect old peering entry exists.
    hyperve network peer delete ovn2 ovn2foo --project=prj-ovn2 # Delete old peering entry.
    hyperve network peer create ovn2 ovn2foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer ls ovn2 --project=prj-ovn2 | grep ovn2foo | grep CREATED

    # Check peering one network with several networks.
    hyperve network create ovn3 --type=ovn network=hypervebr0 --project=prj-ovn2
    hyperve network create ovn4 --type=ovn network=hypervebr0 --project=prj-ovn2
    hyperve network peer create ovn3 ovn3foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer create ovn1 ovn1bar prj-ovn2/ovn3 --project=prj-ovn1
    hyperve network peer create ovn4 ovn4foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer create ovn1 ovn1baz prj-ovn2/ovn4 --project=prj-ovn1
    hyperve network peer ls ovn3 --project=prj-ovn2 | grep ovn3foo | grep CREATED
    hyperve network peer ls ovn4 --project=prj-ovn2 | grep ovn4foo | grep CREATED

    # Check deleting a peer only deactivates its own mutual peer.
    hyperve network peer delete ovn1 ovn1bar --project=prj-ovn1
    hyperve network peer ls ovn3 --project=prj-ovn2 | grep ovn3foo | grep ERRORED
    hyperve network peer ls ovn4 --project=prj-ovn2 | grep ovn4foo | grep CREATED
    hyperve network peer ls ovn2 --project=prj-ovn2 | grep ovn2foo | grep CREATED
    hyperve network peer delete ovn1 ovn1baz --project=prj-ovn1
    hyperve network peer delete ovn3 ovn3foo --project=prj-ovn2
    hyperve network peer delete ovn4 ovn4foo --project=prj-ovn2

    # Check completing a peering while several peers are pending on the same network.
    hyperve network peer create ovn3 ovn3foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer create ovn4 ovn4foo prj-ovn1/ovn1 --project=prj-ovn2
    hyperve network peer create ovn1 ovn1bar prj-ovn2/ovn3 --project=prj-ovn1
    hyperve network peer ls ovn3 --project=prj-ovn2 | grep ovn3foo | grep CREATED
    hyperve network peer ls ovn4 --project=prj-ovn2 | grep ovn4foo | grep PENDING
    hyperve network peer delete ovn1 ovn1bar --project=prj-ovn1
    hyperve network peer delete ovn3 ovn3foo --project=prj-ovn2
    hyperve network peer delete ovn4 ovn4foo --project=prj-ovn2
    hyperve network delete ovn3 --project=prj-ovn2
    hyperve network delete ovn4 --project=prj-ovn2

    # Test that pinging now works between networks.
    sleep 5

    # Ping gateways on each peer endpoint.
    hyperve exec ovn1 --project=prj-ovn1 -- ping -c1 -4 -w5 "${ovn2NetIPv4}"
    hyperve exec ovn1 --project=prj-ovn1 -- ping -c1 -6 -w5 "${ovn2NetIPv6}"
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 "${ovn1NetIPv4}"
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 "${ovn1NetIPv6}"

    # Ping internal and external NIC route addresses over peer connection.
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 198.51.100.1
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 2001:db8:1:2::1
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -4 -w5 198.51.100.2
    hyperve exec ovn2 --project=prj-ovn2 -- ping -c1 -6 -w5 2001:db8:1:2::2

    # Check address set entries added for running instances.
    ovn-nbctl list address_set | grep -F 198.51.100.1/32
    ovn-nbctl list address_set | grep -F 2001:db8:1:2::1/128
    ovn-nbctl list address_set | grep -F 198.51.100.2/32
    ovn-nbctl list address_set | grep -F 2001:db8:1:2::2/128

    # Check address set entries deleted for instance NIC when stopped and added when started again.
    hyperve stop -f ovn1 --project=prj-ovn1
    ! ovn-nbctl list address_set | grep -F 198.51.100.1/32 || false
    ! ovn-nbctl list address_set | grep -F 2001:db8:1:2::1/128 || false
    ! ovn-nbctl list address_set | grep -F 198.51.100.2/32 || false
    ! ovn-nbctl list address_set | grep -F 2001:db8:1:2::2/128 || false
    hyperve start ovn1 --project=prj-ovn1
    ovn-nbctl list address_set | grep -F 198.51.100.1/32
    ovn-nbctl list address_set | grep -F 2001:db8:1:2::1/128
    ovn-nbctl list address_set | grep -F 198.51.100.2/32
    ovn-nbctl list address_set | grep -F 2001:db8:1:2::2/128

    # Check security policies prevent spoofed packets using peer connection.
    sleep 5
    ovn1NICIPv4="$(hyperve list ovn1 -c4 --format=csv --project=prj-ovn1 | cut -d' ' -f1)"
    ovn1NICIPv6="$(hyperve list ovn1 -c6 --format=csv --project=prj-ovn1 | cut -d' ' -f1)"
    ovn2NICIPv4="$(hyperve list ovn2 -c4 --format=csv --project=prj-ovn2 | cut -d' ' -f1)"
    ovn2NICIPv6="$(hyperve list ovn2 -c6 --format=csv --project=prj-ovn2 | cut -d' ' -f1)"

    # Install tcpdump and check we can detect ICMP packets coming to the ovn2 instance from ovn1 instance when
    # pinging the allowed addresses.
    hyperve exec ovn2 --project=prj-ovn2 -- apt-get update
    hyperve exec ovn2 --project=prj-ovn2 -- apt-get install --no-install-recommends --yes tcpdump
    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -4 -w5 "${ovn2NICIPv4}" || true &
    pingPID=$!
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp and src "${ovn1NICIPv4}" -q -c 1 > /dev/null
    wait "${pingPID}"

    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -6 -w5 "${ovn2NICIPv6}" || true &
    pingPID=$!
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp6 and src "${ovn1NICIPv6}" -q -c 1 > /dev/null
    wait "${pingPID}"

    # Now reconfigure ovn1's IP address inside the instance to an unknown IP and try pinging ovn2.
    # Check that the security policies prevent those ICMP packets from reaching ovn2 instance.
    # Disable DHCP client and SLAAC acceptance so we don't get automatic IPs added.
    hyperve exec ovn1 --project=prj-ovn1 -- rm /etc/systemd/network/eth0.network
    hyperve exec ovn1 --project=prj-ovn1 -- systemctl stop systemd-networkd
    hyperve exec ovn1 --project=prj-ovn1 -- systemctl mask systemd-networkd
    hyperve exec ovn1 --project=prj-ovn1 -- sysctl net.ipv6.conf.eth0.accept_ra=0
    hyperve exec ovn1 --project=prj-ovn1 -- sysctl net.ipv6.conf.eth0.autoconf=0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a flush dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 198.51.100.3/32 dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a add 2001:db8:1:2::3/128 dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip a
    sleep 2
    hyperve exec ovn1 --project=prj-ovn1 -- ip -4 r add "${ovn1NetIPv4}" dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip -4 r del default || true
    hyperve exec ovn1 --project=prj-ovn1 -- ip -4 r add default via "${ovn1NetIPv4}" dev eth0 src 198.51.100.3
    hyperve exec ovn1 --project=prj-ovn1 -- ip -6 r add "${ovn1NetIPv6}" dev eth0
    hyperve exec ovn1 --project=prj-ovn1 -- ip -6 r del default || true
    hyperve exec ovn1 --project=prj-ovn1 -- ip -6 r add default via "${ovn1NetIPv6}" dev eth0 src 2001:db8:1:2::3
    hyperve exec ovn1 --project=prj-ovn1 -- ip -4 r
    hyperve exec ovn1 --project=prj-ovn1 -- ip -6 r

    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -4 -w5 "${ovn2NICIPv4}" || true &
    pingPID=$!
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp and src 198.51.100.3 -q -c 1 > /dev/null || false
    wait "${pingPID}"

    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -6 -w5 "${ovn2NICIPv6}" || true &
    pingPID=$!
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp6 and src 2001:db8:1:2::3 -q -c 1 > /dev/null || false
    wait "${pingPID}"

    # Clear all security rules and check spoofed packets are received to prove the security rules were working.
    ovn-nbctl lr-list
    ovn1NetID=$(hyperve admin sql global "select id from networks where name = 'ovn1'" | grep -Po '\d+')
    ovn2NetID=$(hyperve admin sql global "select id from networks where name = 'ovn2'" | grep -Po '\d+')

    ovn-nbctl lr-policy-del "hyperve-net${ovn1NetID}-lr"
    ovn-nbctl lr-policy-del "hyperve-net${ovn2NetID}-lr"

    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -4 -w5 "${ovn2NICIPv4}" || true &
    pingPID=$!
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp and src 198.51.100.3 -q -c 1 > /dev/null
    wait "${pingPID}"

    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -6 -w5 "${ovn2NICIPv6}" || true &
    pingPID=$!
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp6 and src 2001:db8:1:2::3 -q -c 1 > /dev/null
    wait "${pingPID}"

    # Check changing the network's subnet is reflected in the address sets and peering routes and the old subnets
    # are removed.
    hyperve delete -f ovn1 --project=prj-ovn1 # Remove as we cleared its DHCP config.
    hyperve network set ovn1 ipv4.address=192.0.2.1/24 ipv6.address=2001:db8:1:1::1/64 --project=prj-ovn1
    hyperve launch "${instanceImage}" ovn1 -n ovn1 -s "${poolName}" --project=prj-ovn1
    sleep 5
    ovn1NICIPv4="$(hyperve list ovn1 -c4 --format=csv --project=prj-ovn1 | cut -d' ' -f1)"
    ovn1NICIPv6="$(hyperve list ovn1 -c6 --format=csv --project=prj-ovn1 | cut -d' ' -f1)"
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -4 -w5 "${ovn1NICIPv4}"
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -6 -w5 "${ovn1NICIPv6}"

    # Check external ingress spoof protection.
    # Setup ovn1's IP on the external bridge, with a spoofed route source address and confirm no spoofed packets
    # reach ovn2's NIC.
    ovn2IPv4="$(hyperve network get ovn2 volatile.network.ipv4.address --project=prj-ovn2)"
    ovn2IPv6="$(hyperve network get ovn2 volatile.network.ipv6.address --project=prj-ovn2)"

    ip a add "${ovn1NICIPv4}/32" dev hypervebr0
    ip a add "${ovn1NICIPv6}/128" dev hypervebr0 nodad
    ip -4 r add "${ovn2NICIPv4}/32" via "${ovn2IPv4}" dev hypervebr0 src "${ovn1NICIPv4}"
    ip -6 r add "${ovn2NICIPv6}/128" via "${ovn2IPv6}" dev hypervebr0 src "${ovn1NICIPv6}"

    ping -4 -w5 "${ovn2NICIPv4}" || true &
    pingPID=$!
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp and src "${ovn1NICIPv4}" -q -c 1 > /dev/null || false
    wait "${pingPID}"

    ping -6 -w5 "${ovn2NICIPv6}" || true &
    pingPID=$!
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- timeout 5s tcpdump -i eth0 -nn icmp6 and src "${ovn1NICIPv6}" -q -c 1 > /dev/null || false
    wait "${pingPID}"

    # Remove spoofed IPs and routes, and check can ping the instance NIC externally using non-spoofed IP.
    ip a del "${ovn1NICIPv4}/32" dev hypervebr0
    ip a del "${ovn1NICIPv6}/128" dev hypervebr0
    ip -4 r replace "${ovn2NICIPv4}/32" via "${ovn2IPv4}" dev hypervebr0
    ip -6 r replace "${ovn2NICIPv6}/128" via "${ovn2IPv6}" dev hypervebr0
    ping -c1 -4 -w5 "${ovn2NICIPv4}"
    ping -c1 -6 -w5 "${ovn2NICIPv6}"
    ip -4 r del "${ovn2NICIPv4}/32" via "${ovn2IPv4}" dev hypervebr0
    ip -6 r del "${ovn2NICIPv6}/128" via "${ovn2IPv6}" dev hypervebr0

    # ACLs referencing peers.
    hyperve network acl create ovn1 --project=prj-ovn1
    hyperve config device set ovn1 eth0 security.acls=ovn1 --project=prj-ovn1
    ! hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -4 -w5 "${ovn2NICIPv4}" || false
    ! hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -6 -w5 "${ovn2NICIPv6}" || false
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -4 -w5 "${ovn1NICIPv4}" || false
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -6 -w5 "${ovn1NICIPv6}" || false

    hyperve network acl rule add ovn1 egress destination=@ovn1/ovn1foo action=allow --project=prj-ovn1
    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -4 -w5 "${ovn2NICIPv4}"
    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -6 -w5 "${ovn2NICIPv6}"
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -4 -w5 "${ovn1NICIPv4}" || false
    ! hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -6 -w5 "${ovn1NICIPv6}" || false

    hyperve network acl rule add ovn1 ingress source=@ovn1/ovn1foo action=allow state=logged --project=prj-ovn1
    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -4 -w5 "${ovn2NICIPv4}"
    hyperve exec ovn1 -T -n --project=prj-ovn1 -- ping -c1 -6 -w5 "${ovn2NICIPv6}"
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -4 -w5 "${ovn1NICIPv4}"
    hyperve exec ovn2 -T -n --project=prj-ovn2 -- ping -c1 -6 -w5 "${ovn1NICIPv6}"

    # Check that acl rule for ovn ingress has all the expected values
    hyperve network acl show-log ovn1 --project=prj-ovn1 | while IFS= read -r logline; do
      proto=$(echo "$logline" | jq -r '.proto')
      src=$(echo "$logline" | jq -r '.src')
      dst=$(echo "$logline" | jq -r '.dst')
      icmp_type=$(echo "$logline" | jq -r '.icmp_type')
      icmp_code=$(echo "$logline" | jq -r '.icmp_code')
      action=$(echo "$logline" | jq -r '.action')

      [ "$action" = "allow" ] || false

      if [ "$proto" = "icmp" ]; then
        # IPv4 ping from ovn2 to ovn1 allowed
        [ "$src" = "${ovn2NICIPv4}" ] || false
        [ "$dst" = "${ovn1NICIPv4}" ] || false
        [ "$icmp_type" = "8" ] || false
        [ "$icmp_code" = "0" ] || false
      elif [ "$proto" = "icmp6" ]; then
        # IPv6 ping from ovn2 to ovn1 allowed
        [ "$src" = "${ovn2NICIPv6}" ] || false
        [ "$dst" = "${ovn1NICIPv6}" ] || false
        [ "$icmp_type" = "128" ] || false
        [ "$icmp_code" = "0" ] || false
      fi
    done

    # Check cannot add an ACL to a network NIC that references a peer connection from another network.
    hyperve network create ovn1b --type=ovn network=hypervebr0 --project=prj-ovn1
    ! hyperve network set ovn1b security.acls=ovn1 --project=prj-ovn1 || false
    hyperve network delete ovn1b --project=prj-ovn1

    # Cleanup instances.
    hyperve delete -f ovn1 --project=prj-ovn1
    hyperve delete -f ovn2 --project=prj-ovn2

    # Check cannot delete peer used by ACL.
    ! hyperve network peer delete ovn1 ovn1foo --project=prj-ovn1 || false

    # Check forced project deletion handles the ACL, peer and network.
    echo yes | hyperve project delete -f prj-ovn1
    hyperve network peer ls ovn2 --project=prj-ovn2 | grep ovn2foo | grep ERRORED

    # Cleanup.
    echo yes | hyperve project delete -f prj-ovn2
    hyperve network delete hypervebr0
}

test_network_ovn_cluster_retry() {
    # shellcheck disable=SC2039,SC3043,SC2034
    local HYPERVE_DIR

    if ! network_ovn_supported; then
        return
    fi

    setup_clustering_bridge
    prefix="inc$$"
    bridge="${prefix}"

    setup_clustering_netns 1
    HYPERVE_ONE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_ONE_DIR}"
    ns1="${prefix}1"
    spawn_hyperve_and_bootstrap_cluster "${ns1}" "${bridge}" "${HYPERVE_ONE_DIR}" "${HYPERVE_BACKEND}"
    cert=$(sed ':a;N;$!ba;s/\n/\n\n/g' "${HYPERVE_ONE_DIR}/cluster.crt")

    setup_clustering_netns 2
    HYPERVE_TWO_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_TWO_DIR}"
    ns2="${prefix}2"
    spawn_hyperve_and_join_cluster "${ns2}" "${bridge}" "${cert}" 2 1 "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}" "${HYPERVE_BACKEND}"

    setup_clustering_netns 3
    HYPERVE_THREE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_THREE_DIR}"
    ns3="${prefix}3"
    spawn_hyperve_and_join_cluster "${ns3}" "${bridge}" "${cert}" 3 1 "${HYPERVE_THREE_DIR}" "${HYPERVE_ONE_DIR}" "${HYPERVE_BACKEND}"

    # New OVN network and uplink for load balancers and forwards.
    uplink="${prefix}up"
    ovnnet="${prefix}lst"
    for member in node1 node2 node3; do
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${uplink}" --type=bridge --target="${member}"
    done

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${uplink}" --type=bridge ipv4.address=10.10.10.1/24 ipv4.nat=false ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 ipv4.ovn.ranges=10.10.10.200-10.10.10.254 ipv4.routes=198.51.100.0/24 ipv6.address=none

    # Have their sysfs member can't see a new uplink OVS bridge appear in host: create it for them.
    uplink_id=$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin sql global "SELECT id FROM networks WHERE name='${uplink}'" --format=csv)
    ovs-vsctl --if-exists del-br "hyperveovn${uplink_id}" -- add-br "hyperveovn${uplink_id}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${ovnnet}" --type=ovn network="${uplink}" ipv4.address=10.10.11.1/24 ipv4.nat=true ipv6.address=none

    # Create a second parent and a child network so we can test reparenting when a member is down.
    parent2="${prefix}p2"
    child="${prefix}ch"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${parent2}" --type=ovn network="${uplink}" ipv4.address=10.10.12.1/24 ipv4.nat=true ipv6.address=none
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${child}" --type=ovn parent="${ovnnet}" ipv4.address=198.51.100.129/25 ipv4.nat=false ipv6.address=none
    parent2_id=$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin sql global "SELECT id FROM networks WHERE name='${parent2}'" --format=csv)
    child_id=$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin sql global "SELECT id FROM networks WHERE name='${child}'" --format=csv)

    # Unpack the test image on the third member, its image volume is left behind while offline.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" ensure_import_testimage
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c-img --target node3 --no-profiles -s data
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete c-img
    if [ "${HYPERVE_BACKEND}" != "dir" ]; then
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume list data type=image -c tnL --format csv | grep -c ",node3$" | grep -xF 1
    fi

    # Shutdown the third member and wait for it to be detected as offline.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set cluster.offline_threshold 11
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve admin shutdown
    sleep 12
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster show node3 | grep -q "status: Offline"

    # Creation, Deletion and Update for forwards and load balancers work while a member is offline.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network forward create "${ovnnet}" 198.51.100.1 target_address=10.10.11.2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network forward set "${ovnnet}" 198.51.100.1 target_address=10.10.11.3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network forward create "${ovnnet}" 198.51.100.2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network forward delete "${ovnnet}" 198.51.100.2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer create "${ovnnet}" 198.51.100.3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer backend add "${ovnnet}" 198.51.100.3 b1 10.10.11.2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer port add "${ovnnet}" 198.51.100.3 tcp 80 b1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer create "${ovnnet}" 198.51.100.4
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer delete "${ovnnet}" 198.51.100.4
    ovn-nbctl --bare --columns=vips list load_balancer | tr -d '"' | grep -xF "198.51.100.1=10.10.11.3"
    ovn-nbctl --bare --columns=vips list load_balancer | tr -d '"' | grep -xF "198.51.100.3:80=10.10.11.2:80"

    # OVN network updates but uplink settings work when a member is down.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network set "${ovnnet}" dns.domain=offline.test
    ovn-nbctl --bare --columns=options list dhcp_options | grep -F 'domain_name="offline.test"'
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network set "${ovnnet}" network=none 2>&1 | grep -q "is down"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network get "${ovnnet}" network | grep -xF "${uplink}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network set "${child}" parent="${parent2}"
    [ "$(ovn-nbctl --bare --columns=name list logical_router_port | grep -E "lrp-int-net${child_id}$")" = "hyperve-net${parent2_id}-lr-lrp-int-net${child_id}" ]

    # Image deletion and lease or ACL log collection skip the offline member.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve image delete testimage
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network list-leases "${uplink}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network acl create "${prefix}acl"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network acl show-log "${prefix}acl"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network acl delete "${prefix}acl"

    # Creation fails while a member is offline and leaves the network errored.
    net="${bridge}-ovn"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn network=none bridge.mtu=1442 ipv4.address=192.0.2.1/24 ipv4.nat=false ipv6.address=none 2>&1 | grep -q "is down"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network show "${net}" | grep -xF "status: Errored"

    # Retrying reaches the partial creation checks rather than failing on the member records.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn ipv4.address=192.0.3.1/24 2>&1 | grep -q "Please do not specify any global config"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=bridge 2>&1 | grep -q "doesn't match type"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn 2>&1 | grep -q "is down"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${net}" 2>&1 | grep -q "is down"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network get "${net}" ipv4.address | grep -xF "192.0.2.1/24"

    # Once the member is back, retrying completes the creation with the stored config.
    respawn_hyperve_cluster_member "${ns3}" "${HYPERVE_THREE_DIR}"

    # The restarted member prunes the image volume of the deleted image.
    for _ in $(seq 30); do
        if [ "$(HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve storage volume list data type=image -c tnL --format csv | grep -c ",node3$")" = "0" ]; then
            break
        fi

        sleep 1
    done

    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve storage volume list data type=image -c tnL --format csv | grep -c ",node3$" | grep -xF 0
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network forward get "${ovnnet}" 198.51.100.1 target_address | grep -xF "10.10.11.3"
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network load-balancer show "${ovnnet}" 198.51.100.3 | grep -F "target_address: 10.10.11.2"
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network get "${ovnnet}" dns.domain | grep -xF "offline.test"
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network get "${child}" parent | grep -xF "${parent2}"

    # Ensure the online member refresh BGP prefixes when notified, and down member rebuilt them on startup.
    nexthop=$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network get "${parent2}" volatile.network.ipv4.address)
    for dir in "${HYPERVE_TWO_DIR}" "${HYPERVE_THREE_DIR}"; do
        HYPERVE_DIR="${dir}" hyperve query /internal/debug/bgp | jq -e '[.prefixes[].prefix] | index("198.51.100.1/32") and index("198.51.100.3/32") and (index("198.51.100.2/32") | not) and (index("198.51.100.4/32") | not)'
        HYPERVE_DIR="${dir}" hyperve query /internal/debug/bgp | jq -e --arg nexthop "${nexthop}" '[.prefixes[] | select(.prefix == "198.51.100.128/25")] | length == 1 and .[0].nexthop == $nexthop'
    done

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network show "${net}" | grep -xF "status: Created"
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network show "${net}" | grep -xF "status: Created"
    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve network get "${net}" ipv4.address | grep -xF "192.0.2.1/24"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn 2>&1 | grep -q "already created"

    # Deletion cleans up OVN and allows the name to be reused.
    net_id=$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin sql global "SELECT id FROM networks WHERE name='${net}'" --format=csv)
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${net}"
    ! ovn-nbctl lr-list | grep -F "hyperve-net${net_id}-" || false
    ! ovn-nbctl ls-list | grep -F "hyperve-net${net_id}-" || false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network create "${net}" --type=ovn network=none bridge.mtu=1442 ipv4.address=192.0.3.1/24 ipv4.nat=false ipv6.address=none
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network show "${net}" | grep -xF "status: Created"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${net}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network forward delete "${ovnnet}" 198.51.100.1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network load-balancer delete "${ovnnet}" 198.51.100.3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${child}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${parent2}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${ovnnet}"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve network delete "${uplink}"
    ovs-vsctl --if-exists del-br "hyperveovn${uplink_id}"

    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve admin shutdown
    HYPERVE_DIR="${HYPERVE_TWO_DIR}" hyperve admin shutdown
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin shutdown
    sleep 0.5
    rm -f "${HYPERVE_THREE_DIR}/unix.socket"
    rm -f "${HYPERVE_TWO_DIR}/unix.socket"
    rm -f "${HYPERVE_ONE_DIR}/unix.socket"

    teardown_clustering_netns
    teardown_clustering_bridge

    kill_hyperve "${HYPERVE_ONE_DIR}"
    kill_hyperve "${HYPERVE_TWO_DIR}"
    kill_hyperve "${HYPERVE_THREE_DIR}"
}

test_network_ovn_dhcp_reservation() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network.
    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true

    sleep 2
    hyperve network list | grep ovn1

    # Check there are no dns records entries and only the gateway IP is reserved.
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "0" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254"')" = "1" ] || false

    # Create instance and check empty DNS record entry is created (showing successfully adding a NIC).
    hyperve init "${instanceImage}" u1 -s "${poolName}" -n ovn1
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "1" ] || false

    # Check specifying a static IP is added to DHCP reservations.
    hyperve config device set u1 eth0 ipv4.address=10.10.11.200
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.200"')" = "1" ] || false

    # Check changing static IP is reflected in DHCP reservations.
    hyperve config device set u1 eth0 ipv4.address=10.10.11.2
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.2"')" = "1" ] || false

    # Launch new dynamic IP instance and check its not allocated the reserved IP.
    hyperve launch "${instanceImage}" u2 -s "${poolName}" -n ovn1
    sleep 10
    hyperve list
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    [ "${U2_IPV4}" != "10.10.11.2" ] || false
    hyperve delete -f u2

    # Copy instance with static IP so it creates an IP conflict.
    hyperve copy u1 u2

    # Check neither instances are allowed to start.
    ! hyperve start u1 || false
    ! hyperve start u2 || false

    # Check there is only 1 DNS record entry and only 1 reserved instance IP.
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "1" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.2"')" = "1" ] || false

    # Delete the new copy which caused the conflict and check the DNS record entry and reserved IP for the original
    # instance is left alone.
    hyperve delete -f u2
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "1" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.2"')" = "1" ] || false

    # Create conflict again, but this time delete the original instance.
    hyperve copy u1 u2
    hyperve delete -f u1
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "0" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.2"')" = "1" ] || false

    # Check that starting the instance copy creates the missing DNS record entry.
    hyperve start u2
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "1" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254 10.10.11.2"')" = "1" ] || false

    # Check that deleting the instance copy after successful start removes the DNS record entry and IP allocation.
    hyperve delete -f u2
    [ "$(ovn-nbctl list dns | grep -Fc 'records')" = "0" ] || false
    [ "$(ovn-nbctl list logical_switch | grep -Fc 'exclude_ips="10.10.11.1 10.10.11.254"')" = "1" ] || false

    hyperve network delete ovn1
    hyperve network delete hypervebr0
}

test_network_ovn_nested_vlan() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network.
    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true \
        ipv6.dhcp.stateful=true

    sleep 2
    hyperve network list | grep ovn1
    hyperve launch "${instanceImage}" u1 -s "${poolName}" -n ovn1 -c security.nesting=true

    # Add nested NICs to u1.
    hyperve config device add u1 eth1 nic \
        network=ovn1 \
        nested=eth0 \
        vlan=1 \
        ipv4.address=10.10.11.10 \
        ipv6.address=fd42:4242:4242:1011::10

    eth1MAC="$(hyperve config get u1 volatile.eth1.hwaddr)"

    hyperve config device add u1 eth2 nic \
        network=ovn1 \
        nested=eth0 \
        vlan=2 \
        ipv4.address=10.10.11.11 \
        ipv6.address=fd42:4242:4242:1011::11

    eth2MAC="$(hyperve config get u1 volatile.eth2.hwaddr)"

    hyperve launch "${instanceImage}" u2 -s "${poolName}" -n ovn1

    # Configure nested VLAN 1 inside u1 in a network namespace.
    hyperve exec u1 -- ip link add link eth0 name eth0.1 address "${eth1MAC}" type vlan id 1
    hyperve exec u1 -- ip netns add vlan_nesting1
    hyperve exec u1 -- ip link set eth0.1 netns vlan_nesting1
    hyperve exec u1 -- ip netns exec vlan_nesting1 ip link set lo up
    hyperve exec u1 -- ip netns exec vlan_nesting1 ip address add 10.10.11.10/24 dev eth0.1
    hyperve exec u1 -- ip netns exec vlan_nesting1 ip address add fd42:4242:4242:1011::10/64 dev eth0.1 nodad
    hyperve exec u1 -- ip netns exec vlan_nesting1 ip link set eth0.1 up

    # Configure nested VLAN 2 inside u1 in a network namespace.
    hyperve exec u1 -- ip link add link eth0 name eth0.2 address "${eth2MAC}" type vlan id 2
    hyperve exec u1 -- ip netns add vlan_nesting2
    hyperve exec u1 -- ip link set eth0.2 netns vlan_nesting2
    hyperve exec u1 -- ip netns exec vlan_nesting2 ip link set lo up
    hyperve exec u1 -- ip netns exec vlan_nesting2 ip address add 10.10.11.11/24 dev eth0.2
    hyperve exec u1 -- ip netns exec vlan_nesting2 ip address add fd42:4242:4242:1011::11/64 dev eth0.2 nodad
    hyperve exec u1 -- ip netns exec vlan_nesting2 ip link set eth0.2 up

    sleep 5
    hyperve ls
    hyperve exec u1 -- ip netns exec vlan_nesting1 ip address
    hyperve exec u1 -- ip netns exec vlan_nesting2 ip address

    # Check nested VLAN NICs are pingable from parent instance.
    hyperve exec u1 -- ping -c1 -4 -w5 10.10.11.10
    hyperve exec u1 -- ping -c1 -6 -w5 fd42:4242:4242:1011::10
    hyperve exec u1 -- ping -c1 -4 -w5 10.10.11.11
    hyperve exec u1 -- ping -c1 -6 -w5 fd42:4242:4242:1011::11

    # Check nested VLAN 2 NIC is pingable from VLAN 1 namespace.
    hyperve exec u1 -- ip netns exec vlan_nesting1 ping -c1 -4 -w5 10.10.11.11
    hyperve exec u1 -- ip netns exec vlan_nesting1 ping -c1 -6 -w5 fd42:4242:4242:1011::11

    # Check nested VLAN NICs are pingable from a different instance on the same network.
    hyperve exec u2 -- ping -c1 -4 -w5 10.10.11.10
    hyperve exec u2 -- ping -c1 -6 -w5 fd42:4242:4242:1011::10
    hyperve exec u2 -- ping -c1 -4 -w5 10.10.11.11
    hyperve exec u2 -- ping -c1 -6 -w5 fd42:4242:4242:1011::11

    hyperve delete -f u1 u2
    hyperve network delete ovn1
    hyperve network delete hypervebr0
}

test_network_ovn_acl() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    # Create uplink network with a special DNS record hypervebr0.test pointing to the bridge addresses.
    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254 \
        raw.dnsmasq='host-record=hypervebr0.test,10.10.10.1,fd42:4242:4242:1010::1'

    # Create an ACL that allows ICMPv4 and ICMPv6 ping to hypervebr0 IP.
    hyperve network acl create hypervebr0-ping
    hyperve network acl rule add hypervebr0-ping egress action=allow protocol=icmp4 destination=10.10.10.1/32
    hyperve network acl rule add hypervebr0-ping egress action=allow protocol=icmp6 destination=fd42:4242:4242:1010::1/128

    # Don't expect any OVN port groups to be created yet.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 0

    # Create OVN network with ACL, but without specifying uplink parent network (check default selection works).
    hyperve network create ovn0 --type=ovn \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true \
        security.acls=hypervebr0-ping

    ! hyperve network acl delete hypervebr0-ping || false # Can't delete ACL while in use.

    # Expect 7 HyperVE related port groups to exist (network port group, ACL port group, and per-ACL-per-network port groups).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    # Delete network to clean up OVN ACL port group.
    hyperve network delete ovn0

    # Expect the unused OVN port groups to be cleaned up.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 0

    # Re-create network with no ACLS.
    hyperve network create ovn0 --type=ovn \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true

    # Expect 1 port group (the network port group) to exist.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 1

    # Assign ACL to OVN network.
    hyperve network set ovn0 security.acls=hypervebr0-ping

    # Expect 7 HyperVE related port groups to exist now its assigned (network port group, ACL port group, and per-ACL-per-network port groups).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    # Launch containers and check baseline services (DHCP, SLAAC, DNS) and hypervebr0-ping ACL.
    hyperve launch "${instanceImage}" c1 -n ovn0 -s "${poolName}"
    hyperve launch "${instanceImage}" c2 -n ovn0 -s "${poolName}"

    echo "==> Wait for addresses"
    sleep 10
    hyperve list

    # Check per-NIC ACL rules added.
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 4

    # Test ping to OVN router (baseline rules).
    hyperve exec c1 -- ping -c1 -w5 -4 10.10.11.1
    hyperve exec c1 -- ping -c1 -w5 -6 fd42:4242:4242:1011::1

    # Test ping to hypervebr0 IPs via DNS (baseline rules for DNS) and hypervebr0-ping ACL tests.
    hyperve exec c1 -- ping -c1 -w5 -4 hypervebr0.test
    hyperve exec c1 -- ping -c1 -w5 -6 hypervebr0.test

    # Add additional IPs to hypervebr0.
    ip a add 10.10.11.3/32 dev hypervebr0
    ip a add fd42:4242:4242:1010::2/128 dev hypervebr0 nodad
    ping -c1 -w5 -4 10.10.11.3
    ping -c1 -w5 -6 fd42:4242:4242:1010::2

    # Ping to additional IPs should be blocked.
    ! hyperve exec c1 -- ping -c1 -w5 -4 10.10.11.3 || false
    ! hyperve exec c1 -- ping -c1 -w5 -6 fd42:4242:4242:1010::2 || false

    # Ping to other instance should be blocked.
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false
    ! hyperve exec c1 -- ping -c1 -w5 -6 c2.hyperve || false

    # Check default rule action is reject (disable acl, install dig in c1, then re-enable acl).
    hyperve network unset ovn0 security.acls
    hyperve exec c1 -- apt-get update
    hyperve exec c1 -- apt-get install --no-install-recommends --yes dnsutils
    hyperve network set ovn0 security.acls=hypervebr0-ping
    sleep 2

    hyperve exec c1 -- dig @10.10.11.3 +tcp +timeout=1 hypervebr0.test | grep "refused"
    hyperve exec c1 -- dig @fd42:4242:4242:1010::2 +tcp +timeout=1 hypervebr0.test | grep "refused"
    hyperve exec c1 -- ping -c1 -w5 -4 10.10.11.3 | grep "Host Unreachable"
    hyperve exec c1 -- ping -c1 -w5 -6 fd42:4242:4242:1010::2 | grep "Administratively prohibited"

    # Check setting default rule action to drop takes effect.
    hyperve network set ovn0 security.acls.default.egress.action=drop
    hyperve exec c1 -- dig @10.10.11.3 +tcp +timeout=1 hypervebr0.test | grep "timed out"
    hyperve exec c1 -- dig @fd42:4242:4242:1010::2 +tcp +timeout=1 hypervebr0.test | grep "timed out"
    ! hyperve exec c1 -- ping -c1 -w5 -4 10.10.11.3 || false
    ! hyperve exec c1 -- ping -c1 -w5 -6 fd42:4242:4242:1010::2 || false

    # Check setting default rule action to reject takes effect. Same as if unspecified.
    hyperve network set ovn0 security.acls.default.egress.action=reject
    sleep 2
    hyperve exec c1 -- dig @10.10.11.3 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "refused"
    hyperve exec c1 -- dig @fd42:4242:4242:1010::2 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "refused"
    hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve | grep "Host Unreachable"
    hyperve exec c1 -- ping -c1 -w5 -6 c2.hyperve | grep "Administratively prohibited"

    # Test assigning same ACL to NIC directly and unassigning from network.
    hyperve config device set c1 eth0 security.acls=hypervebr0-ping
    hyperve network unset ovn0 security.acls

    # Check ACL port groups still exists.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    # Check only c1 has per-NIC ACL rules.
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 2
    hyperve config device unset c1 eth0 security.acls
    sleep 2

    # Check removing ACLs removes default per-NIC ACL rules.
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 0

    # Check assigning first ACL to a network adds per-NIC ACL rules to c1 and c2.
    hyperve network set ovn0 security.acls=hypervebr0-ping
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 4
    hyperve network set ovn0 security.acls.default.ingress.logged=true
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 2
    hyperve network set ovn0 security.acls.default.egress.logged=true
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 2
    hyperve network unset ovn0 security.acls
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 0
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 0
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 0
    hyperve config device set c1 eth0 security.acls=hypervebr0-ping
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 2
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 1
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 1
    hyperve network set ovn0 security.acls.default.ingress.logged=false
    hyperve network set ovn0 security.acls.default.egress.logged=false
    ovn-nbctl list acl | grep -c 'match.*instance.*eth0' | grep 2
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 0
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 0
    hyperve config device set c1 eth0 security.acls.default.ingress.logged=true
    hyperve config device set c1 eth0 security.acls.default.egress.logged=true
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 1
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 1
    hyperve network unset ovn0 security.acls.default.ingress.logged
    hyperve network unset ovn0 security.acls.default.egress.logged
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 1
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 1
    hyperve config device unset c1 eth0 security.acls.default.ingress.logged
    hyperve config device unset c1 eth0 security.acls.default.egress.logged
    ovn-nbctl list acl | grep -c 'name.*eth0-ingress' | grep 0
    ovn-nbctl list acl | grep -c 'name.*eth0-egress' | grep 0

    # Test c1's default ingress rule defaults to reject by querying from c2 (which now has no ACLs applied).
    hyperve exec c2 -- apt-get update
    hyperve exec c2 -- apt-get install --no-install-recommends --yes dnsutils
    hyperve exec c2 -- dig @c1.hyperve -4 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "refused"
    hyperve exec c2 -- dig @c1.hyperve -6 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "refused"
    hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve | grep "Host Unreachable"
    hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve | grep "Administratively prohibited"

    # Test c1's default ingress rule drop by querying from c2 (which now has no ACLs applied).
    hyperve config device set c1 eth0 security.acls.default.ingress.action=drop
    hyperve exec c2 -- dig @c1.hyperve -4 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "timed out"
    hyperve exec c2 -- dig @c1.hyperve -6 +tcp +timeout=1 -p 5053 hypervebr0.test | grep "timed out"
    ! hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve || false
    ! hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve || false

    # Test unassigning ACL from NIC and check OVN port group is cleaned up.
    hyperve config device unset c1 eth0 security.acls

    # Expect the unused OVN port group to be cleaned up after unassignment from NIC (leaving just network port group).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 1

    # Test assigning ACL to stopped instance NIC and check OVN port group isn't created until start time.
    hyperve stop -f c1
    hyperve config device set c1 eth0 security.acls=hypervebr0-ping

    # Don't expect any more OVN port groups to be created yet (just network port group).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 1

    hyperve start c1

    # Expect 7 HyperVE related port group to exist now its started (network port group, ACL port group, and per-ACL-per-network port groups).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    # Test delete instance and check unused OVN port group is cleaned up.
    hyperve delete -f c1

    # Expect the unused OVN port groups to be cleaned up (leaving just network port group)..
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 1

    # Create container with network assigned ACL and NIC specific ACL too. Check both sets of rules are applied.
    hyperve network set ovn0 ipv6.dhcp.stateful=true security.acls=hypervebr0-ping

    # Expect 7 HyperVE related port group to exist now its assigned (network port group, ACL port group, and per-ACL-per-network port groups).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    hyperve init "${instanceImage}" c1 -s "${poolName}" -n ovn0
    hyperve config device set c1 eth0 ipv4.address=10.10.11.2 ipv6.address=fd42:4242:4242:1011::2
    hyperve start c1

    echo "==> Wait for addresses"
    sleep 10
    hyperve list

    # Ping to c1 instance from c2 should be blocked.
    hyperve exec c2 -- resolvectl flush-caches # c1 has changed its address since last test.
    ! hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve || false
    ! hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve || false

    # Create new ACL to allow ingress ping, assign to NIC and test pinging static assigned IPs.
    hyperve network acl create ingress-ping
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp6

    # Expect 7 HyperVE related port group to exist as new ACL not assigned to anything yet.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    hyperve config device set c1 eth0 security.acls=ingress-ping

    # Expect 11 HyperVE related port group to exist now new ACL is assigned (will add new ACL port group and new per-ACL-per-network port groups).
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 13

    network_ovn_wait_ping c2 -- ping -c1 -w5 -4 10.10.11.2
    network_ovn_wait_ping c2 -- ping -c1 -w5 -6 fd42:4242:4242:1011::2

    # Test IP range rule.
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp4
    ! hyperve exec c2 -- ping -c1 -w5 -4 10.10.11.2 || false
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4 destination=10.10.10.1-10.10.11.2
    hyperve exec c2 -- ping -c1 -w5 -4 10.10.11.2
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp4 destination=10.10.10.1-10.10.11.2
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4 destination=10.10.10.1-10.10.11.1
    ! hyperve exec c2 -- ping -c1 -w5 -4 10.10.11.2 || false

    # Test address set subjects aren't treated as referenced ACLs.
    hyperve network address-set create pingset
    hyperve network address-set add pingset 10.10.11.2
    # shellcheck disable=2016
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4 destination='\$pingset'
    hyperve exec c2 -- ping -c1 -w5 -4 10.10.11.2
    ! ovn-nbctl --bare --column=name --format=csv find port_group | grep -q hyperve_acl0_ || false
    # shellcheck disable=2016
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp4 destination='\$pingset'
    hyperve network address-set delete pingset

    # Test ACL rule referencing our own ACL name as source in rule.
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp4 destination=10.10.10.1-10.10.11.1
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4 source=ingress-ping
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp6
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp6 source=ingress-ping

    ! hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve || false # Expect to fail as c2 isn't part of ingress-ping ACL group yet.
    ! hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve || false # Expect to fail as c2 isn't part of ingress-ping ACL group yet.

    hyperve config device set c2 eth0 security.acls=ingress-ping # Add c2 to ACL group.
    hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve
    hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve
    hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve
    hyperve exec c1 -- ping -c1 -w5 -6 c2.hyperve

    # Create empty ACL group and then update existing rule to reference that as source to check ping stops working.
    hyperve network acl create test-empty-group
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp4 source=ingress-ping
    hyperve network acl rule remove ingress-ping ingress action=allow protocol=icmp6 source=ingress-ping

    # Expect 11 HyperVE related port groups to exist as new one not assigned.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 13

    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp4 source=test-empty-group
    hyperve network acl rule add ingress-ping ingress action=allow protocol=icmp6 source=test-empty-group

    # Expect 18 HyperVE related port groups to exist as new one now used by ACL that is assigned.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 18

    ! hyperve exec c2 -- ping -c1 -w5 -4 c1.hyperve || false
    ! hyperve exec c2 -- ping -c1 -w5 -6 c1.hyperve || false
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false
    ! hyperve exec c1 -- ping -c1 -w5 -6 c2.hyperve || false

    # Clean up existing ACLs.
    hyperve network unset ovn0 security.acls
    hyperve network acl delete hypervebr0-ping
    hyperve config device unset c1 eth0 security.acls
    hyperve config device unset c2 eth0 security.acls
    hyperve network acl delete ingress-ping
    hyperve network acl delete test-empty-group

    # Check only network level port group exists.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 1

    # Test using external and internal reserved classifiers.
    hyperve network acl create icmp
    hyperve network set ovn0 security.acls=icmp
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 7

    # Test can't ping external uplink router IP or internal IPs.
    ! hyperve exec c1 -- ping -c1 -w5 -4 10.10.10.1 || false
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false

    # Allow external pings and test works and that internal ping still blocked (using deprecated subject).
    hyperve network acl rule add icmp egress destination='#external' action=allow protocol=icmp4
    hyperve exec c1 -- ping -c1 -w5 -4 10.10.10.1
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false
    hyperve network acl rule remove icmp egress destination='#external' action=allow protocol=icmp4

    # Allow external pings and test works and that internal ping still blocked (using current subject).
    hyperve network acl rule add icmp egress destination='@external' action=allow protocol=icmp4
    hyperve exec c1 -- ping -c1 -w5 -4 10.10.10.1
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false

    # Allow egress internal pings and test works (using deprecated subject).
    hyperve network acl rule add icmp egress destination='#internal' action=allow protocol=icmp4
    hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve
    hyperve network acl rule remove icmp egress destination='#internal' action=allow protocol=icmp4

    # Allow egress internal pings and test works (using current subject).
    hyperve network acl rule add icmp egress destination='@internal' action=allow protocol=icmp4
    hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve

    hyperve network acl rule remove icmp egress destination='@internal' action=allow protocol=icmp4
    ! hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve || false

    # Allow ingress internal pings and test works.
    hyperve network acl rule add icmp ingress source='@internal' action=allow protocol=icmp4
    hyperve exec c1 -- ping -c1 -w5 -4 c2.hyperve

    # Create new network with ingress ACL and check network port grpup and per-ACL-per-network are created.
    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.12.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1012::1/64 ipv6.nat=true \
        security.acls=icmp
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 9

    # Check per-ACL-per-network is removed when unassigning ACL.
    hyperve network unset ovn1 security.acls
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 8

    # Connect c2 to ovn1 with icmp ACL and check its created.
    hyperve stop -f c2
    hyperve config device set c2 eth0 network=ovn1 security.acls=icmp
    hyperve start c2
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 9

    # Connect c1 to ovn1 without any explicit ACLs.
    hyperve stop -f c1
    hyperve config device set c1 eth0 network=ovn1 ipv4.address= ipv6.address=
    hyperve start c1

    echo "==> Wait for addresses"
    sleep 10
    hyperve list

    # Check c2 can ping external.
    hyperve exec c2 -- ping -w5 -c1 -4 10.10.10.1

    # Check c1 can ping c2 even though its not part of the ACL (should be classified as internal anyway).
    hyperve exec c1 -- ping -w5 -c1 -4 c2.hyperve

    # Cleanup.
    hyperve delete -f c1
    hyperve delete -f c2
    hyperve network delete ovn0 --project default
    hyperve network delete ovn1 --project default

    # Expect all OVN port groups to be cleaned up.
    ovn-nbctl --bare --column=name --format=csv find port_group | grep -c hyperve | grep 0

    # Expect all OVN ACLs to be cleaned up.
    ovn-nbctl list acl | wc -l | grep 0

    hyperve network delete hypervebr0 --project default
    hyperve network acl delete icmp --project default
}

test_network_ovn_l3only() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254

    # Create OVN network.
    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true

    # Check that ipv3.l3only mode cannot be enabled if ipv6.dhcp is enabled and ipv6.dhcp.stateful is disabled.
    ! hyperve network set ovn1 ipv6.l3only=true || false

    # Enable ipv6.l3only mode with DHCPv6 disabled.
    hyperve network set ovn1 ipv6.dhcp=false ipv6.l3only=true

    # Enable l3only mode with stateful DHCPv6 enabled.
    hyperve network set ovn1 ipv6.dhcp=true ipv6.dhcp.stateful=true ipv4.l3only=true ipv6.l3only=true

    sleep 2
    hyperve network list | grep ovn1

    # Check internal router port is configured with single host subnet mask.
    [ "$(ovn-nbctl --format=csv --bare --columns=networks find logical_router_port | grep -cFx "10.10.11.1/32 fd42:4242:4242:1011::1/128" )" = "1" ]

    hyperve launch "${instanceImage}" u1 -s "${poolName}" -n ovn1
    hyperve launch "${instanceImage}" u2 -s "${poolName}" -n ovn1

    sleep 5
    hyperve ls

    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    U1_IPV6="$(hyperve list u1 -c6 --format=csv | cut -d' ' -f1)"
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"

    # Check IPs configured have single host subnet mask.
    hyperve exec u1 -- ip -4 address show dev eth0 | grep -F "${U1_IPV4}/32"
    hyperve exec u1 -- ip -6 address show dev eth0 | grep -F "${U1_IPV6}/128"

    # Check connectivity to other instance.
    hyperve exec u1 -- ping -c1 -w5 -4 "${U2_IPV4}"
    hyperve exec u1 -- ping -c1 -w5 -6 "${U2_IPV6}"

    # Check connectivity to router gateway.
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.11.1
    hyperve exec u1 -- ping -c1 -w5 -6 fd42:4242:4242:1011::1

    # Check connectivity to uplink gateway.
    hyperve exec u1 -- ping -c1 -4 -w5 10.10.10.1
    hyperve exec u1 -- ping -c1 -6 -w5 fd42:4242:4242:1010::1

    hyperve delete -f u1 u2
    hyperve network delete ovn1
    hyperve network delete hypervebr0
}

test_network_ovn_parent() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254 \
        ipv4.routes=10.10.13.0/24 \
        ipv6.address=fd42:4242:4242:1010::1/64 ipv6.nat=true \
        ipv6.ovn.ranges=fd42:4242:4242:1010::200-fd42:4242:4242:1010::254 \
        ipv6.routes=fd42:4242:4242:1013::/64

    # Create the parent network and two children sharing its logical router.
    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1011::1/64 ipv6.nat=true

    hyperve network create ovn2 --type=ovn parent=ovn1 \
        ipv4.address=10.10.12.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1012::1/64 ipv6.nat=true

    # A child can route natively while its sibling is NATed on the same router.
    hyperve network create ovn3 --type=ovn parent=ovn1 \
        ipv4.address=10.10.13.1/24 ipv4.nat=false \
        ipv6.address=fd42:4242:4242:1013::1/64 ipv6.nat=false

    sleep 2
    hyperve network list | grep ovn2

    echo "==> Check the children share the parent's logical router but keep their own switch"
    parentRouter="$(hyperve network info ovn1 | awk '/Logical router:/ {print $NF}')"
    [ -n "${parentRouter}" ]
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "${parentRouter}" ]
    [ "$(hyperve network info ovn3 | awk '/Logical router:/ {print $NF}')" = "${parentRouter}" ]

    parentSwitch="$(hyperve network info ovn1 | awk '/Logical switch:/ {print $NF}')"
    [ "$(hyperve network info ovn2 | awk '/Logical switch:/ {print $NF}')" != "${parentSwitch}" ]
    [ "$(hyperve network info ovn3 | awk '/Logical switch:/ {print $NF}')" != "$(hyperve network info ovn2 | awk '/Logical switch:/ {print $NF}')" ]

    echo "==> Check the shared router has one internal port per network"
    [ "$(ovn-nbctl --format=csv --bare --columns=name find logical_router_port | grep -cE "^${parentRouter}-lrp-int")" = "3" ]

    echo "==> Check only the NAT enabled networks have a SNAT rule"
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.11.0/24,snat"
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"
    ! ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.13.0/24,snat" || false

    echo "==> Check a child advertises the uplink's DNS servers, not its own router address"
    ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=10.10.12.0/24 | grep -F "dns_server={10.10.10.1}"
    ! ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=10.10.12.0/24 | grep -F "dns_server={10.10.12.1}" || false

    hyperve network set ovn2 dns.nameservers=192.0.2.53
    sleep 2
    ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=10.10.12.0/24 | grep -F "dns_server={192.0.2.53}"

    hyperve network unset ovn2 dns.nameservers
    sleep 2
    ovn-nbctl --format=csv --bare --column=options find dhcp_option cidr=10.10.12.0/24 | grep -F "dns_server={10.10.10.1}"

    echo "==> Check instances on sibling networks get their own subnet and can reach each other"
    hyperve launch "${instanceImage}" u1 -s "${poolName}" -n ovn2
    hyperve launch "${instanceImage}" u2 -s "${poolName}" -n ovn3

    sleep 5
    hyperve ls

    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    U1_IPV6="$(hyperve list u1 -c6 --format=csv | cut -d' ' -f1)"
    U2_IPV4="$(hyperve list u2 -c4 --format=csv | cut -d' ' -f1)"
    U2_IPV6="$(hyperve list u2 -c6 --format=csv | cut -d' ' -f1)"

    echo "${U1_IPV4}" | grep -F 10.10.12.
    echo "${U2_IPV4}" | grep -F 10.10.13.

    # Networks sharing a logical router are routed to each other.
    hyperve exec u1 -- ping -c1 -w5 -4 "${U2_IPV4}"
    hyperve exec u1 -- ping -c1 -w5 -6 "${U2_IPV6}"
    hyperve exec u2 -- ping -c1 -w5 -4 "${U1_IPV4}"

    # Each network's own gateway and the shared uplink gateway are reachable.
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.12.1
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.10.1
    hyperve exec u1 -- ping -c1 -w5 -6 fd42:4242:4242:1010::1

    echo "==> Check a peering of the parent covers its children"
    hyperve network create ovn4 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.14.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1014::1/64 ipv6.nat=true
    sleep 2

    hyperve network peer create ovn1 peer4 ovn4
    hyperve network peer create ovn4 peer1 ovn1
    hyperve network peer ls ovn4 | grep peer1 | grep CREATED

    # The peer routes the subnets of the parent and of its children.
    peerRouter="$(hyperve network info ovn4 | awk '/Logical router:/ {print $NF}')"
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.11.0/24"
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.12.0/24"
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.13.0/24"
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "fd42:4242:4242:1012::/64"
    ovn-nbctl lr-route-list "${parentRouter}" | grep -F "10.10.14.0/24"

    # The peer drops uplink traffic spoofing any of them.
    [ "$(ovn-nbctl lr-policy-list "${peerRouter}" | grep -c 'lrp-ext"')" = "6" ]

    hyperve launch "${instanceImage}" u3 -s "${poolName}" -n ovn4
    sleep 5
    U3_IPV4="$(hyperve list u3 -c4 --format=csv | cut -d' ' -f1)"
    hyperve exec u3 -- ping -c1 -w5 -4 "${U1_IPV4}"
    hyperve exec u3 -- ping -c1 -w5 -6 "${U1_IPV6}"
    hyperve exec u1 -- ping -c1 -w5 -4 "${U3_IPV4}"

    # ACL rules referring to the peering match the children too.
    hyperve network acl create peer1
    hyperve config device set u3 eth0 security.acls=peer1
    ! hyperve exec u3 -- ping -c1 -w5 -4 "${U1_IPV4}" || false
    hyperve network acl rule add peer1 egress destination=@ovn4/peer1 action=allow
    hyperve exec u3 -- ping -c1 -w5 -4 "${U1_IPV4}"
    hyperve exec u3 -- ping -c1 -w5 -6 "${U1_IPV6}"
    hyperve config device unset u3 eth0 security.acls
    hyperve network acl delete peer1

    # A child created after the peering is routed by the peer, follows subnet changes and goes away with it.
    hyperve network create ovn5 --type=ovn parent=ovn1 \
        ipv4.address=10.10.15.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1015::1/64 ipv6.nat=true
    sleep 2
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.15.0/24"
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "fd42:4242:4242:1015::/64"

    hyperve network set ovn5 ipv4.address=10.10.16.1/24
    sleep 2
    ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.16.0/24"
    ! ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.15.0/24" || false

    hyperve network delete ovn5
    sleep 2
    ! ovn-nbctl lr-route-list "${peerRouter}" | grep -F "10.10.16.0/24" || false
    ! ovn-nbctl lr-route-list "${peerRouter}" | grep -F "fd42:4242:4242:1015::/64" || false

    hyperve delete -f u3
    hyperve network peer delete ovn4 peer1
    hyperve network peer delete ovn1 peer4
    hyperve network delete ovn4

    hyperve delete -f u2

    echo "==> Check invalid parent configurations are rejected"
    ! hyperve network create ovn4 --type=ovn parent=hypervebr0 ipv4.address=10.10.14.1/24 || false          # Parent isn't an OVN network.
    ! hyperve network create ovn4 --type=ovn parent=ovn2 ipv4.address=10.10.14.1/24 || false              # Only one level of nesting.
    ! hyperve network create ovn4 --type=ovn parent=ovn1 network=hypervebr0 ipv4.address=10.10.14.1/24 || false
    ! hyperve network create ovn4 --type=ovn parent=ovn1 ipv4.address=10.10.11.5/24 || false              # Overlaps the parent.
    ! hyperve network create ovn4 --type=ovn parent=ovn1 ipv4.address=10.10.12.5/24 || false              # Overlaps a sibling.
    ! hyperve network create ovn4 --type=ovn parent=ovn4 ipv4.address=10.10.14.1/24 || false              # Own parent.

    # A natively routed subnet must be allowed by the uplink of the parent.
    ! hyperve network create ovn4 --type=ovn parent=ovn1 ipv4.address=10.10.14.1/24 ipv4.nat=false ipv6.address=none || false

    echo "==> Check deleting a rejected child keeps the SNAT rules of the other networks on the router"
    ! hyperve network create ovn4 --type=ovn parent=ovn1 ipv4.address=10.10.12.5/24 ipv6.address=none || false
    hyperve network delete ovn4 || true
    sleep 2
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.11.0/24,snat"
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.10.1

    # Peerings belong to the network owning the logical router.
    ! hyperve network peer create ovn2 childpeer default/ovn1 || false

    echo "==> Check a parent can't be renamed or deleted while it has children"
    ! hyperve network delete ovn1 || false
    ! hyperve network rename ovn1 ovn1new || false

    echo "==> Check deleting a child leaves the other networks on the router working"
    hyperve network delete ovn3
    sleep 2
    [ "$(ovn-nbctl --format=csv --bare --columns=name find logical_router_port | grep -cE "^${parentRouter}-lrp-int")" = "2" ]
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.10.1
    hyperve delete -f u1

    echo "==> Check changing the parent of an existing child network"
    hyperve network create ovn4 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.14.1/24 ipv4.nat=true \
        ipv6.address=fd42:4242:4242:1014::1/64 ipv6.nat=true
    sleep 2

    echo "==> Check a parent can't be given a parent of its own while it has children"
    ! hyperve network set ovn1 parent=ovn4 network= || false

    # Move the child onto a new parent sharing a different logical router.
    hyperve network set ovn2 parent=ovn4
    sleep 2
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "$(hyperve network info ovn4 | awk '/Logical router:/ {print $NF}')" ]
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" != "${parentRouter}" ]
    # The old router keeps its own SNAT rule and the child keeps its own subnet.
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.11.0/24,snat"
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    echo "==> Check turning a child into a standalone network"
    hyperve network set ovn2 parent= network=hypervebr0
    sleep 2
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" != "$(hyperve network info ovn4 | awk '/Logical router:/ {print $NF}')" ]
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    echo "==> Check turning a standalone network into a child"
    hyperve network set ovn2 parent=ovn1 network=
    sleep 2
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "${parentRouter}" ]
    [ "$(ovn-nbctl --format=csv --bare --columns=name find logical_router_port | grep -cE "^${parentRouter}-lrp-int")" = "2" ]
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    echo "==> Check forwards and load balancers follow a network changing its parent"
    hyperve network forward create ovn2 10.10.13.50 target_address=10.10.12.2
    hyperve network forward port add ovn2 10.10.13.50 tcp 80 10.10.12.3
    hyperve network load-balancer create ovn2 10.10.13.51
    hyperve network load-balancer backend add ovn2 10.10.13.51 b1 10.10.12.2
    hyperve network load-balancer port add ovn2 10.10.13.51 tcp 80 b1
    [ "$(ovn-nbctl lr-lb-list "${parentRouter}" | grep -c '10.10.13.5[01]:80')" = "2" ]

    # A child can't move to a network without an uplink.
    hyperve network create ovn5 --type=ovn network=none ipv4.address=10.10.17.1/24 ipv6.address=none
    ! hyperve network set ovn2 parent=ovn5 network= || false
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "${parentRouter}" ]
    [ "$(ovn-nbctl lr-lb-list "${parentRouter}" | grep -c '10.10.13.5[01]:80')" = "2" ]
    hyperve network delete ovn5

    # Moving to another parent re-applies everything on the new logical router.
    hyperve network set ovn2 parent=ovn4
    sleep 2
    newRouter="$(hyperve network info ovn4 | awk '/Logical router:/ {print $NF}')"
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "${newRouter}" ]
    [ "$(ovn-nbctl lr-lb-list "${newRouter}" | grep -c '10.10.13.5[01]:80')" = "2" ]
    [ "$(ovn-nbctl lr-lb-list "${parentRouter}" | grep -c '10.10.13.5[01]:80')" = "0" ]
    ovn-nbctl --bare --format=csv --columns=external_ip,type find nat | grep -xF "10.10.13.50,dnat"
    ovn-nbctl lr-route-list "${newRouter}" | grep -F "10.10.13.50"
    ovn-nbctl lr-route-list "${newRouter}" | grep -F "10.10.13.51"
    ! ovn-nbctl lr-route-list "${parentRouter}" | grep -F "10.10.13.5" || false

    # Leaving the parent gives the network its own logical router back.
    hyperve network set ovn2 parent= network=hypervebr0
    sleep 2
    ownRouter="$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')"
    [ "${ownRouter}" != "${newRouter}" ]
    [ "$(ovn-nbctl lr-lb-list "${ownRouter}" | grep -c '10.10.13.5[01]:80')" = "2" ]
    [ "$(ovn-nbctl lr-lb-list "${newRouter}" | grep -c '10.10.13.5[01]:80')" = "0" ]
    ovn-nbctl lr-route-list "${ownRouter}" | grep -F "10.10.13.50"
    ! ovn-nbctl lr-route-list "${newRouter}" | grep -F "10.10.13.5" || false

    # Move back below the original parent.
    hyperve network set ovn2 parent=ovn1 network=
    sleep 2
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "${parentRouter}" ]
    [ "$(ovn-nbctl lr-lb-list "${parentRouter}" | grep -c '10.10.13.5[01]:80')" = "2" ]
    [ "$(ovn-nbctl lr-lb-list "${ownRouter}" | grep -c '10.10.13.5[01]:80')" = "0" ]

    hyperve network forward delete ovn2 10.10.13.50
    hyperve network load-balancer delete ovn2 10.10.13.51

    echo "==> Check a network with peerings can't change its parent"
    hyperve network create ovn6 --type=ovn network=hypervebr0 ipv4.address=10.10.18.1/24 ipv4.nat=true ipv6.address=none
    hyperve network peer create ovn4 peer6 ovn6
    hyperve network peer create ovn6 peer4 ovn4
    ! hyperve network set ovn4 parent=ovn1 network= || false
    ! hyperve network set ovn6 parent=ovn1 network= || false
    hyperve network peer delete ovn4 peer6
    hyperve network peer delete ovn6 peer4
    hyperve network delete ovn6

    echo "==> Check reparenting a network with instances attached"
    hyperve init "${instanceImage}" u1 -s "${poolName}" -n ovn2
    hyperve config device set u1 eth0 ipv4.routes=192.0.2.123/32
    hyperve start u1
    sleep 5
    U1_IPV4="$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)"
    echo "${U1_IPV4}" | grep -F 10.10.12.

    # The instance reaches the uplink before the move.
    hyperve exec u1 -- ping -c1 -w5 -4 10.10.10.1

    # Reparenting is refused while a running instance has routes configured.
    ! hyperve network set ovn2 parent=ovn4 || false

    # A running instance without routes doesn't block reparenting.
    hyperve config device unset u1 eth0 ipv4.routes
    sleep 5
    hyperve network set ovn2 parent=ovn4
    sleep 2
    [ "$(hyperve network info ovn2 | awk '/Logical router:/ {print $NF}')" = "$(hyperve network info ovn4 | awk '/Logical router:/ {print $NF}')" ]
    [ "$(hyperve list u1 -c4 --format=csv | cut -d' ' -f1)" = "${U1_IPV4}" ]

    # Drop the stale ARP entry for the old gateway so the instance resolves its new one.
    hyperve exec u1 -- ip neigh flush all
    hyperve exec u1 -- ping -c1 -w10 -4 10.10.10.1

    hyperve delete -f u1

    # Move the child back onto its original router so the standalone network can be deleted.
    hyperve network set ovn2 parent=ovn1
    sleep 2

    hyperve network delete ovn4
    sleep 2

    ! hyperve network delete ovn1 || false
    hyperve network delete ovn2
    hyperve network delete ovn1

    echo "==> Check a refused delete of a parent in a project leaves its gateway in place"
    hyperve project create testparent -c features.networks=true -c features.images=false -c restricted=true
    hyperve project set testparent restricted.networks.uplinks=hypervebr0
    hyperve network create p1 --project testparent --type=ovn network=hypervebr0 ipv4.address=10.10.21.1/24 ipv4.nat=true ipv6.address=none
    hyperve network create p2 --project testparent --type=ovn parent=p1 ipv4.address=10.10.22.1/24 ipv4.nat=true ipv6.address=none
    sleep 2
    hyperve network show p1 --project testparent | grep -F "/1.0/networks/p2?project=testparent"
    projectRouter="$(hyperve network info p1 --project testparent | awk '/Logical router:/ {print $NF}')"
    [ -n "$(ovn-nbctl --bare --columns=ha_chassis find ha_chassis_group "name=${projectRouter%-lr}")" ]
    ! hyperve network delete p1 --project testparent || false
    sleep 2
    [ -n "$(ovn-nbctl --bare --columns=ha_chassis find ha_chassis_group "name=${projectRouter%-lr}")" ]
    hyperve network delete p2 --project testparent
    hyperve network delete p1 --project testparent
    hyperve project delete testparent

    hyperve network delete hypervebr0
}

test_network_ovn_parent_snat() {
    if ! network_ovn_supported; then
        return
    fi

    poolName=$(hyperve profile device get default root pool)
    instanceImage="images:debian/13"

    hyperve network create hypervebr0 \
        ipv4.address=10.10.10.1/24 ipv4.nat=true \
        ipv4.routes=192.0.2.0/24,10.10.11.0/24 \
        ipv4.dhcp.ranges=10.10.10.2-10.10.10.199 \
        ipv4.ovn.ranges=10.10.10.200-10.10.10.254

    hyperve network create ovn1 --type=ovn \
        network=hypervebr0 \
        ipv4.address=10.10.11.1/24 ipv4.nat=true \
        ipv6.address=none

    hyperve network create ovn2 --type=ovn parent=ovn1 \
        ipv4.address=10.10.12.1/24 ipv4.nat=true \
        ipv6.address=none

    sleep 2

    echo "==> Check updating the parent leaves the child's SNAT rule alone"
    hyperve network set ovn1 dns.domain=example.net
    sleep 2
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    echo "==> Check disabling NAT on the parent only removes the parent's SNAT rule"
    hyperve network set ovn1 ipv4.nat=false
    sleep 2
    ! ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.11.0/24,snat" || false
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    hyperve network set ovn1 ipv4.nat=true
    sleep 2
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.11.0/24,snat"
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat"

    echo "==> Check changing a subnet doesn't leave the previous SNAT rule behind"
    hyperve network set ovn2 ipv4.address=10.10.13.1/24
    sleep 2
    ! ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.12.0/24,snat" || false
    ovn-nbctl --bare --format=csv --columns=logical_ip,type find nat | grep -xF "10.10.13.0/24,snat"

    echo "==> Check a network update keeps the per-NIC egress SNAT rules"
    hyperve network forward create ovn1 192.0.2.1
    hyperve launch "${instanceImage}" u1 -s "${poolName}" -n ovn1
    sleep 5

    hyperve config device set u1 eth0 ipv4.address.external=192.0.2.1
    sleep 2
    ovn-nbctl --bare --format=csv --columns=external_ip,type find nat | grep -xF "192.0.2.1,snat"

    # Rewriting the network config used to remove every SNAT rule on the router, including this one.
    hyperve network set ovn1 dns.domain=example.org
    sleep 2
    ovn-nbctl --bare --format=csv --columns=external_ip,type find nat | grep -xF "192.0.2.1,snat"

    hyperve delete -f u1
    hyperve network forward delete ovn1 192.0.2.1
    hyperve network delete ovn2
    hyperve network delete ovn1
    hyperve network delete hypervebr0
}
