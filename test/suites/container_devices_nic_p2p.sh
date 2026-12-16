test_container_devices_nic_p2p() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    vethHostName="veth$$"
    ctName="nt$$"
    ctMAC="0a:92:a7:0d:b7:d9"
    ipRand=$(shuf -i 0-9 -n 1)

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    # Test pre-launch profile config is applied at launch.
    hyperve profile copy default ${ctName}
    hyperve profile device set ${ctName} eth0 ipv4.routes "192.0.2.1${ipRand}/32"
    hyperve profile device set ${ctName} eth0 ipv6.routes "2001:db8::1${ipRand}/128"
    hyperve profile device set ${ctName} eth0 limits.ingress 1Mbit
    hyperve profile device set ${ctName} eth0 limits.egress 2Mbit
    hyperve profile device set ${ctName} eth0 limits.ingress.burst=10Mbit limits.ingress.bucket=5Mbit
    hyperve profile device set ${ctName} eth0 limits.egress.burst=20Mbit limits.egress.bucket=8Mbit
    hyperve profile device set ${ctName} eth0 queue.discipline fq_codel
    hyperve profile device set ${ctName} eth0 host_name "${vethHostName}"
    hyperve profile device set ${ctName} eth0 mtu "1400"
    hyperve profile device set ${ctName} eth0 hwaddr "${ctMAC}"
    hyperve profile device set ${ctName} eth0 nictype "p2p"
    hyperve launch testimage "${ctName}" -p ${ctName}

    # Check profile routes are applied on boot.
    if ! ip -4 r list dev "${vethHostName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${vethHostName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv4.routes invalid"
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

    # Check the profile queuing discipline is applied to the rate limit's class on boot.
    if ! tc qdisc show dev "${vethHostName}" | grep "qdisc fq_codel 10: parent 1:10"; then
        echo "queue.discipline invalid"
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

    # Check profile custom MTU is applied in container on boot.
    if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check profile custom MTU is applied on host-side on boot.
    if ! grep "1400" /sys/class/net/"${vethHostName}"/mtu; then
        echo "host veth mtu invalid"
        false
    fi

    # Check profile custom MAC is applied in container on boot.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Add IP alias to container and check routes actually work.
    ip -4 addr add 192.0.2.1/32 dev "${vethHostName}"
    hyperve exec "${ctName}" -- ip -4 addr add "192.0.2.1${ipRand}/32" dev eth0
    hyperve exec "${ctName}" -- ip -4 route add default dev eth0
    wait_for_dad "${ctName}" eth0
    ping -c2 -W5 "192.0.2.1${ipRand}"
    ip -6 addr add 2001:db8::1/128 dev "${vethHostName}"
    hyperve exec "${ctName}" -- ip -6 addr add "2001:db8::1${ipRand}/128" dev eth0
    hyperve exec "${ctName}" -- ip -6 route add default dev eth0
    wait_for_dad "${ctName}" eth0
    ping6 -c2 -W5 "2001:db8::1${ipRand}"

    # Test hot plugging a container nic with different settings to profile with the same name.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=p2p \
        name=eth0 \
        ipv4.routes="192.0.2.3${ipRand}/32" \
        ipv6.routes="2001:db8::3${ipRand}/128" \
        limits.ingress=3Mbit \
        limits.egress=4Mbit \
        host_name="${vethHostName}p2p" \
        hwaddr="${ctMAC}" \
        mtu=1401

    # Check routes are applied on hot-plug.
    if ! ip -4 r list dev "${vethHostName}p2p" | grep "192.0.2.3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${vethHostName}p2p" | grep "2001:db8::3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi

    # Check limits are applied on hot-plug.
    if ! tc class show dev "${vethHostName}p2p" | grep "3Mbit"; then
        echo "limits.ingress invalid"
        false
    fi
    if ! tc filter show dev "${vethHostName}p2p" egress | grep "4Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check custom MTU is applied on hot-plug.
    if ! hyperve exec "${ctName}" -- grep "1401" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check custom MTU is applied on host-side on hot-plug.
    if ! grep "1401" /sys/class/net/"${vethHostName}p2p"/mtu; then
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

    # Check profile routes are applied on hot-removal.
    if ! ip -4 r list dev "${vethHostName}" | grep "192.0.2.1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${vethHostName}" | grep "2001:db8::1${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! tc class show dev "${vethHostName}" | grep "1Mbit"; then
        echo "limits.ingress invalid"
        false
    fi

    # Check profile limits are applied on hot-removal.
    if ! tc filter show dev "${vethHostName}" egress | grep "2Mbit"; then
        echo "limits.egress invalid"
        false
    fi

    # Check profile custom MTU is applied on hot-removal.
    if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
        echo "container veth mtu invalid"
        false
    fi

    # Check profile custom MTU is applied on host-side on hot-removal.
    if ! grep "1400" /sys/class/net/"${vethHostName}"/mtu; then
        echo "host veth mtu invalid"
        false
    fi

    # Test hot plugging a container nic then updating it.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=p2p \
        name=eth0 \
        host_name="${vethHostName}"

    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.2${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::2${ipRand}/128"
    hyperve config device set "${ctName}" eth0 limits.ingress 3Mbit
    hyperve config device set "${ctName}" eth0 limits.egress 4Mbit
    hyperve config device set "${ctName}" eth0 limits.ingress.burst=30Mbit limits.ingress.bucket=10Mbit
    hyperve config device set "${ctName}" eth0 limits.egress.burst=40Mbit limits.egress.bucket=16Mbit
    hyperve config device set "${ctName}" eth0 queue.discipline sfq
    hyperve config device set "${ctName}" eth0 mtu 1402
    hyperve config device set "${ctName}" eth0 hwaddr "${ctMAC}"

    # Check routes are applied on update.
    if ! ip -4 r list dev "${vethHostName}" | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list dev "${vethHostName}" | grep "2001:db8::2${ipRand}"; then
        echo "ipv4.routes invalid"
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

    # Check the queuing discipline is changed on update.
    if ! tc qdisc show dev "${vethHostName}" | grep "qdisc sfq 10: parent 1:10"; then
        echo "queue.discipline invalid"
        false
    fi

    # Check an unknown queuing discipline is rejected.
    ! hyperve config device set "${ctName}" eth0 queue.discipline foo || false

    # Check invalid burst limits are rejected.
    ! hyperve config device set "${ctName}" eth0 limits.ingress.burst 1Mbit || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.burst 1000iops || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.bucket 500bit || false
    ! hyperve config device set "${ctName}" eth0 limits.ingress.bucket foo || false
    ! hyperve config device unset "${ctName}" eth0 limits.ingress.bucket || false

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

    # Cleanup.
    hyperve config device remove "${ctName}" eth0
    hyperve delete "${ctName}" -f
    hyperve profile delete "${ctName}"

    # Test adding a p2p device to a running container without host_name and no limits/routes.
    hyperve launch testimage "${ctName}"
    hyperve config device add "${ctName}" eth0 nic \
        nictype=p2p

    # Now add some routes
    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.2${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::2${ipRand}/128"

    # Check routes are applied on update. The host name is dynamic, so just check routes exist.
    if ! ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Now update routes, check old routes go and new routes added.
    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.3${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::3${ipRand}/128"

    # Check routes are applied on update. The host name is dynamic, so just check routes exist.
    if ! ip -4 r list | grep "192.0.2.3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list | grep "2001:db8::3${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check old routes removed
    if ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Now remove device, check routes go
    hyperve config device remove "${ctName}" eth0

    if ip -4 r list | grep "192.0.2.3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ip -6 r list | grep "2001:db8::3${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check volatile cleanup on stop.
    hyperve stop -f "${ctName}"
    if hyperve config show "${ctName}" | grep volatile.eth0 | grep -v volatile.eth0.hwaddr; then
        echo "unexpected volatile key remains"
        false
    fi

    # Now add a nic to a stopped container with routes.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=p2p \
        ipv4.routes="192.0.2.2${ipRand}/32" \
        ipv6.routes="2001:db8::2${ipRand}/128"

    hyperve start "${ctName}"

    # Check routes are applied on start. The host name is dynamic, so just check routes exist.
    if ! ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Now update routes on boot time nic, check old routes go and new routes added.
    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.3${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::3${ipRand}/128"

    # Check routes are applied on update. The host name is dynamic, so just check routes exist.
    if ! ip -4 r list | grep "192.0.2.3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list | grep "2001:db8::3${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Check old routes removed
    if ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Now remove boot time device
    hyperve config device remove "${ctName}" eth0

    # Check old routes removed
    if ip -4 r list | grep "192.0.2.3${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ip -6 r list | grep "2001:db8::3${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Add hot plug device with routes.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=p2p

    # Now update routes on hotplug nic
    hyperve config device set "${ctName}" eth0 ipv4.routes "192.0.2.2${ipRand}/32"
    hyperve config device set "${ctName}" eth0 ipv6.routes "2001:db8::2${ipRand}/128"

    # Check routes are applied. The host name is dynamic, so just check routes exist.
    if ! ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ! ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Now remove hotplug device
    hyperve config device remove "${ctName}" eth0

    # Check old routes removed
    if ip -4 r list | grep "192.0.2.2${ipRand}"; then
        echo "ipv4.routes invalid"
        false
    fi
    if ip -6 r list | grep "2001:db8::2${ipRand}"; then
        echo "ipv6.routes invalid"
        false
    fi

    # Test hotplugging nic with new name (rather than updating existing nic).
    hyperve config device add "${ctName}" eth1 nic nictype=p2p

    hyperve config device remove "${ctName}" eth1

    # Test attached and connected keys.
    hyperve config device add "${ctName}" eth0 nic nictype=p2p name=eth0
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

    hyperve stop -f "${ctName}"

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    hyperve delete "${ctName}" -f
}
