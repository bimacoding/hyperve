test_container_devices_nic_bridged_vlan() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"
    prefix="incvlan$$"
    bridgeDriver=${HYPERVE_NIC_BRIDGED_DRIVER:-"native"}

    if [ "$bridgeDriver" != "native" ] && [ "$bridgeDriver" != "openvswitch" ]; then
        echo "Unrecognised bridge driver: ${bridgeDriver}"
        false
    fi

    # Standard bridge with random subnet.
    hyperve network create "${prefix}"
    hyperve network set "${prefix}" bridge.driver "${bridgeDriver}"

    if [ "$bridgeDriver" = "native" ]; then
        if ! grep "1" "/sys/class/net/${prefix}/bridge/vlan_filtering"; then
            echo "vlan filtering not enabled on managed bridge interface"
            false
        fi

        if ! grep "1" "/sys/class/net/${prefix}/bridge/default_pvid"; then
            echo "vlan default PVID not 1 on managed bridge interface"
            false
        fi

        # Make sure VLAN filtering on bridge is disabled initially (for IP filtering tests).
        echo 0 > "/sys/class/net/${prefix}/bridge/vlan_filtering"
    fi

    # Create profile for new containers.
    hyperve profile copy default "${prefix}"

    # Modify profile nictype and parent in atomic operation to ensure validation passes.
    hyperve profile show "${prefix}" | sed "s/nictype: p2p/nictype: bridged\\n    parent: ${prefix}/" | hyperve profile edit "${prefix}"

    # Test tagged VLAN traffic is allowed when VLAN filtering and IP filtering are disabled.
    hyperve launch testimage "${prefix}-ctA" -p "${prefix}"
    hyperve launch testimage "${prefix}-ctB" -p "${prefix}"
    hyperve exec "${prefix}-ctA" -- ip link add link eth0 name eth0.2 type vlan id 2
    hyperve exec "${prefix}-ctA" -- ip link set eth0.2 up
    hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0.2
    hyperve exec "${prefix}-ctB" -- ip link add link eth0 name eth0.2 type vlan id 2
    hyperve exec "${prefix}-ctB" -- ip link set eth0.2 up
    hyperve exec "${prefix}-ctB" -- ip a add 192.0.2.2/24 dev eth0.2
    hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
    hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
    hyperve stop -f "${prefix}-ctA"

    # Test tagged VLAN traffic is filtered when IP filtering is enabled.
    if [ "$bridgeDriver" = "native" ]; then
        hyperve config device override "${prefix}-ctA" eth0 security.ipv4_filtering=true
        hyperve start "${prefix}-ctA"
        hyperve exec "${prefix}-ctA" -- ip link add link eth0 name eth0.2 type vlan id 2
        hyperve exec "${prefix}-ctA" -- ip link set eth0.2 up
        hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0.2
        ! hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2 || false
        ! hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1 || false
        hyperve stop -f "${prefix}-ctA"
        hyperve config device remove "${prefix}-ctA" eth0
    fi

    # Test tagged VLAN traffic is filtered when using MAC filtering with spoofed MAC address.
    if [ "$bridgeDriver" = "native" ]; then
        hyperve config device override "${prefix}-ctA" eth0 security.mac_filtering=true
        hyperve start "${prefix}-ctA"
        hyperve exec "${prefix}-ctA" -- ip link add link eth0 name eth0.2 type vlan id 2
        hyperve exec "${prefix}-ctA" -- ip link set eth0.2 up
        hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0.2
        hyperve exec "${prefix}-ctA" -- ip link set eth0.2 address 10:66:6a:92:f3:c1
        ! hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2 || false
        ! hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1 || false
        hyperve stop -f "${prefix}-ctA"
        hyperve config device remove "${prefix}-ctA" eth0
    fi

    # Test VLAN validation.
    hyperve config device override "${prefix}-ctA" eth0 vlan=2                      # Test valid untagged VLAN ID.
    hyperve config device set "${prefix}-ctA" eth0 vlan.tagged="3, 4,5"             # Test valid tagged VLAN ID list.
    hyperve config device set "${prefix}-ctA" eth0 vlan.tagged="3,4-6"              # Test valid tagged VLAN ID list with range.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged=3,2,4              # Test same tagged VLAN ID as untagged VLAN ID.
    ! hyperve config device set "${prefix}-ctA" eth0 security.ipv4_filtering = true # Can't use IP filtering with VLANs.
    ! hyperve config device set "${prefix}-ctA" eth0 security.ipv6_filtering = true # Can't use IP filtering with VLANs.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan = invalid                 # Check invalid VLAN ID.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan = 4096                    # Check out of range VLAN ID.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan = 0                       # Check out of range VLAN ID.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged = 5,invalid, 6     # Check invalid VLAN ID list.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged=-1                 # Check out of range VLAN ID list.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged=4096               # Check out of range VLAN ID list.
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged=1,2,-3-4           # Check invalid VLAN ID range input
    ! hyperve config device set "${prefix}-ctA" eth0 vlan.tagged=1,2,4-3            # Check invalid VLAN ID range boundary (declining range)
    hyperve config device remove "${prefix}-ctA" eth0

    # Test untagged VLANs (and that tagged VLANs are filtered).
    if [ "$bridgeDriver" = "native" ]; then
        echo 1 > "/sys/class/net/${prefix}/bridge/vlan_filtering"
    fi

    hyperve config device override "${prefix}-ctA" eth0 vlan=2
    hyperve start "${prefix}-ctA"
    hyperve exec "${prefix}-ctA" -- ip link set eth0 up
    hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0
    hyperve exec "${prefix}-ctA" -- ip link add link eth0 name eth0.3 type vlan id 3
    hyperve exec "${prefix}-ctA" -- ip link set eth0.3 up
    hyperve exec "${prefix}-ctA" -- ip a add 192.0.3.1/24 dev eth0.3
    hyperve stop -f "${prefix}-ctB"
    hyperve config device override "${prefix}-ctB" eth0 vlan=2
    hyperve start "${prefix}-ctB"
    hyperve exec "${prefix}-ctB" -- ip link set eth0 up
    hyperve exec "${prefix}-ctB" -- ip a add 192.0.2.2/24 dev eth0
    hyperve exec "${prefix}-ctB" -- ip link add link eth0 name eth0.3 type vlan id 3
    hyperve exec "${prefix}-ctB" -- ip link set eth0.3 up
    hyperve exec "${prefix}-ctB" -- ip a add 192.0.3.2/24 dev eth0.3
    hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
    hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
    ! hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.3.2 || false
    ! hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.3.1 || false
    hyperve stop -f "${prefix}-ctA"
    hyperve config device remove "${prefix}-ctA" eth0
    hyperve stop -f "${prefix}-ctB"
    hyperve config device remove "${prefix}-ctB" eth0

    # Test tagged VLANs (and that vlan=none filters untagged frames).
    if [ "$bridgeDriver" = "native" ]; then
        echo 1 > "/sys/class/net/${prefix}/bridge/vlan_filtering"
    fi

    hyperve config device override "${prefix}-ctA" eth0 vlan.tagged=2 vlan=none
    hyperve start "${prefix}-ctA"
    hyperve exec "${prefix}-ctA" -- ip link set eth0 up
    hyperve exec "${prefix}-ctA" -- ip a add 192.0.3.1/24 dev eth0
    hyperve exec "${prefix}-ctA" -- ip link add link eth0 name eth0.2 type vlan id 2
    hyperve exec "${prefix}-ctA" -- ip link set eth0.2 up
    hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0.2
    hyperve config device override "${prefix}-ctB" eth0 vlan.tagged=2 vlan=none
    hyperve start "${prefix}-ctB"
    hyperve exec "${prefix}-ctB" -- ip link set eth0 up
    hyperve exec "${prefix}-ctB" -- ip a add 192.0.3.2/24 dev eth0
    hyperve exec "${prefix}-ctB" -- ip link add link eth0 name eth0.2 type vlan id 2
    hyperve exec "${prefix}-ctB" -- ip link set eth0.2 up
    hyperve exec "${prefix}-ctB" -- ip a add 192.0.2.2/24 dev eth0.2
    hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
    hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
    ! hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.3.2 || false
    ! hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.3.1 || false
    hyperve stop -f "${prefix}-ctA"
    hyperve config device remove "${prefix}-ctA" eth0
    hyperve stop -f "${prefix}-ctB"
    hyperve config device remove "${prefix}-ctB" eth0

    # Test custom default VLAN PVID is respected on unmanaged native bridge.
    if [ "$bridgeDriver" = "native" ]; then
        ip link add "${prefix}B" type bridge
        ip link set "${prefix}B" up
        echo 0 > "/sys/class/net/${prefix}B/bridge/vlan_filtering"
        echo 2 > "/sys/class/net/${prefix}B/bridge/default_pvid"
        hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan.tagged=3
        ! hyperve start "${prefix}-ctA" # Check it fails to start with vlan_filtering disabled.
        echo 1 > "/sys/class/net/${prefix}B/bridge/vlan_filtering"
        hyperve start "${prefix}-ctA"
        hyperve exec "${prefix}-ctA" -- ip link set eth0 up
        hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0
        hyperve config device override "${prefix}-ctB" eth0 parent="${prefix}B" vlan=2 # Specify VLAN 2 explicitly (ctA is implicit).
        hyperve start "${prefix}-ctB"
        hyperve exec "${prefix}-ctB" -- ip link set eth0 up
        hyperve exec "${prefix}-ctB" -- ip a add 192.0.2.2/24 dev eth0
        hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
        hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
        hyperve stop -f "${prefix}-ctA"
        hyperve config device remove "${prefix}-ctA" eth0
        hyperve stop -f "${prefix}-ctB"
        hyperve config device remove "${prefix}-ctB" eth0

        # Test ingress VLAN validation.
        ! hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan.ingress=3 || false                                                  # Check untagged VLAN ID is required.
        ! hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan=2 vlan.ingress=3 || false                                           # Check MAC filtering is required.
        ! hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan=2 vlan.ingress=2 security.mac_filtering=true || false               # Check same ingress VLAN ID as untagged VLAN ID.
        ! hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan=2 vlan.ingress=3 vlan.tagged=3 security.mac_filtering=true || false # Check same ingress VLAN ID as tagged VLAN ID.
        ! hyperve config device override "${prefix}-ctA" eth0 parent="${prefix}B" vlan=2 vlan.ingress=0 security.mac_filtering=true || false               # Check ingress VLAN ID 0.
        ! hyperve network create "${prefix}P" --type=physical parent="${prefix}B" vlan.ingress=3 || false                                                  # Check untagged VLAN ID is required on networks.
        ! hyperve network create "${prefix}P" --type=physical parent="${prefix}B" vlan=3 vlan.ingress=3 || false                                           # Check same ingress VLAN ID as untagged VLAN ID on networks.

        # Test private VLANs, each container sends on the other one's ingress VLAN (physical NICs with a bridge parent behave as bridged).
        hyperve config device override "${prefix}-ctA" eth0 nictype=physical parent="${prefix}B" vlan=2 vlan.ingress=3 security.mac_filtering=true
        hyperve start "${prefix}-ctA"
        hyperve exec "${prefix}-ctA" -- ip link set eth0 up
        hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth0
        hyperve config device override "${prefix}-ctB" eth0 parent="${prefix}B" vlan=3 vlan.ingress=2 security.mac_filtering=true
        hyperve start "${prefix}-ctB"
        hyperve exec "${prefix}-ctB" -- ip link set eth0 up
        hyperve exec "${prefix}-ctB" -- ip a add 192.0.2.2/24 dev eth0
        ctAHost=$(hyperve config get "${prefix}-ctA" volatile.eth0.host_name)
        ctAHwaddr=$(hyperve config get "${prefix}-ctA" volatile.eth0.hwaddr)
        bridge vlan show dev "${ctAHost}" | grep -F " 3"
        bridge fdb show dev "${ctAHost}" vlan 3 | grep -F "${ctAHwaddr}" | grep -F "static"
        hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
        hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
        hyperve stop -f "${prefix}-ctA"
        hyperve config device remove "${prefix}-ctA" eth0

        # Test the same through a physical network backed by the bridge.
        hyperve network create "${prefix}P" --type=physical parent="${prefix}B" vlan=2 vlan.ingress=3
        hyperve config device add "${prefix}-ctA" eth1 nic network="${prefix}P" name=eth1 security.mac_filtering=true
        hyperve start "${prefix}-ctA"
        hyperve exec "${prefix}-ctA" -- ip link set eth1 up
        hyperve exec "${prefix}-ctA" -- ip a add 192.0.2.1/24 dev eth1
        hyperve exec "${prefix}-ctA" -- ping -c2 -W5 192.0.2.2
        hyperve exec "${prefix}-ctB" -- ping -c2 -W5 192.0.2.1
        hyperve stop -f "${prefix}-ctA"
        hyperve config device remove "${prefix}-ctA" eth1
        hyperve stop -f "${prefix}-ctB"
        hyperve config device remove "${prefix}-ctB" eth0
        hyperve network delete "${prefix}P"
        ip link delete "${prefix}B"
    fi

    # Cleanup.
    hyperve delete -f "${prefix}-ctA"
    hyperve delete -f "${prefix}-ctB"
    hyperve profile delete "${prefix}"
    hyperve network delete "${prefix}"
}
