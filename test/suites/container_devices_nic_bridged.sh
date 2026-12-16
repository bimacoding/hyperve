test_container_devices_nic_bridged() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    vethHostName="veth$$"
    ctName="nt$$"
    ctMAC="0a:92:a7:0d:b7:d9"
    ipRand=$(shuf -i 0-9 -n 1)
    brName="inct$$"

    # Standard bridge with random subnet and a bunch of options
    hyperve network create "${brName}"
    hyperve network set "${brName}" dns.mode managed
    hyperve network set "${brName}" dns.domain blah
    hyperve network set "${brName}" ipv4.nat true
    hyperve network set "${brName}" ipv4.routing false
    hyperve network set "${brName}" ipv6.routing false
    hyperve network set "${brName}" ipv6.dhcp.stateful true
    hyperve network set "${brName}" bridge.hwaddr 00:11:22:33:44:55
    hyperve network set "${brName}" ipv4.address 192.0.2.1/24
    hyperve network set "${brName}" ipv6.address 2001:db8::1/64
    hyperve network set "${brName}" ipv4.routes 192.0.3.0/24
    hyperve network set "${brName}" ipv6.routes 2001:db7::/64
    [ "$(cat /sys/class/net/${brName}/address)" = "00:11:22:33:44:55" ]

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    # Test pre-launch profile config is applied at launch
    hyperve profile copy default "${ctName}"

    # Modify profile nictype and parent in atomic operation to ensure validation passes.
    hyperve profile show "${ctName}" | sed "s/nictype: p2p/nictype: bridged\\n    parent: ${brName}/" | hyperve profile edit "${ctName}"

    hyperve profile device set "${ctName}" eth0 ipv4.routes "192.0.2.1${ipRand}/32"
    hyperve profile device set "${ctName}" eth0 ipv6.routes "2001:db8::1${ipRand}/128"
    hyperve profile device set "${ctName}" eth0 limits.ingress 1Mbit
    hyperve profile device set "${ctName}" eth0 limits.egress 2Mbit
    hyperve profile device set "${ctName}" eth0 limits.ingress.burst=10Mbit limits.ingress.bucket=5Mbit
    hyperve profile device set "${ctName}" eth0 limits.egress.burst=20Mbit limits.egress.bucket=8Mbit
    hyperve profile device set "${ctName}" eth0 limits.priority 5
    hyperve profile device set "${ctName}" eth0 host_name "${vethHostName}"
    hyperve profile device set "${ctName}" eth0 mtu "1400"
    hyperve profile device set "${ctName}" eth0 queue.tx.length "1200"
    hyperve profile device set "${ctName}" eth0 hwaddr "${ctMAC}"

    hyperve init testimage "${ctName}" -p "${ctName}"

    # Check that adding another NIC to the same network fails because it triggers duplicate instance DNS name checks.
    # Because this would effectively cause 2 NICs with the same instance name to be connected to the same network.
    ! hyperve config device add "${ctName}" eth1 nic network=${brName} || false

    # Check that moving the profile NIC to another network while adding a NIC on the old one works in one update.
    hyperve network create "${brName}b"
    hyperve config show "${ctName}" | sed "s/^devices: {}$/devices:\\n  eth0:\\n    name: eth0\\n    network: ${brName}b\\n    type: nic\\n  eth1:\\n    name: eth1\\n    network: ${brName}\\n    type: nic/" | hyperve config edit "${ctName}"
    [ "$(hyperve config device get "${ctName}" eth0 network)" = "${brName}b" ]
    hyperve config device remove "${ctName}" eth1
    hyperve config device remove "${ctName}" eth0
    hyperve network delete "${brName}b"

    # Check that renaming the profile NIC works in one update (mask the profile device and add it under a new name).
    hyperve config show "${ctName}" | sed "s/^devices: {}$/devices:\\n  eth0:\\n    type: none\\n  eth1:\\n    name: eth0\\n    network: ${brName}\\n    type: nic/" | hyperve config edit "${ctName}"
    [ "$(hyperve config device get "${ctName}" eth1 name)" = "eth0" ]
    hyperve config device remove "${ctName}" eth1
    hyperve config device remove "${ctName}" eth0

    # Test device name validation (use vlan=1 to avoid trigger instance DNS name conflict detection).
    hyperve config device add "${ctName}" loop4 nic network=${brName} vlan=1
    hyperve config device remove "${ctName}" loop4
    hyperve config device add "${ctName}" loop6 nic network=${brName} vlan=1
    hyperve config device remove "${ctName}" loop6
    ! hyperve config device add "${ctName}" .invalid nic network=${brName} vlan=1 || false
    ! hyperve config device add "${ctName}" ./invalid nic network=${brName} vlan=1 || false
    ! hyperve config device add "${ctName}" ../invalid nic network=${brName} vlan=1 || false

    # Start instance.
    hyperve start "${ctName}"

    # Check profile routes are applied on boot.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${brName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check profile limits are applied on boot.
    if ! tc class show dev "${vethHostName}" | grep "1Mbit"; then
        echo "limits.ingress invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "2Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check profile burst limits are applied on boot.
    if ! tc class show dev "${vethHostName}" | grep "ceil 10Mbit"; then
        echo "limits.ingress.burst invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "peakrate 20Mbit"; then
        echo "limits.egress.burst invalid"
        false
    fi

    # The burst bucket is stored as a number of ticks, so allow for the rounding on the way back.
    if ! tc class show dev "${vethHostName}" | grep -E "burst (625000|624999)b"; then
        echo "limits.ingress.bucket invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep -E "burst (1000000|999999)b"; then
        echo "limits.egress.bucket invalid"
        false
    fi

    # Check that limits.priority was correctly configured in the firewall.
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep -c "meta priority set" | grep 1
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep "meta priority set 0:5"

    # Check profile custom MTU is applied in container on boot.
    if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check profile custom MTU doesn't affect the host.
    if ! grep "1500" /sys/class/net/"${vethHostName}"/mtu; then
        echo "host veth mtu invalid"
        false
    fi

    # Check profile custom txqueuelen is applied in container on boot.
    if ! hyperve exec "${ctName}" -- grep "1200" /sys/class/net/eth0/tx_queue_len; then
        echo "container veth txqueuelen invalid"
        false
    fi

    # Check profile custom txqueuelen is applied on host side of veth.
    if ! grep "1200" /sys/class/net/"${vethHostName}"/tx_queue_len; then
        echo "host veth txqueuelen invalid"
        false
    fi

    # Check profile custom MAC is applied in container on boot.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Add IP alias to container and check routes actually work.
    hyperve exec "${ctName}" -- ip -4 addr add "192.0.2.1${ipRand}/32" dev eth0
    hyperve exec "${ctName}" -- ip -4 route add default dev eth0
    ping -c2 -W5 "192.0.2.1${ipRand}"
    hyperve exec "${ctName}" -- ip -6 addr add "2001:db8::1${ipRand}/128" dev eth0
    wait_for_dad "${ctName}" eth0
    ping6 -c2 -W5 "2001:db8::1${ipRand}"

    # Test hot plugging a container nic with different settings to profile with the same name.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=bridged \
        name=eth0 \
        parent=${brName} \
        ipv4.routes="192.0.2.2${ipRand}/32" \
        ipv6.routes="2001:db8::2${ipRand}/128" \
        limits.ingress=3Mbit \
        limits.egress=4Mbit \
        limits.priority=6 \
        host_name="${vethHostName}" \
        hwaddr="${ctMAC}" \
        mtu=1401

    # Check profile routes are removed on hot-plug.
    if ip -4 r list dev "${brName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes remain"
        false
    fi
    if ip -6 r list dev "${brName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv6.routes remain"
        false
    fi

    # Check routes are applied on hot-plug.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${brName}" | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check limits are applied on hot-plug.
    if ! tc class show dev "${vethHostName}" | grep "3Mbit"; then
        echo "limits.ingress invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "4Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check that limits.priority was correctly configured in the firewall.
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep -c "meta priority set" | grep 1
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep "meta priority set 0:6"

    # Check custom MTU is applied on hot-plug.
    if ! hyperve exec "${ctName}" -- grep "1401" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check custom MTU doesn't affect the host.
    if ! grep "1500" /sys/class/net/"${vethHostName}"/mtu; then
        echo "host veth mtu invalid"
        false
    fi

    # Check custom MAC is applied on hot-plug.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Test removing hot plugged device and check profile nic is restored.
    hyperve config device remove "${ctName}" eth0

    # Check routes are removed on hot-plug.
    if ip -4 r list dev "${brName}" | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes remain"
        false
    fi
    if ip -6 r list dev "${brName}" | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes remain"
        false
    fi

    # Check profile routes are applied on hot-removal.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${brName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check profile limits are applied on hot-removal.
    if ! tc class show dev "${vethHostName}" | grep "1Mbit"; then
        echo "limits.ingress invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "2Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check that limits.priority was correctly configured in the firewall.
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep -c "meta priority set" | grep 1
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep "meta priority set 0:5"

    # Check profile custom MTU is applied on hot-removal.
    if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check custom MTU doesn't affect the host.
    if ! grep "1500" /sys/class/net/"${vethHostName}"/mtu; then
        echo "host veth mtu invalid"
        false
    fi

    # Test hot plugging a container nic then updating it.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=bridged \
        name=eth0 \
        parent=${brName} \
        host_name="${vethHostName}" \
        ipv4.routes="192.0.2.1${ipRand}/32" \
        ipv6.routes="2001:db8::1${ipRand}/128" \
        queue.discipline=fq_codel

    # Check the queuing discipline becomes the root qdisc when no limit is set.
    if ! tc qdisc show dev "${vethHostName}" | grep "qdisc fq_codel 1: root"; then
        echo "queue.discipline invalid"
        false
    fi

    # Check an unknown queuing discipline is rejected.
    ! hyperve config device set "${ctName}" eth0 queue.discipline foo || false

    # Check the queuing discipline attachment is rejected on containers.
    ! hyperve config device set "${ctName}" eth0 queue.discipline.attach queue || false

    # Check removing a required option fails.
    if hyperve config device unset "${ctName}" eth0 parent; then
        echo "shouldn't be able to unset invalrequiredid option"
        false
    fi

    # Check updating an invalid option fails.
    if hyperve config device set "${ctName}" eth0 invalid.option "invalid value"; then
        echo "shouldn't be able to set invalid option"
        false
    fi

    # Check setting invalid IPv4 route.
    if hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.1/33"; then
        echo "shouldn't be able to set invalid ipv4.routes value"
        false
    fi

    # Check setting invalid IPv6 route.
    if hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::1/129"; then
        echo "shouldn't be able to set invalid ipv6.routes value"
        false
    fi

    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.2${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::2${ipRand}/128"
    hyperve config device set "${ctName}" eth0 limits.ingress 3Mbit
    hyperve config device set "${ctName}" eth0 limits.egress 4Mbit
    hyperve config device set "${ctName}" eth0 limits.ingress.burst=30Mbit limits.ingress.bucket=10Mbit
    hyperve config device set "${ctName}" eth0 limits.egress.burst=40Mbit limits.egress.bucket=16Mbit
    hyperve config device set "${ctName}" eth0 limits.priority 6
    hyperve config device set "${ctName}" eth0 mtu 1402
    hyperve config device set "${ctName}" eth0 hwaddr "${ctMAC}"

    # Check original routes are removed on hot-plug.
    if ip -4 r list dev "${brName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes remain"
        false
    fi
    if ip -6 r list dev "${brName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv6.routes remain"
        false
    fi

    # Check routes are applied on update.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${brName}" | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check limits are applied on update.
    if ! tc class show dev "${vethHostName}" | grep "3Mbit"; then
        echo "limits.ingress invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "4Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check burst limits are applied on update.
    if ! tc class show dev "${vethHostName}" | grep "ceil 30Mbit"; then
        echo "limits.ingress.burst invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep "peakrate 40Mbit"; then
        echo "limits.egress.burst invalid"
        false
    fi
    if ! tc class show dev "${vethHostName}" | grep -E "burst (1250000|1249999)b"; then
        echo "limits.ingress.bucket invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}" egress | grep -E "burst (2000000|1999999)b"; then
        echo "limits.egress.bucket invalid"
        false
    fi

    # Check the queuing discipline moves to the rate limit's class once a limit is set.
    if ! tc qdisc show dev "${vethHostName}" | grep "qdisc fq_codel 10: parent 1:10"; then
        echo "queue.discipline invalid"
        false
    fi

    # Check invalid burst limits are rejected.
    ! hyperve config device set "${ctName}" eth0 limits.ingress.burst 1Mbit || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.burst 1000iops || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.bucket 500bit || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.bucket foo || false
    ! hyperve config device unset "${ctName}" eth0 limits.ingress.bucket || false

    # Check that limits.priority was correctly configured in the firewall.
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep -c "meta priority set" | grep 1
    nft -nn list chain netdev hyperve "egress.netprio.${ctName}.${vethHostName}" | grep "meta priority set 0:6"

    # Check custom MTU is applied update.
    if ! hyperve exec "${ctName}" -- grep "1402" /sys/class/net/eth0/mtu; then
        echo "mtu invalid"
        false
    fi

    # Check custom MAC is applied update.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Check that MTU is inherited from parent device when not specified on device.
    hyperve stop "${ctName}" --force
    hyperve config device unset "${ctName}" eth0 mtu
    hyperve network set "${brName}" bridge.mtu "1405"
    hyperve start "${ctName}"
    if ! hyperve exec "${ctName}" -- grep "1405" /sys/class/net/eth0/mtu; then
        echo "mtu not inherited from parent"
        false
    fi
    hyperve stop "${ctName}" --force
    hyperve network unset "${brName}" bridge.mtu
    hyperve start "${ctName}"

    # Add an external 3rd party route to the bridge interface and check that it and the container
    # routes remain when the network is reconfigured.
    ip -4 route add 192.0.2"${ipRand}".0/24 via 192.0.2.1"${ipRand}" dev "${brName}"

    # Now change something that will trigger a network restart
    hyperve network set "${brName}" ipv4.nat false

    # Check external routes are applied on update.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2${ipRand}.0/24 via 192.0.2.1${ipRand}"; then
        echo "external ipv4 routes invalid after network update"
        false
    fi

    # Check container routes are applied on update.
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.2${ipRand}"; then
        echo "container ipv4 routes invalid after network update"
        false
    fi

    # Check network routes are applied on update.
    if ! ip -4 r list dev "${brName}" | grep "192.0.3.0/24"; then
        echo "network ipv4 routes invalid after network update"
        false
    fi

    # Check volatile cleanup on stop.
    hyperve stop -f "${ctName}"
    if hyperve config show "${ctName}" | grep volatile.eth0; then
        echo "unexpected volatile key remains"
        false
    fi

    # Test DHCP lease clearance.
    hyperve delete "${ctName}" -f
    hyperve launch testimage "${ctName}" -p "${ctName}"

    # Request DHCPv4 lease with custom name (to check managed name is allocated instead).
    hyperve exec "${ctName}" -- udhcpc -f -i eth0 -n -q -t5 -F "${ctName}custom"

    # Check DHCPv4 lease is allocated.
    if ! grep -i "${ctMAC}" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.leases"; then
        echo "DHCPv4 lease not allocated"
        false
    fi

    # Check DHCPv4 lease has DNS record assigned.
    if ! dig @192.0.2.1 "${ctName}.blah" | grep "${ctName}.blah.\\+0.\\+IN.\\+A.\\+192.0.2."; then
        echo "DNS resolution of DHCP name failed"
        false
    fi

    # Request DHCPv6 lease (if udhcpc6 is in busybox image).
    busyboxUdhcpc6=1
    if ! hyperve exec "${ctName}" -- busybox --list | grep udhcpc6; then
        busyboxUdhcpc6=0
    fi

    if [ "$busyboxUdhcpc6" = "1" ]; then
        hyperve exec "${ctName}" -- udhcpc6 -f -i eth0 -n -q -t5 2>&1 | grep 'IPv6 obtained'
    fi

    # Delete container, check HyperVE releases lease.
    hyperve delete "${ctName}" -f

    # Wait for DHCP release to be processed.
    sleep 2

    # Check DHCPv4 lease is released (space before the MAC important to avoid mismatching IPv6 lease).
    if grep -i " ${ctMAC}" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.leases"; then
        echo "DHCPv4 lease not released"
        false
    fi

    # Check DHCPv6 lease is released.
    if grep -i " ${ctName}" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.leases"; then
        echo "DHCPv6 lease not released"
        false
    fi

    # Check dnsmasq host config file is removed.
    if [ -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0" ]; then
        echo "dnsmasq host config file not removed"
        false
    fi

    # Check dnsmasq host file is updated on new device.
    hyperve init testimage "${ctName}" -p "${ctName}"
    hyperve config device add "${ctName}" eth0 nic nictype=bridged parent="${brName}" name=eth0 ipv4.address=192.0.2.200 ipv6.address=2001:db8::200

    ls -lR "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/"

    if ! grep "192.0.2.200" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0"; then
        echo "dnsmasq host config not updated with IPv4 address"
        false
    fi

    if ! grep "2001:db8::200" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0"; then
        echo "dnsmasq host config not updated with IPv6 address"
        false
    fi

    hyperve config device remove "${ctName}" eth0

    if grep "192.0.2.200" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0"; then
        echo "dnsmasq host config still has old IPv4 address"
        false
    fi

    if grep "2001:db8::200" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0"; then
        echo "dnsmasq host config still has old IPv6 address"
        false
    fi

    # Check dnsmasq leases file removed if DHCP disabled and that device can be removed.
    hyperve config device add "${ctName}" eth0 nic nictype=bridged parent="${brName}" name=eth0
    hyperve start "${ctName}"
    hyperve exec "${ctName}" -- udhcpc -f -i eth0 -n -q -t5
    hyperve network set "${brName}" ipv4.address none
    hyperve network set "${brName}" ipv6.address none

    # Confirm IPv6 is disabled.
    [ "$(cat /proc/sys/net/ipv6/conf/${brName}/disable_ipv6)" = "1" ]

    if [ -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.leases" ]; then
        echo "dnsmasq.leases file still present after disabling DHCP"
        false
    fi

    if [ -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.pid" ]; then
        echo "dnsmasq.pid file still present after disabling DHCP"
        false
    fi

    hyperve profile device unset "${ctName}" eth0 ipv6.routes
    hyperve config device remove "${ctName}" eth0
    hyperve stop -f "${ctName}"
    if [ -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0" ]; then
        echo "dnsmasq host config file not removed from network"
        false
    fi

    # Re-enable DHCP on network.
    hyperve network set "${brName}" ipv4.address 192.0.2.1/24
    hyperve network set "${brName}" ipv6.address 2001:db8::1/64
    hyperve profile device set "${ctName}" eth0 ipv6.routes "2001:db8::1${ipRand}/128"

    # Confirm IPv6 is re-enabled.
    [ "$(cat /proc/sys/net/ipv6/conf/${brName}/disable_ipv6)" = "0" ]

    # Check dnsmasq host file is created on add.
    hyperve config device add "${ctName}" eth0 nic nictype=bridged parent="${brName}" name=eth0
    if [ ! -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0" ]; then
        echo "dnsmasq host config file not created"
        false
    fi

    # Check connecting device to non-managed bridged.
    ip link add "${ctName}" type dummy
    hyperve config device set "${ctName}" eth0 parent "${ctName}"
    if [ -f "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0" ]; then
        echo "dnsmasq host config file not removed from old network"
        false
    fi

    ip link delete "${ctName}"

    # Linked network tests.
    # Can't use network property when parent is set.
    ! hyperve profile device set "${ctName}" eth0 network="${brName}"

    # Remove mtu, nictype and parent settings and assign network in one command.
    hyperve profile device set "${ctName}" eth0 mtu="" parent="" nictype="" network="${brName}"

    # Can't remove network if parent not specified.
    ! hyperve profile device unset "${ctName}" eth0 network

    # Can't use some settings when network is set.
    ! hyperve profile device set "${ctName}" eth0 nictype="bridged"
    ! hyperve profile device set "${ctName}" eth0 mtu="1400"

    # Can't set static IP that isn't part of network's subnet.
    ! hyperve profile device set "${ctName}" eth0 ipv4.address="192.0.4.2"
    ! hyperve profile device set "${ctName}" eth0 ipv6.address="2001:db8:2::2"

    # Test bridge MTU is inherited.
    hyperve network set "${brName}" bridge.mtu 1400
    hyperve config device remove "${ctName}" eth0
    hyperve start "${ctName}"
    if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
        echo "container mtu has not been inherited from network"
        false
    fi

    # Check profile routes are applied on boot (as these use derived nictype).
    if ! ip -4 r list dev "${brName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${brName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    hyperve stop -f "${ctName}"
    hyperve network unset "${brName}" bridge.mtu

    # Test stateful DHCP static IP checks.
    ! hyperve config device override "${ctName}" eth0 ipv4.address="192.0.4.2"

    hyperve network set "${brName}" ipv4.dhcp false
    ! hyperve config device override "${ctName}" eth0 ipv4.address="192.0.2.2"
    hyperve network unset "${brName}" ipv4.dhcp
    hyperve config device override "${ctName}" eth0 ipv4.address="192.0.2.2"

    ! hyperve config device set "${ctName}" eth0 ipv6.address="2001:db8:2::2"

    hyperve network set "${brName}" ipv6.dhcp=false ipv6.dhcp.stateful=false
    ! hyperve config device set "${ctName}" eth0 ipv6.address="2001:db8::2"
    hyperve network set "${brName}" ipv6.dhcp=true ipv6.dhcp.stateful=false
    ! hyperve config device set "${ctName}" eth0 ipv6.address="2001:db8::2"
    hyperve network set "${brName}" ipv6.dhcp=false ipv6.dhcp.stateful=true
    ! hyperve config device set "${ctName}" eth0 ipv6.address="2001:db8::2"

    hyperve network unset "${brName}" ipv6.dhcp
    hyperve config device set "${ctName}" eth0 ipv6.address="2001:db8::2"

    # Test port isolation.
    if bridge link set help 2>&1 | grep isolated; then
        hyperve config device set "${ctName}" eth0 security.port_isolation true
        hyperve start "${ctName}"
        bridge -d link show dev "${vethHostName}" | grep "isolated on"
        hyperve stop -f "${ctName}"
    else
        echo "bridge command doesn't support port isolation, skipping port isolation checks"
    fi

    # Test interface naming scheme.
    hyperve init testimage test-naming
    hyperve start test-naming
    hyperve query "/1.0/instances/test-naming/state" | jq -r .network.eth0.host_name | grep ^veth
    hyperve stop -f test-naming

    hyperve config set instances.nic.host_name random
    hyperve start test-naming
    hyperve query "/1.0/instances/test-naming/state" | jq -r .network.eth0.host_name | grep ^veth
    hyperve stop -f test-naming

    hyperve config set instances.nic.host_name mac
    hyperve start test-naming
    hyperve query "/1.0/instances/test-naming/state" | jq -r .network.eth0.host_name | grep ^inc
    hyperve stop -f test-naming

    hyperve config unset instances.nic.host_name
    hyperve delete -f test-naming

    # Test new container with conflicting addresses can be created as a copy.
    hyperve config device set "${ctName}" eth0 \
        ipv4.address=192.0.2.232 \
        hwaddr="" # Remove static MAC so that copies use new MAC (as changing MAC triggers device remove/add on snapshot restore).
    grep -F "192.0.2.232" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/${ctName}.eth0"
    hyperve copy "${ctName}" foo # Gets new MAC address but IPs still conflict.
    ! stat "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0" || false
    hyperve snapshot create foo
    hyperve export foo foo.tar.gz
    ! hyperve start foo || false
    hyperve config device set foo eth0 \
        ipv4.address=192.0.2.233 \
        ipv6.address=2001:db8::3
    grep -F "192.0.2.233" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0"
    hyperve start foo
    hyperve stop -f foo

    # Test container snapshot with conflicting addresses can be restored.
    hyperve snapshot restore foo snap0                                         # Test restore, IPs conflict on config device update (due to only IPs changing).
    ! stat "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0" || false # Check lease file removed (due to non-user requested update failing).
    hyperve config device get foo eth0 ipv4.address | grep -Fx '192.0.2.232'
    ! hyperve start foo || false
    hyperve config device set foo eth0 \
        hwaddr="0a:92:a7:0d:b7:c9" \
        ipv4.address=192.0.2.233 \
        ipv6.address=2001:db8::3
    hyperve start foo
    hyperve stop -f foo

    hyperve snapshot restore foo snap0                                         # Test restore, IPs conflict on config device remove/add (due to MAC change).
    ! stat "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0" || false # Check lease file removed (due to MAC change).
    hyperve config device get foo eth0 ipv4.address | grep -Fx '192.0.2.232'
    ! hyperve start foo || false
    hyperve config device set foo eth0 \
        hwaddr="0a:92:a7:0d:b7:c9" \
        ipv4.address=192.0.2.233 \
        ipv6.address=2001:db8::3
    grep -F "192.0.2.233" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0"
    hyperve start foo
    hyperve delete -f foo

    # Test container with conflicting addresses can be restored from backup.
    hyperve import foo.tar.gz
    ! stat "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0" || false
    ! hyperve start foo || false
    hyperve config device get foo eth0 ipv4.address | grep -Fx '192.0.2.232'
    hyperve config show foo/snap0 | grep -F 'ipv4.address: 192.0.2.232'
    hyperve config device set foo eth0 \
        hwaddr="0a:92:a7:0d:b7:c9" \
        ipv4.address=192.0.2.233 \
        ipv6.address=2001:db8::3
    grep -F "192.0.2.233" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0"
    hyperve config device get foo eth0 ipv4.address | grep -Fx '192.0.2.233'
    hyperve start foo

    # Check MAC conflict detection:
    ! hyperve config device set "${ctName}" eth0 hwaddr="0a:92:a7:0d:b7:c9" || false

    # Test container with conflicting addresses rebuilds DHCP lease if original conflicting instance is removed.
    hyperve delete -f foo
    ! stat "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0" || false
    hyperve import foo.tar.gz
    rm foo.tar.gz
    ! hyperve start foo || false
    hyperve delete "${ctName}" -f
    hyperve start foo
    grep -F "192.0.2.232" "${HYPERVE_DIR}/networks/${brName}/dnsmasq.hosts/foo.eth0"
    hyperve delete -f foo

    # Test container without extra network configuration can be restored from backup.
    hyperve init testimage foo -p "${ctName}"
    hyperve export foo foo.tar.gz
    ! hyperve import foo.tar.gz foo2 || false
    hyperve import foo.tar.gz foo2 --copy
    rm foo.tar.gz
    hyperve profile assign foo2 "${ctName}"

    # Test container start will fail due to volatile MAC conflict.
    hyperve config get foo volatile.eth0.hwaddr | grep -Fx "$(hyperve config get foo2 volatile.eth0.hwaddr)"
    ! hyperve start foo2 || false
    hyperve delete -f foo foo2

    # Test attached and connected keys.
    hyperve launch testimage foo
    hyperve config device add foo eth0 nic nictype=bridged name=eth0 parent=${brName}
    hyperve exec foo ip link set eth0 up
    [ "$(hyperve file pull foo/sys/class/net/eth0/operstate -)" = "up" ]
    hyperve config device set foo eth0 connected=false
    hyperve exec foo ip link set eth0 up
    [ "$(hyperve file pull foo/sys/class/net/eth0/operstate -)" = "down" ]
    hyperve config device set foo eth0 attached=false
    ! hyperve file pull foo/sys/class/net/eth0/operstate - || false
    hyperve config device set foo eth0 connected=true
    ! hyperve file pull foo/sys/class/net/eth0/operstate - || false
    hyperve config device set foo eth0 attached=true
    hyperve exec foo ip link set eth0 up
    [ "$(hyperve file pull foo/sys/class/net/eth0/operstate -)" = "up" ]
    hyperve config device set foo eth0 connected=false
    hyperve exec foo ip link set eth0 up
    [ "$(hyperve file pull foo/sys/class/net/eth0/operstate -)" = "down" ]
    # Check that it survives a reboot.
    hyperve restart foo
    hyperve exec foo ip link set eth0 up
    [ "$(hyperve file pull foo/sys/class/net/eth0/operstate -)" = "down" ]
    hyperve delete -f foo

    # Check that renaming the profile NIC works in one update on a running instance.
    hyperve launch testimage foo -p "${ctName}"
    hyperve config show foo | sed "s/^devices: {}$/devices:\\n  eth0:\\n    type: none\\n  eth1:\\n    name: eth0\\n    network: ${brName}\\n    type: nic/" | hyperve config edit foo
    [ "$(hyperve config device get foo eth1 name)" = "eth0" ]
    hyperve exec foo -- ip link show eth0
    hyperve delete -f foo

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    # Cleanup.
    hyperve profile delete "${ctName}"
    hyperve network delete "${brName}"
}
