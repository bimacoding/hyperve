test_container_devices_nic_bridged_acl() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ctPrefix="nt$$"
    brName="inct$$"

    # Standard bridge.
    hyperve network create "${brName}" \
        ipv6.dhcp.stateful=true \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=2001:db8::1/64

    # Create empty ACL and apply to network.
    hyperve network acl create "${brName}A"
    hyperve network set "${brName}" security.acls="${brName}A"

    # Check ACL jump rules, and chain with default reject rules created.
    nft -nn list chain inet hyperve "aclin.${brName}" | grep -c "jump acl.${brName}" | grep 1
    nft -nn list chain inet hyperve "aclout.${brName}" | grep -c "jump acl.${brName}" | grep 1
    nft -nn list chain inet hyperve "aclfwd.${brName}" | grep -c "jump acl.${brName}" | grep 2
    nft -nn list chain inet hyperve "acl.${brName}" | grep -c "reject" | grep 2

    # Check a rule mixing an IPv4 literal with an address set isn't widened for IPv6.
    hyperve network address-set create "${brName}set"
    hyperve network address-set add "${brName}set" 192.0.2.9 2001:db8::9
    hyperve network acl rule add "${brName}A" ingress action=allow protocol=tcp source=192.0.2.1 "destination=\\\$${brName}set" destination_port=443
    nft -nn list chain inet hyperve "acl.${brName}" | grep -q "@${brName}set_ipv4"
    ! nft -nn list chain inet hyperve "acl.${brName}" | grep -q "@${brName}set_ipv6" || false
    hyperve network acl rule remove "${brName}A" ingress protocol=tcp source=192.0.2.1 "destination=\\\$${brName}set"
    hyperve network address-set delete "${brName}set"

    # Unset ACLs and check the firewall config is cleaned up.
    hyperve network unset "${brName}" security.acls
    ! nft -nn list chain inet hyperve "aclin.${brName}" || false
    ! nft -nn list chain inet hyperve "aclout.${brName}" || false
    ! nft -nn list chain inet hyperve "aclfwd.${brName}" || false
    ! nft -nn list chain inet hyperve "acl.${brName}" || false

    # Set ACLs, then delete network and check the firewall config is cleaned up.
    hyperve network set "${brName}" security.acls="${brName}A"

    # Check ACL jump rules, and chain with default reject rules created.
    nft -nn list chain inet hyperve "aclin.${brName}" | grep -c "jump acl.${brName}" | grep 1
    nft -nn list chain inet hyperve "aclout.${brName}" | grep -c "jump acl.${brName}" | grep 1
    nft -nn list chain inet hyperve "aclfwd.${brName}" | grep -c "jump acl.${brName}" | grep 2
    nft -nn list chain inet hyperve "acl.${brName}" | grep -c "reject" | grep 2

    # Delete network and check the firewall config is cleaned up.
    hyperve network delete "${brName}"
    ! nft -nn list chain inet hyperve "aclin.${brName}" || false
    ! nft -nn list chain inet hyperve "aclout.${brName}" || false
    ! nft -nn list chain inet hyperve "aclfwd.${brName}" || false
    ! nft -nn list chain inet hyperve "acl.${brName}" || false

    # Create network and specify ACL at create time.
    hyperve network create "${brName}" \
        ipv6.dhcp.stateful=true \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=2001:db8::1/64 \
        security.acls="${brName}A" \
        raw.dnsmasq='host-record=testhost.test,192.0.2.1,2001:db8::1'

    # Change default actions to drop.
    hyperve network set "${brName}" \
        security.acls.default.ingress.action=drop \
        security.acls.default.egress.action=drop

    # Check default reject rules changed to drop.
    nft -nn list chain inet hyperve "acl.${brName}" | grep -c "drop" | grep 2

    # Change default actions to reject.
    hyperve network set "${brName}" \
        security.acls.default.ingress.action=reject \
        security.acls.default.egress.action=reject

    # Check default reject rules changed to reject.
    nft -nn list chain inet hyperve "acl.${brName}" | grep -c "reject" | grep 2

    # Create profile for new containers.
    hyperve profile copy default "${ctPrefix}"

    # Modify profile nictype and parent in atomic operation to ensure validation passes.
    hyperve profile show "${ctPrefix}" | sed "s/nictype: p2p/network: ${brName}/" | hyperve profile edit "${ctPrefix}"

    hyperve init testimage "${ctPrefix}A" -p "${ctPrefix}"
    hyperve start "${ctPrefix}A"

    # Check DHCP works for baseline rules.
    hyperve exec "${ctPrefix}A" -- udhcpc -f -i eth0 -n -q -t5 2>&1 | grep 'obtained'

    # Request DHCPv6 lease (if udhcpc6 is in busybox image).
    busyboxUdhcpc6=1
    if ! hyperve exec "${ctPrefix}A" -- busybox --list | grep udhcpc6; then
        busyboxUdhcpc6=0
    fi

    if [ "$busyboxUdhcpc6" = "1" ]; then
        hyperve exec "${ctPrefix}A" -- udhcpc6 -f -i eth0 -n -q -t5 2>&1 | grep 'IPv6 obtained'
    fi

    # Add static IPs to container.
    hyperve exec "${ctPrefix}A" -- ip a add 192.0.2.2/24 dev eth0
    hyperve exec "${ctPrefix}A" -- ip a add 2001:db8::2/64 dev eth0

    # Check ICMP to bridge is blocked.
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -4 -W5 192.0.2.1 || false
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -6 -W5 2001:db8::1 || false

    # Allow ICMP to bridge host.
    hyperve network acl rule add "${brName}A" egress action=allow destination=192.0.2.1/32 protocol=icmp4 icmp_type=8
    hyperve network acl rule add "${brName}A" egress action=allow destination=2001:db8::1/128 protocol=icmp6 icmp_type=128

    # ICMPv6 must be matched behind extension headers, not on the fixed header.
    ! nft -nn list chain inet hyperve "acl.${brName}" | grep -q "nexthdr" || false
    hyperve exec "${ctPrefix}A" -- ping -c2 -4 -W5 192.0.2.1
    hyperve exec "${ctPrefix}A" -- ping -c2 -6 -W5 2001:db8::1

    # Check DNS resolution (and connection tracking in the process).
    hyperve exec "${ctPrefix}A" -- nslookup -type=a testhost.test 192.0.2.1
    hyperve exec "${ctPrefix}A" -- nslookup -type=aaaa testhost.test 192.0.2.1
    hyperve exec "${ctPrefix}A" -- nslookup -type=a testhost.test 2001:db8::1
    hyperve exec "${ctPrefix}A" -- nslookup -type=aaaa testhost.test 2001:db8::1

    # Add new ACL to network with drop rule that prevents ICMP ping to check drop rules get higher priority.
    hyperve network acl create "${brName}B"
    hyperve network acl rule add "${brName}B" egress action=drop protocol=icmp4 icmp_type=8
    hyperve network acl rule add "${brName}B" egress action=drop protocol=icmp6 icmp_type=128

    hyperve network set "${brName}" security.acls="${brName}A,${brName}B"

    # Check egress ICMP ping to bridge is blocked.
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -4 -W5 192.0.2.1 || false
    ! hyperve exec "${ctPrefix}A" -- ping -c2 -6 -W5 2001:db8::1 || false

    # Check ingress ICMPv4 ping is blocked.
    ! ping -c1 -4 192.0.2.2 || false

    # Allow ingress ICMPv4 ping.
    hyperve network acl rule add "${brName}A" ingress action=allow destination=192.0.2.2/32 protocol=icmp4 icmp_type=8
    ping -c1 -4 192.0.2.2

    # Check egress ICMPv6 ping from host to bridge is allowed by default (for dnsmasq probing).
    ping -c1 -6 2001:db8::2

    # Check egress TCP.
    hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 192.0.2.1 53
    hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 2001:db8::1 53

    nc -l -p 8080 -q0 -s 192.0.2.1 < /dev/null > /dev/null &
    nc -l -p 8080 -q0 -s 2001:db8::1 < /dev/null > /dev/null &

    ! hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 192.0.2.1 8080 || false
    ! hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 2001:db8::1 8080 || false

    hyperve network acl rule add "${brName}A" egress action=allow destination=192.0.2.1/32 protocol=tcp destination_port=8080
    hyperve network acl rule add "${brName}A" egress action=allow destination=2001:db8::1/128 protocol=tcp destination_port=8080

    hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 192.0.2.1 8080
    hyperve exec "${ctPrefix}A" --disable-stdin -- nc -w2 2001:db8::1 8080

    # Check can't delete ACL that is in use.
    ! hyperve network acl delete "${brName}A" || false

    # Check a failed ACL update doesn't leave a bridged NIC unfiltered.
    hyperve network acl create "${brName}C"
    hyperve config device override "${ctPrefix}A" eth0 security.acls="${brName}C" security.acls.default.ingress.action=drop security.acls.default.egress.action=drop
    nft -nn list chain bridge hyperve "in.${ctPrefix}A.eth0" | grep -c "drop" | grep -v "^0$"
    ! hyperve network acl rule add "${brName}C" egress action=allow-stateless protocol=tcp destination_port=2222 || false
    ! hyperve network acl show "${brName}C" | grep -F "allow-stateless" || false
    nft -nn list chain bridge hyperve "in.${ctPrefix}A.eth0" | grep -c "drop" | grep -v "^0$"

    # Check stateless rules and default actions are rejected on bridge networks and NICs.
    hyperve network acl create "${brName}D"
    hyperve network acl rule add "${brName}D" egress action=allow-stateless protocol=tcp destination_port=2222
    ! hyperve config device set "${ctPrefix}A" eth0 security.acls="${brName}D" || false
    ! hyperve config device set "${ctPrefix}A" eth0 security.acls.default.egress.action=allow-stateless || false
    ! hyperve network set "${brName}" security.acls="${brName}A,${brName}D" || false
    ! hyperve network set "${brName}" security.acls.default.egress.action=allow-stateless || false

    # Check the NIC filters are removed when its ACL is unset.
    hyperve config device set "${ctPrefix}A" eth0 security.acls=
    ! nft -nn list chain bridge hyperve "in.${ctPrefix}A.eth0" || false
    hyperve network acl delete "${brName}C"
    hyperve network acl delete "${brName}D"

    hyperve delete -f "${ctPrefix}A"
    hyperve profile delete "${ctPrefix}"
    hyperve network delete "${brName}"
    hyperve network acl delete "${brName}A"
    hyperve network acl delete "${brName}B"
}
