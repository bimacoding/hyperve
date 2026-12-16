# shellcheck disable=2148
test_address_set() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ! hyperve network address-set create 2432 || false
    hyperve network address-set create testAS
    hyperve network address-set delete testAS

    # IP ranges are accepted, including across both address families.
    hyperve network address-set create testAS
    hyperve network address-set add testAS 10.0.0.120-10.0.0.130
    hyperve network address-set show testAS | grep -q "10.0.0.120-10.0.0.130"
    hyperve network address-set add testAS 2001:db8::1-2001:db8::10
    hyperve network address-set show testAS | grep -q "2001:db8::1-2001:db8::10"
    # An invalid range (start after end) is rejected.
    ! hyperve network address-set add testAS 10.0.0.130-10.0.0.120 || false
    # A range exceeding 256 addresses is rejected, CIDR should be used instead.
    ! hyperve network address-set add testAS 10.0.0.0-10.0.255.255 || false
    hyperve network address-set delete testAS

    if hyperve project create testproj -c features.networks=true; then
        hyperve network address-set create testAS --project testproj
        hyperve network address-set ls --project testproj | grep -q "testAS"
        hyperve network address-set delete testAS --project testproj
        hyperve project delete testproj
    else
        echo "==> SKIP: Skipping project-specific network address set tests as OVN isn't available"
    fi

    cat << EOF | hyperve network address-set create testAS
description: Test Address set from STDIN
addresses:
  - 192.168.0.1
  - 192.168.0.254
config:
  user.mykey: foo
EOF
    hyperve network address-set show testAS | grep -q "description: Test Address set from STDIN"
    hyperve network address-set delete testAS

    hyperve network address-set create testAS --description "Listing test"
    hyperve network address-set ls | grep -q "testAS"
    hyperve network address-set delete testAS

    hyperve network address-set create testAS --description "Initial description"
    cat << EOF | hyperve network address-set edit testAS
description: Updated address set
addresses:
  - 10.0.0.1
  - 10.0.0.2
config:
  user.mykey: bar
EOF
    hyperve network address-set show testAS | grep -q "Updated address set"
    hyperve network address-set delete testAS

    hyperve network address-set create testAS --description "Patch test"
    hyperve query -X PATCH -d "{\\\"config\\\": {\\\"user.myotherkey\\\": \\\"bah\\\"}}" /1.0/network-address-sets/testAS
    hyperve network address-set show testAS | grep -q "user.myotherkey: bah"
    hyperve network address-set delete testAS

    hyperve network address-set create testAS --description "Address add/remove test"
    hyperve network address-set add testAS 192.168.1.100
    hyperve network address-set show testAS | grep -q "192.168.1.100"
    hyperve network address-set remove testAS 192.168.1.100
    ! hyperve network address-set show testAS | grep -q "192.168.1.100" || false
    hyperve network address-set delete testAS

    hyperve network address-set create testAS --description "Rename test"
    hyperve network address-set rename testAS testAS-renamed
    hyperve network address-set ls | grep -q "testAS-renamed"
    hyperve network address-set delete testAS-renamed

    hyperve network address-set create testAS --description "Custom keys test"
    hyperve network address-set set testAS user.somekey foo
    hyperve network address-set show testAS | grep -q "foo"
    hyperve network address-set delete testAS

    ! hyperve network address-set ls | grep -q "testAS" || false

    brName="inct$$"
    hyperve network create "${brName}" \
        ipv6.dhcp.stateful=true \
        ipv4.address=192.0.2.1/24 \
        ipv6.address=2001:db8::1/64

    hyperve init testimage testct --network "${brName}"
    hyperve start testct
    hyperve exec testct -- ip a add 192.0.2.2/24 dev eth0
    hyperve exec testct -- ip a add 2001:db8::2/64 dev eth0

    hyperve network address-set create testAS
    hyperve network address-set add testAS 192.0.2.2

    hyperve network acl create allowping
    # shellcheck disable=2016
    hyperve network acl rule add allowping ingress action=allow protocol=icmp4 destination='\$testAS' # single quote to avoid expansion
    hyperve network set "${brName}" security.acls="allowping"
    ping -c2 192.0.2.2 > /dev/null

    # A rejected overlapping member leaves the applied set untouched.
    ! hyperve network address-set add testAS 192.0.2.0/24 || false
    nft list set inet hyperve testAS_ipv4 | grep -q "192.0.2.2"
    ping -c2 192.0.2.2 > /dev/null

    hyperve network address-set remove testAS 192.0.2.2
    hyperve network set "${brName}" security.acls=""
    hyperve network acl delete allowping
    hyperve network address-set delete testAS

    hyperve network address-set create testAS
    hyperve network address-set add testAS 192.0.2.2
    hyperve launch testimage testct2
    hyperve exec testct -- ip a add 192.0.2.3/24 dev eth0
    hyperve exec testct -- ip a add 2001:db8::3/64 dev eth0
    hyperve network acl create mixedACL
    # shellcheck disable=2016
    hyperve network acl rule add mixedACL ingress action=allow protocol=icmp4 destination='192.0.2.3,\$testAS'
    hyperve network set "${brName}" security.acls="mixedACL"
    ping -c2 192.0.2.2 > /dev/null
    ping -c2 192.0.2.3 > /dev/null
    hyperve network set "${brName}" security.acls=""
    hyperve network acl delete mixedACL
    hyperve network address-set rm testAS
    hyperve delete testct2 --force

    subnet=$(echo 192.0.2.2 | awk -F. '{print $1"."$2"."$3".0/24"}')
    hyperve network address-set create testAS
    hyperve network address-set add testAS "$subnet"
    hyperve network acl create cidrACL
    # shellcheck disable=2016
    hyperve network acl rule add cidrACL ingress action=allow protocol=icmp4 destination='\$testAS'
    hyperve network set "${brName}" security.acls="cidrACL"
    ping -c2 192.0.2.2 > /dev/null
    hyperve network set "${brName}" security.acls=""
    hyperve network acl delete cidrACL
    hyperve network address-set rm testAS

    # An IP range covering the container address is expanded and applied to the firewall.
    hyperve network address-set create testAS
    hyperve network address-set add testAS 192.0.2.1-192.0.2.5
    hyperve network acl create rangeACL
    # shellcheck disable=2016
    hyperve network acl rule add rangeACL ingress action=allow protocol=icmp4 destination='\$testAS'
    hyperve network set "${brName}" security.acls="rangeACL"
    ping -c2 192.0.2.2 > /dev/null
    hyperve network set "${brName}" security.acls=""
    hyperve network acl delete rangeACL
    hyperve network address-set rm testAS

    hyperve network address-set create testAS
    hyperve network address-set add testAS 192.0.2.1
    hyperve network acl create allowtcp8080
    # shellcheck disable=2016
    hyperve network acl rule add allowtcp8080 egress action=allow protocol=tcp destination_port="8080" destination='\$testAS'
    hyperve network set "${brName}" security.acls="allowtcp8080"
    nc -l -p 8080 -q0 -s 192.0.2.1 < /dev/null > /dev/null &
    nc -l -p 8080 -q0 -s 2001:db8::1 < /dev/null > /dev/null &

    # Give the listeners a chance to bind.
    sleep 1

    hyperve exec testct --disable-stdin -- nc -w2 192.0.2.1 8080
    hyperve network address-set add testAS 2001:db8::1
    hyperve exec testct --disable-stdin -- nc -w2 2001:db8::1 8080
    hyperve network address-set remove testAS 2001:db8::1
    ! hyperve exec testct --disable-stdin -- nc -w2 2001:db8::1 8080 || false
    hyperve network set "${brName}" security.acls=""
    hyperve network acl delete allowtcp8080
    hyperve network address-set rm testAS
    hyperve rm --force testct

    hyperve network delete "${brName}"
}
