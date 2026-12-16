test_container_devices_nic_routed_acl() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ctPrefix="nt$$"
    dummyName="incrt$$"

    # No need to enable IPv4 forwarding, as HyperVE will do this on the veth host_name interface automatically.
    sysctl net.ipv6.conf.all.forwarding=1

    # Give the host addresses of its own to talk to the instances from.
    ip link add "${dummyName}" type dummy
    ip link set "${dummyName}" up
    ip addr add 198.51.100.1/32 dev "${dummyName}"
    ip addr add 2001:db8:1::1/128 dev "${dummyName}"

    hyperve network acl create "${ctPrefix}A"

    # Check an unknown ACL is refused.
    hyperve init testimage "${ctPrefix}A"
    ! hyperve config device add "${ctPrefix}A" eth0 nic nictype=routed name=eth0 \
        ipv4.address=192.0.2.2 ipv6.address=2001:db8::2 security.acls=unknown || false

    # Two routed containers, A with an empty ACL and B without.
    hyperve config device add "${ctPrefix}A" eth0 nic nictype=routed name=eth0 \
        ipv4.address=192.0.2.2 ipv6.address=2001:db8::2 security.acls="${ctPrefix}A"
    hyperve start "${ctPrefix}A"

    hyperve init testimage "${ctPrefix}B"
    hyperve config device add "${ctPrefix}B" eth0 nic nictype=routed name=eth0 \
        ipv4.address=192.0.2.3 ipv6.address=2001:db8::3
    hyperve start "${ctPrefix}B"

    wait_for_dad "${ctPrefix}A" eth0
    wait_for_dad "${ctPrefix}B" eth0

    # Check the filter chains with their default rules: reject egress, drop ingress (reject is converted).
    nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" | grep -c "reject" | grep -x 1
    nft -nn list chain inet hyperve "routedout.${ctPrefix}A.eth0" | grep -c "drop" | grep -x 1
    nft -nn list chain inet hyperve "routedfwd.${ctPrefix}A.eth0" | grep -c "reject" | grep -x 1
    nft -nn list chain inet hyperve "routedfwd.${ctPrefix}A.eth0" | grep -c "drop" | grep -x 1
    ! nft -nn list chain inet hyperve "routedin.${ctPrefix}B.eth0" || false

    # Check the ACL lists the instance as a user, and can't be deleted.
    hyperve network acl show "${ctPrefix}A" | grep -F "/1.0/instances/${ctPrefix}A"
    ! hyperve network acl delete "${ctPrefix}A" || false

    # B, without ACLs, is reachable from the host.
    ping -c2 -W5 192.0.2.3
    ping -6 -c2 -W5 2001:db8::3

    # A is not: host to A (output), A to host (input), A to B and B to A (forward).
    ! ping -c2 -W2 192.0.2.2 || false
    ! ping -6 -c2 -W2 2001:db8::2 || false
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -W2 198.51.100.1 || false
    ! hyperve exec "${ctPrefix}A" -- ping -6 -c2 -W2 2001:db8:1::1 || false
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -W2 192.0.2.3 || false
    ! hyperve exec "${ctPrefix}B" -- ping -c2 -W2 192.0.2.2 || false

    # Allow ICMP ping into A. The change is applied to the running NIC.
    hyperve network acl rule add "${ctPrefix}A" ingress action=allow protocol=icmp4 icmp_type=8
    hyperve network acl rule add "${ctPrefix}A" ingress action=allow protocol=icmp6 icmp_type=128
    ping -c2 -W5 192.0.2.2
    ping -6 -c2 -W5 2001:db8::2
    hyperve exec "${ctPrefix}B" -- ping -c2 -W5 192.0.2.2
    hyperve exec "${ctPrefix}B" -- ping -6 -c2 -W5 2001:db8::2

    # Egress is still rejected.
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -W2 198.51.100.1 || false
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -W2 192.0.2.3 || false

    # Allow egress ping, to the host and to B.
    hyperve network acl rule add "${ctPrefix}A" egress action=allow protocol=icmp4 icmp_type=8
    hyperve network acl rule add "${ctPrefix}A" egress action=allow protocol=icmp6 icmp_type=128
    hyperve exec "${ctPrefix}A" -- ping -c2 -W5 198.51.100.1
    hyperve exec "${ctPrefix}A" -- ping -6 -c2 -W5 2001:db8:1::1
    hyperve exec "${ctPrefix}A" -- ping -c2 -W5 192.0.2.3
    hyperve exec "${ctPrefix}A" -- ping -6 -c2 -W5 2001:db8::3

    # Drop rules take priority over allow rules.
    hyperve network acl create "${ctPrefix}B"
    hyperve network acl rule add "${ctPrefix}B" egress action=drop protocol=icmp4 icmp_type=8 destination=192.0.2.3
    hyperve config device set "${ctPrefix}A" eth0 security.acls="${ctPrefix}A,${ctPrefix}B"
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -W2 192.0.2.3 || false
    hyperve exec "${ctPrefix}A" -- ping -c2 -W5 198.51.100.1

    # TCP to the host, through an address set.
    nc -l -p 8080 -q0 -s 198.51.100.1 < /dev/null > /dev/null &
    ! hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 198.51.100.1 8080 || false

    hyperve network address-set create "${ctPrefix}set"
    hyperve network address-set add "${ctPrefix}set" 198.51.100.1 2001:db8:1::1
    hyperve network acl rule add "${ctPrefix}A" egress action=allow protocol=tcp "destination=\\\$${ctPrefix}set" destination_port=8080
    nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" | grep -q "@${ctPrefix}set_ipv4"
    nft list set inet hyperve "${ctPrefix}set_ipv4" | grep -F 198.51.100.1

    hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 198.51.100.1 8080

    # Changing the address set updates the set in the inet table.
    hyperve network address-set add "${ctPrefix}set" 198.51.100.9
    nft list set inet hyperve "${ctPrefix}set_ipv4" | grep -F 198.51.100.9

    # Check stateless rules and default actions are refused on routed NICs.
    hyperve network acl create "${ctPrefix}C"
    hyperve network acl rule add "${ctPrefix}C" egress action=allow-stateless protocol=tcp destination_port=2222
    ! hyperve config device set "${ctPrefix}A" eth0 security.acls="${ctPrefix}C" || false
    ! hyperve config device set "${ctPrefix}A" eth0 security.acls.default.egress.action=allow-stateless || false
    ! hyperve network acl rule add "${ctPrefix}A" egress action=allow-stateless protocol=tcp destination_port=2222 || false

    # Change the default actions to allow.
    hyperve config device set "${ctPrefix}A" eth0 security.acls.default.ingress.action=allow security.acls.default.egress.action=allow
    ! nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" | grep -q "reject" || false
    ! nft -nn list chain inet hyperve "routedout.${ctPrefix}A.eth0" | grep -q "drop" || false
    hyperve exec "${ctPrefix}A" -- ping -c2 -W5 -s 100 198.51.100.1

    # Unsetting the ACLs removes the filter, and the address set no rule uses.
    hyperve config device set "${ctPrefix}A" eth0 security.acls=
    ! nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" || false
    ! nft -nn list chain inet hyperve "routedout.${ctPrefix}A.eth0" || false
    ! nft -nn list chain inet hyperve "routedfwd.${ctPrefix}A.eth0" || false
    ! nft list set inet hyperve "${ctPrefix}set_ipv4" || false
    hyperve exec "${ctPrefix}A" -- ping -c2 -W5 192.0.2.3

    # ACLs set while running are applied, and removed when the instance stops.
    hyperve config device set "${ctPrefix}A" eth0 security.acls="${ctPrefix}A"
    nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0"
    hyperve stop -f "${ctPrefix}A"
    ! nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" || false

    # And applied again at start.
    hyperve start "${ctPrefix}A"
    nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0"

    # In a VRF, the input interface is the VRF device, so egress rules must match the enslaved device.
    vrfName="incvrf$$"
    ip link add "${vrfName}" type vrf table 1100
    ip link set "${vrfName}" up
    ip addr add 198.51.100.2/32 dev "${vrfName}"

    hyperve network acl create "${ctPrefix}D"
    hyperve network acl rule add "${ctPrefix}D" ingress action=allow protocol=icmp4 icmp_type=8
    hyperve network acl rule add "${ctPrefix}D" egress action=allow protocol=icmp4 icmp_type=8 destination=198.51.100.2

    hyperve init testimage "${ctPrefix}C"
    hyperve config device add "${ctPrefix}C" eth0 nic nictype=routed name=eth0 vrf="${vrfName}" \
        ipv4.address=192.0.2.4 security.acls="${ctPrefix}D"
    hyperve init testimage "${ctPrefix}D"
    hyperve config device add "${ctPrefix}D" eth0 nic nictype=routed name=eth0 vrf="${vrfName}" ipv4.address=192.0.2.5
    hyperve start "${ctPrefix}C" "${ctPrefix}D"

    nft -nn list chain inet hyperve "routedin.${ctPrefix}C.eth0" | grep -q "sdifname"
    nft -nn list chain inet hyperve "routedfwd.${ctPrefix}C.eth0" | grep -q "sdifname"

    # C to the VRF address (input) is allowed, C to D (forward) is rejected, D to C (forward) is allowed.
    hyperve exec "${ctPrefix}C" -- ping -c2 -W5 198.51.100.2
    ! hyperve exec "${ctPrefix}C" -- ping -c2 -W2 192.0.2.5 || false
    hyperve exec "${ctPrefix}D" -- ping -c2 -W5 192.0.2.4

    # Host to C (output) is allowed for ping only.
    ip vrf exec "${vrfName}" ping -c2 -W5 192.0.2.4
    hyperve network acl rule remove "${ctPrefix}D" ingress action=allow protocol=icmp4 icmp_type=8
    ! ip vrf exec "${vrfName}" ping -c2 -W2 192.0.2.4 || false
    ! hyperve exec "${ctPrefix}D" -- ping -c2 -W2 192.0.2.4 || false

    hyperve delete -f "${ctPrefix}C" "${ctPrefix}D"
    hyperve network acl delete "${ctPrefix}D"
    ip link delete "${vrfName}"

    # A routed NIC in a profile uses the ACL through its instances.
    hyperve profile create "${ctPrefix}"
    ! hyperve profile device add "${ctPrefix}" eth0 nic nictype=routed security.acls="${ctPrefix}C" || false
    hyperve profile device add "${ctPrefix}" eth0 nic nictype=routed security.acls="${ctPrefix}B"
    hyperve network acl show "${ctPrefix}B" | grep -F "/1.0/profiles/${ctPrefix}"
    ! hyperve network acl rule add "${ctPrefix}B" egress action=allow-stateless protocol=tcp destination_port=2222 || false
    hyperve profile delete "${ctPrefix}"

    hyperve delete -f "${ctPrefix}A" "${ctPrefix}B"
    ! nft -nn list chain inet hyperve "routedin.${ctPrefix}A.eth0" || false
    hyperve network acl delete "${ctPrefix}A"
    hyperve network acl delete "${ctPrefix}B"
    hyperve network acl delete "${ctPrefix}C"
    hyperve network address-set delete "${ctPrefix}set"
    ip link delete "${dummyName}"
}
