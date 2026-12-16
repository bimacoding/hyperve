network_bridge_firewall_tests() {
    # Add a local NIC device as the testsuite default profile already has a p2p eth0.
    hyperve init images:debian/13 c1
    hyperve config device add c1 eth0 nic name=eth0 "$@"
    hyperve start c1
    sleep 10

    managed=0

    if hyperve config show c1 --expanded | grep -qF "network: hypervebr0"; then
        echo "==> Performing basic DHCP/SLAAC ping tests"
        hyperve exec c1 -- ping -c1 192.0.2.1
        hyperve exec c1 -- ping -c1 2001:db8::1
        managed=1
    fi

    # Disable DHCP client and SLAAC acceptance so we don't get automatic IPs added.
    hyperve exec c1 -- rm /etc/systemd/network/eth0.network
    hyperve exec c1 -- systemctl restart systemd-networkd
    hyperve exec c1 -- sysctl net.ipv6.conf.eth0.accept_ra=0

    echo "==> Performing faked source IP ping tests without filtering"
    hyperve exec c1 -- ip a flush dev eth0
    hyperve exec c1 -- ip a add 192.0.2.254/24 dev eth0
    hyperve exec c1 -- ip a add 2001:db8::254/64 dev eth0 nodad
    hyperve exec c1 -- ip a
    hyperve exec c1 -- ping -c1 192.0.2.1
    hyperve exec c1 -- ping -c1 2001:db8::1

    echo "==> Performing faked source IP ping tests with filtering"
    if [ ${managed} -eq 1 ]; then
        hyperve config device set c1 eth0 \
            security.mac_filtering=true \
            security.ipv4_filtering=true \
            security.ipv6_filtering=true
    else
        hyperve config device set c1 eth0 \
            security.mac_filtering=true \
            security.ipv4_filtering=true \
            security.ipv6_filtering=true \
            ipv4.address=192.0.2.2 \
            ipv6.address=2001:db8::2
    fi

    hyperve exec c1 -- ip a flush dev eth0
    hyperve exec c1 -- ip a add 192.0.2.254/24 dev eth0
    hyperve exec c1 -- ip a add 2001:db8::254/64 dev eth0 nodad
    hyperve exec c1 -- ip a
    ! hyperve exec c1 -- ping -c1 192.0.2.1 || false
    ! hyperve exec c1 -- ping -c1 2001:db8::1 || false

    echo "==> Performing faked source MAC ping tests without filtering"
    hyperve stop -f c1

    if [ ${managed} -eq 1 ]; then
        hyperve config device set c1 eth0 \
            security.mac_filtering=false \
            security.ipv4_filtering=false \
            security.ipv6_filtering=false
    else
        hyperve config device set c1 eth0 \
            security.mac_filtering=false \
            security.ipv4_filtering=false \
            security.ipv6_filtering=false \
            ipv4.address= \
            ipv6.address=
    fi

    hyperve start c1
    sleep 10
    hyperve exec c1 -- sysctl net.ipv6.conf.eth0.accept_ra=0
    hyperve exec c1 -- ip a flush dev eth0
    hyperve exec c1 -- ip link set dev eth0 address 00:11:22:33:44:56 up
    hyperve exec c1 -- ip a add 192.0.2.254/24 dev eth0
    hyperve exec c1 -- ip a add 2001:db8::254/64 dev eth0 nodad
    hyperve exec c1 -- ip a
    hyperve exec c1 -- ping -c1 192.0.2.1
    hyperve exec c1 -- ping -c1 2001:db8::1

    echo "==> Performing faked source MAC ping tests with filtering"
    hyperve config device set c1 eth0 security.mac_filtering=true
    hyperve exec c1 -- ip a
    ! hyperve exec c1 -- ping -c1 192.0.2.1 || false
    ! hyperve exec c1 -- ping -c1 2001:db8::1 || false

    hyperve delete -f c1
}

test_network_bridge_firewall() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return
    fi

    if ! hyperve info | grep -qF "firewall: nftables"; then
        echo "==> SKIP: nftables firewall driver not in use"
        export TEST_UNMET_REQUIREMENT="nftables firewall driver not in use"
        return
    fi

    hyperve network create hypervebr0 \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=2001:db8::1/64 \
        ipv4.dhcp.ranges=192.0.2.2-192.0.2.199

    # Setup bridge filter and unmanaged bridge.
    modprobe br_netfilter
    ip link add incbr0unmanaged type bridge

    echo "==> Performing nftables managed bridge tests"
    network_bridge_firewall_tests network=hypervebr0

    echo "==> Performing nftables unmanaged bridge tests"
    ip a flush dev hypervebr0 # Clear duplicate address from hypervebr0.
    ip link set hypervebr0 down
    ip a add 192.0.2.1/24 dev incbr0unmanaged
    ip a add 2001:db8::1/64 dev incbr0unmanaged
    ip link set incbr0unmanaged up
    network_bridge_firewall_tests nictype=bridged parent=incbr0unmanaged

    # Cleanup.
    ip link delete incbr0unmanaged
    hyperve network delete hypervebr0
}
