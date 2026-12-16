test_network_zone() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    poolName=$(hyperve profile device get default root pool)

    # Enable the DNS server
    hyperve config unset core.https_address
    hyperve config set core.dns_address "${HYPERVE_ADDR}"

    # Create a network
    netName=inct$$
    hyperve network create "${netName}" \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=fd42:4242:4242:1010::1/64

    # Create the zones
    ! hyperve network zone create /hyperve.example.net || false
    hyperve network zone create hyperve.example.net --description "Test network zone"
    hyperve network zone create 2.0.192.in-addr.arpa
    hyperve network zone create 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa

    # Check that the description is set
    hyperve network zone list | grep -q -F 'Test network zone'
    hyperve network zone show hyperve.example.net | grep -q -F 'description: Test network zone'

    # Create project and forward zone in project.
    hyperve project create foo \
        -c features.images=false \
        -c restricted=true \
        -c restricted.networks.zones=example.net

    # Put an instance on the network in each project.
    hyperve init testimage c1 --network "${netName}" -d eth0,ipv4.address=192.0.2.42
    hyperve init testimage c2 --network "${netName}" --storage "${poolName}" -d eth0,ipv4.address=192.0.2.43 --project foo

    # Check features.networks.zones can be enabled if false in a non-empty project, but cannot be disabled again.
    hyperve project set foo features.networks.zones=true
    ! hyperve project set foo features.networks.zones=false || false

    # Check restricted.networks.zones is working.
    ! hyperve network zone create hyperve-foo.restricted.net --project foo || false

    # Create zone in project.
    hyperve network zone create hyperve-foo.example.net --project foo

    # Check all-projects column
    hyperve network zone list --all-projects -fcsv | grep -q default,hyperve.example.net || false
    hyperve network zone list --all-projects -fcsv | grep -q foo,hyperve-foo.example.net || false

    # Check associating a network to a missing zone isn't allowed.
    ! hyperve network set "${netName}" dns.zone.forward missing || false
    ! hyperve network set "${netName}" dns.zone.reverse.ipv4 missing || false
    ! hyperve network set "${netName}" dns.zone.reverse.ipv6 missing || false

    # Link the zones to the network
    hyperve network set "${netName}" \
        dns.zone.forward="hyperve.example.net, hyperve-foo.example.net" \
        dns.zone.reverse.ipv4=2.0.192.in-addr.arpa \
        dns.zone.reverse.ipv6=0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa

    # Check that associating a network to multiple forward zones from the same project isn't allowed.
    hyperve network zone create hyperve2.example.net
    ! hyperve network set "${netName}" dns.zone.forward "hyperve.example.net, hyperve2.example.net" || false
    hyperve network zone delete hyperve2.example.net

    # Check associating a network to multiple reverse zones isn't allowed.
    ! hyperve network set "${netName}" dns.zone.reverse.ipv4 "2.0.192.in-addr.arpa, hyperve.example.net" || false
    ! hyperve network set "${netName}" dns.zone.reverse.ipv6 "0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa, hyperve.example.net" || false

    hyperve start c1
    hyperve start c2 --project foo

    # Wait for IPv4 and IPv6 addresses
    while :; do
        sleep 1
        [ -n "$(hyperve list -c6 --format=csv c1)" ] || continue
        break
    done

    # Setup DNS peers
    hyperve network zone set hyperve.example.net peers.test.address=127.0.0.1
    hyperve network zone set hyperve-foo.example.net peers.test.address=127.0.0.1 --project=foo
    hyperve network zone set 2.0.192.in-addr.arpa peers.test.address=127.0.0.1
    hyperve network zone set 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa peers.test.address=127.0.0.1

    # Check the zones
    DNS_ADDR="$(echo "${HYPERVE_ADDR}" | cut -d: -f1)"
    DNS_PORT="$(echo "${HYPERVE_ADDR}" | cut -d: -f2)"
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep "${netName}.gw.hyperve.example.net.\s\+300\s\+IN\s\+A\s\+"
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep "c1.hyperve.example.net.\s\+300\s\+IN\s\+A\s\+"
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep "${netName}.gw.hyperve.example.net.\s\+300\s\+IN\s\+AAAA\s\+"
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep "c1.hyperve.example.net.\s\+300\s\+IN\s\+AAAA\s\+"

    # Check the c2 instance from project foo isn't in the forward view of hyperve.example.net
    ! dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep "c2.hyperve.example.net" || false

    # Check the c2 instance is the hyperve-foo.example.net zone view, but not the network's gateways.
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net
    ! dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep "${netName}.gw.hyperve-foo.example.net.\s\+300\s\+IN\s\+A\s\+" || false
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep "c2.hyperve-foo.example.net.\s\+300\s\+IN\s\+A\s\+"
    ! dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep "${netName}.gw.hyperve-foo.example.net.\s\+300\s\+IN\s\+AAAA\s\+" || false
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep "c2.hyperve-foo.example.net.\s\+300\s\+IN\s\+AAAA\s\+"

    # Check the c1 instance from project default isn't in the forward view of hyperve-foo.example.net
    ! dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep "c1.hyperve.example.net" || false

    # Check reverse zones include records from both projects associated to the relevant forward zone name.
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 2.0.192.in-addr.arpa
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 2.0.192.in-addr.arpa | grep -Fc "PTR" | grep -Fx 3
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 2.0.192.in-addr.arpa | grep "300\s\+IN\s\+PTR\s\+${netName}.gw.hyperve.example.net."
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 2.0.192.in-addr.arpa | grep "300\s\+IN\s\+PTR\s\+c1.hyperve.example.net."
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 2.0.192.in-addr.arpa | grep "300\s\+IN\s\+PTR\s\+c2.hyperve-foo.example.net."

    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa | grep -Fc "PTR" | grep -Fx 3
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa | grep "300\s\+IN\s\+PTR\s\+${netName}.gw.hyperve.example.net."
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa | grep "300\s\+IN\s\+PTR\s\+c1.hyperve.example.net."
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa | grep "300\s\+IN\s\+PTR\s\+c2.hyperve-foo.example.net."

    # Test extra records
    hyperve network zone record create hyperve.example.net demo user.foo=bar --description "Test network zone record"
    ! hyperve network zone record create hyperve.example.net demo user.foo=bar || false
    hyperve network zone record entry add hyperve.example.net demo A 1.1.1.1 --ttl 900
    hyperve network zone record entry add hyperve.example.net demo A 2.2.2.2
    hyperve network zone record entry add hyperve.example.net demo AAAA 1111::1111 --ttl 1800
    hyperve network zone record entry add hyperve.example.net demo AAAA 2222::2222
    hyperve network zone record entry add hyperve.example.net demo MX "1 mx1.example.net." --ttl 900
    hyperve network zone record entry add hyperve.example.net demo MX "10 mx2.example.net." --ttl 900
    hyperve network zone record list hyperve.example.net
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve.example.net | grep -Fc demo.hyperve.example.net | grep -Fx 6
    hyperve network zone record entry remove hyperve.example.net demo A 1.1.1.1
    hyperve network zone record list hyperve.example.net | grep -q -F "Test network zone record"
    hyperve network zone record show hyperve.example.net demo | grep -q -F "description: Test network zone record"

    hyperve admin sql global 'select * from networks_zones_records'
    hyperve network zone record create hyperve-foo.example.net demo user.foo=bar --project foo
    ! hyperve network zone record create hyperve-foo.example.net demo user.foo=bar --project foo || false
    hyperve network zone record entry add hyperve-foo.example.net demo A 1.1.1.1 --ttl 900 --project foo
    hyperve network zone record entry add hyperve-foo.example.net demo A 2.2.2.2 --project foo
    hyperve network zone record entry add hyperve-foo.example.net demo AAAA 1111::1111 --ttl 1800 --project foo
    hyperve network zone record entry add hyperve-foo.example.net demo AAAA 2222::2222 --project foo
    hyperve network zone record entry add hyperve-foo.example.net demo MX "1 mx1.example.net." --ttl 900 --project foo
    hyperve network zone record entry add hyperve-foo.example.net demo MX "10 mx2.example.net." --ttl 900 --project foo
    hyperve network zone record list hyperve-foo.example.net --project foo
    dig "@${DNS_ADDR}" -p "${DNS_PORT}" axfr hyperve-foo.example.net | grep -Fc demo.hyperve-foo.example.net | grep -Fx 6
    hyperve network zone record entry remove hyperve-foo.example.net demo A 1.1.1.1 --project foo

    # Cleanup
    hyperve delete -f c1
    hyperve delete -f c2 --project foo
    hyperve network delete "${netName}"
    hyperve network zone delete hyperve.example.net
    hyperve network zone delete hyperve-foo.example.net --project foo
    hyperve network zone delete 2.0.192.in-addr.arpa
    hyperve network zone delete 0.1.0.1.2.4.2.4.2.4.2.4.2.4.d.f.ip6.arpa
    hyperve project delete foo

    hyperve config unset core.dns_address
    hyperve config set core.https_address "${HYPERVE_ADDR}"
}
