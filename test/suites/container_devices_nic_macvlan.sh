test_container_devices_nic_macvlan() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ctName="nt$$"
    ipRand=$(shuf -i 0-9 -n 1)

    # Create dummy interface for use as parent.
    ip link add "${ctName}" type dummy
    ip link set "${ctName}" up

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    # Test pre-launch profile config is applied at launch.
    hyperve profile copy default "${ctName}"

    # Modify profile nictype and parent in atomic operation to ensure validation passes.
    hyperve profile show "${ctName}" | sed "s/nictype: p2p/nictype: macvlan\\n    parent: ${ctName}/" | hyperve profile edit "${ctName}"
    hyperve profile device set "${ctName}" eth0 mtu "1400"

    hyperve launch testimage "${ctName}" -p "${ctName}"
    hyperve exec "${ctName}" -- ip addr add "192.0.2.1${ipRand}/24" dev eth0
    hyperve exec "${ctName}" -- ip addr add "2001:db8::1${ipRand}/64" dev eth0

    # Check custom MTU is applied if feature available in HyperVE.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! hyperve exec "${ctName}" -- ip link show eth0 | grep "mtu 1400"; then
            echo "mtu invalid"
            false
        fi
    fi

    #Spin up another container with multiple IPs.
    hyperve launch testimage "${ctName}2" -p "${ctName}"
    hyperve exec "${ctName}2" -- ip addr add "192.0.2.2${ipRand}/24" dev eth0
    hyperve exec "${ctName}2" -- ip addr add "2001:db8::2${ipRand}/64" dev eth0

    # Check comms between containers.
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.2${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::2${ipRand}"
    hyperve exec "${ctName}2" -- ping -c2 -W5 "192.0.2.1${ipRand}"
    hyperve exec "${ctName}2" -- ping6 -c2 -W5 "2001:db8::1${ipRand}"

    # Test hot plugging a container nic with different settings to profile with the same name.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=macvlan \
        name=eth0 \
        parent="${ctName}" \
        mtu=1401

    # Check custom MTU is applied on hot-plug.
    if ! hyperve exec "${ctName}" -- ip link show eth0 | grep "mtu 1401"; then
        echo "mtu invalid"
        false
    fi

    # Check that MTU is inherited from parent device when not specified on device.
    ip link set "${ctName}" mtu 1405
    hyperve config device unset "${ctName}" eth0 mtu
    if ! hyperve exec "${ctName}" -- grep "1405" /sys/class/net/eth0/mtu; then
        echo "mtu not inherited from parent"
        false
    fi

    # Check volatile cleanup on stop.
    hyperve stop -f "${ctName}"
    if hyperve config show "${ctName}" | grep volatile.eth0 | grep -v volatile.eth0.hwaddr; then
        echo "unexpected volatile key remains"
        false
    fi

    hyperve start "${ctName}"
    hyperve config device remove "${ctName}" eth0

    # Test hot plugging macvlan device based on vlan parent.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=macvlan \
        parent="${ctName}" \
        name=eth0 \
        vlan=10 \
        mtu=1402

    # Check custom MTU is applied.
    if ! hyperve exec "${ctName}" -- ip link show eth0 | grep "mtu 1402"; then
        echo "mtu invalid"
        false
    fi

    # Check VLAN interface created
    if ! grep "1" "/sys/class/net/${ctName}.10/carrier"; then
        echo "vlan interface not created"
        false
    fi

    # Remove device from container, this should also remove created VLAN parent device.
    hyperve config device remove "${ctName}" eth0

    # Check parent device is still up.
    if ! grep "1" "/sys/class/net/${ctName}/carrier"; then
        echo "parent is down"
        false
    fi

    # Test using macvlan network.

    # Create macvlan network and add NIC device using that network.
    hyperve network create "${ctName}net" --type=macvlan parent="${ctName}"
    hyperve config device add "${ctName}" eth0 nic \
        network="${ctName}net" \
        name=eth0
    hyperve exec "${ctName}" -- ip addr add "192.0.2.1${ipRand}/24" dev eth0
    hyperve exec "${ctName}" -- ip addr add "2001:db8::1${ipRand}/64" dev eth0
    hyperve exec "${ctName}" -- ip link set eth0 up
    hyperve exec "${ctName}" -- ping -c2 -W5 "192.0.2.2${ipRand}"
    hyperve exec "${ctName}" -- ping6 -c2 -W5 "2001:db8::2${ipRand}"
    hyperve config device remove "${ctName}" eth0

    # Test attached key.
    hyperve config device add "${ctName}" eth0 nic network="${ctName}net" name=eth0
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "up" ]
    hyperve config device set "${ctName}" eth0 attached=false
    ! hyperve file pull "${ctName}/sys/class/net/eth0/operstate" - || false
    hyperve config device set "${ctName}" eth0 attached=true
    hyperve exec "${ctName}" ip link set eth0 up
    [ "$(hyperve file pull "${ctName}/sys/class/net/eth0/operstate" -)" = "up" ]
    hyperve config device remove "${ctName}" eth0

    hyperve network delete "${ctName}net"

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    # Cleanup.
    hyperve delete "${ctName}" -f
    hyperve delete "${ctName}2" -f
    hyperve profile delete "${ctName}"
    ip link delete "${ctName}" type dummy
}
