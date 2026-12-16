test_network_acl() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Check basic ACL creation, listing, deletion and project namespacing support.
    ! hyperve network acl create 192.168.1.1 || false # Don't allow non-hostname compatible names.
    hyperve network acl create testacl
    hyperve network acl ls | grep testacl
    if hyperve project create testproj -c features.networks=true; then
        hyperve project create testproj2 -c features.networks=false
        hyperve network acl create testacl --project testproj
        hyperve project show testproj | grep testacl # Check project sees testacl using it.
        ! hyperve network acl create testacl --project testproj2 || false
        hyperve network acl ls --project testproj | grep testacl
        hyperve network acl delete testacl --project testproj
        ! hyperve network acl ls --project testproj | grep testacl || false
        hyperve project delete testproj
        hyperve project delete testproj2
    else
        echo "==> SKIP: Skipping project-specific network ACL tests as OVN isn't available"
    fi
    hyperve network acl delete testacl
    ! hyperve network acl ls | grep testacl || false
    hyperve network acl create testacl --description "Test description"
    hyperve network acl list | grep -q -F 'Test description'
    hyperve network acl show testacl | grep -q -F 'description: Test description'
    hyperve network acl delete testacl

    # ACL creation from stdin.
    cat << EOF | hyperve network acl create testacl
description: Test ACL
egress: []
ingress:
- action: allow
  source: 192.168.1.1/32
  destination: 192.168.1.2/32
  protocol: tcp
  source_port: ""
  destination_port: "22"
  icmp_type: ""
  icmp_code: ""
  description: ""
  state: enabled
config:
  user.mykey: foo
EOF
    hyperve network acl show testacl | grep "description: Test ACL"
    hyperve network acl show testacl | grep "action: allow"
    hyperve network acl show testacl | grep "source: 192.168.1.1/32"
    hyperve network acl show testacl | grep "destination: 192.168.1.2/32"
    hyperve network acl show testacl | grep 'destination_port: "22"'
    hyperve network acl show testacl | grep "user.mykey: foo"

    # ACL Patch. Check for merged config and replaced description, ingress and egress fields.
    hyperve query -X PATCH -d "{\\\"config\\\": {\\\"user.myotherkey\\\": \\\"bah\\\"}}" /1.0/network-acls/testacl
    hyperve network acl show testacl | grep "user.mykey: foo"
    hyperve network acl show testacl | grep "user.myotherkey: bah"
    hyperve network acl show testacl | grep 'description: ""'
    hyperve network acl show testacl | grep 'ingress: \[\]'
    hyperve network acl show testacl | grep 'egress: \[\]'

    # ACL edit from stdin.
    cat << EOF | hyperve network acl edit testacl
description: Test ACL updated
egress: []
ingress:
- action: allow
  source: 192.168.1.1/32
  destination: 192.168.1.2/32
  protocol: tcp
  source_port: ""
  destination_port: "22"
  icmp_type: ""
  icmp_code: ""
  description: "a rule description"
  state: enabled
config:
  user.mykey: foo
EOF
    hyperve network acl show testacl | grep "description: Test ACL updated"
    hyperve network acl show testacl | grep "description: a rule description"

    # ACL rule addition.
    ! hyperve network acl rule add testacl outbound || false                                          # Invalid direction
    ! hyperve network acl rule add testacl ingress invalidfield=foo || false                          # Invalid field
    ! hyperve network acl rule add testacl ingress action=accept || false                             # Invalid action
    ! hyperve network acl rule add testacl ingress action=allow state=foo || false                    # Invalid state
    ! hyperve network acl rule add testacl ingress action=allow source=foo || false                   # Invalid source
    ! hyperve network acl rule add testacl ingress action=allow destination=foo || false              # Invalid destination
    ! hyperve network acl rule add testacl ingress action=allow source_port=foo || false              # Invalid source port
    ! hyperve network acl rule add testacl ingress action=allow destination_port=foo || false         # Invalid destination port
    ! hyperve network acl rule add testacl ingress action=allow source_port=999999999 || false        # Invalid source port
    ! hyperve network acl rule add testacl ingress action=allow destination_port=999999999 || false   # Invalid destination port
    ! hyperve network acl rule add testacl ingress action=allow protocol=foo || false                 # Invalid protocol
    ! hyperve network acl rule add testacl ingress action=allow protocol=udp icmp_code=1 || false     # Invalid icmp combination
    ! hyperve network acl rule add testacl ingress action=allow protocol=icmp4 icmp_code=256 || false # Invalid icmp combination
    ! hyperve network acl rule add testacl ingress action=allow protocol=icmp6 icmp_type=-1 || false  # Invalid icmp combination

    hyperve network acl rule add testacl ingress action=allow source=192.168.1.2/32 protocol=tcp destination=192.168.1.1-192.168.1.3 destination_port="22, 2222-2223" --description "Test ACL rule description"
    ! hyperve network acl rule add testacl ingress action=allow source=192.168.1.2/32 protocol=tcp destination=192.168.1.1-192.168.1.3 destination_port=22,2222-2223 --description "Test ACL rule description" || false # Dupe rule detection
    hyperve network acl show testacl | grep "destination: 192.168.1.1-192.168.1.3"
    hyperve network acl show testacl | grep -c2 'state: enabled' # Default state enabled for new rules.
    hyperve network acl show testacl | grep "description: Test ACL rule description"

    # ACL rule removal.
    hyperve network acl rule add testacl ingress action=allow source=192.168.1.3/32 protocol=tcp destination=192.168.1.1-192.168.1.3 destination_port=22,2222-2223 description="removal rule test"
    ! hyperve network acl rule remove testacl ingress || false                                 # Fail if match multiple rules with no filter and no --force.
    ! hyperve network acl rule remove testacl ingress destination_port=22,2222-2223 || false   # Fail if match multiple rules with filter and no --force.
    hyperve network acl rule remove testacl ingress description="removal rule test"            # Single matching rule removal.
    ! hyperve network acl rule remove testacl ingress description="removal rule test" || false # No match for removal fails.
    hyperve network acl rule remove testacl ingress --force                                    # Remove all ingress rules.
    hyperve network acl show testacl | grep 'ingress: \[\]'                                    # Check all ingress rules removed.

    # ACL rename.
    ! hyperve network acl rename testacl 192.168.1.1 || false # Don't allow non-hostname compatible names.
    hyperve network acl rename testacl testacl2
    hyperve network acl show testacl2

    # ACL custom config.
    hyperve network acl set testacl2 user.somekey foo
    hyperve network acl get testacl2 user.somekey | grep foo
    ! hyperve network acl set testacl2 non.userkey || false
    hyperve network acl unset testacl2 user.somekey
    ! hyperve network acl get testacl2 user.somekey | grep foo || false

    hyperve network acl delete testacl2

    # Verify ACL changes work when the ACL is used by an instance NIC in a different project.
    brName="inct$$"
    projName="testacl3306"
    hyperve network create "${brName}" ipv4.address=192.0.2.1/24 ipv6.address=none
    hyperve network acl create "${brName}A"
    hyperve project create "${projName}" -c features.images=false
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")" --project "${projName}"
    hyperve init testimage "${projName}c1" --project "${projName}"
    hyperve config device add "${projName}c1" eth0 nic network="${brName}" security.acls="${brName}A" --project "${projName}"

    hyperve network acl rule add "${brName}A" ingress action=allow source=192.0.2.2/32

    hyperve delete -f "${projName}c1" --project "${projName}"
    hyperve profile device remove default root --project "${projName}"
    hyperve project delete "${projName}"
    hyperve network acl delete "${brName}A"
    hyperve network delete "${brName}"
}
