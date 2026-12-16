test_container_devices_nic_physical() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ctName="nt$$"
    dummyMAC="aa:3b:97:97:0f:d5"
    ctMAC="0a:92:a7:0d:b7:d9"

    networkName="testnet"

    # Create dummy interface for use as parent.
    ip link add "${ctName}" address "${dummyMAC}" type dummy

    # Record how many nics we started with.
    startNicCount=$(find /sys/class/net | wc -l)

    # Create test container from default profile.
    hyperve init testimage "${ctName}"

    # Add physical device to container/
    hyperve config device add "${ctName}" eth0 nic \
        nictype=physical \
        parent="${ctName}" \
        name=eth0 \
        mtu=1400 \
        hwaddr="${ctMAC}"

    # Launch container and check it has nic applied correctly.
    hyperve start "${ctName}"

    # Check custom MTU is applied if feature available in HyperVE.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth0/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check custom MAC is applied in container.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Check volatile cleanup on stop.
    hyperve stop -f "${ctName}"
    if hyperve config show "${ctName}" | grep volatile.eth0; then
        echo "unexpected volatile key remains"
        false
    fi

    # Check original MTU is restored on physical device.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! grep "1500" /sys/class/net/"${ctName}"/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check original MAC is restored on physical device.
    if ! grep -Fix "${dummyMAC}" /sys/class/net/"${ctName}"/address; then
        echo "mac invalid"
        false
    fi

    # Remove boot time physical device and check MTU is restored.
    hyperve start "${ctName}"
    hyperve config device remove "${ctName}" eth0

    # Check original MTU is restored on physical device.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! grep "1500" /sys/class/net/"${ctName}"/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check original MAC is restored on physical device.
    if ! grep -Fix "${dummyMAC}" /sys/class/net/"${ctName}"/address; then
        echo "mac invalid"
        false
    fi

    # Test hot-plugging physical device based on vlan parent.
    # Make the MTU higher than the original boot time 1400 MTU above to check that the
    # parent device's MTU is reset on removal to the pre-boot value on host (expect >=1500).
    ip link set "${ctName}" up #VLAN requires parent nic be up.
    hyperve config device add "${ctName}" eth0 nic \
        nictype=physical \
        parent="${ctName}" \
        name=eth0 \
        vlan=10 \
        hwaddr="${ctMAC}" \
        mtu=1401 #Higher than 1400 boot time value above

    # Check custom MTU is applied if feature available in HyperVE.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! hyperve exec "${ctName}" -- grep "1401" /sys/class/net/eth0/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check custom MAC is applied in container.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Remove hot-plugged physical device and check MTU is restored.
    hyperve config device remove "${ctName}" eth0

    # Check original MTU is restored on physical device.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! grep "1500" /sys/class/net/"${ctName}"/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check original MAC is restored on physical device.
    if ! grep -Fix "${dummyMAC}" /sys/class/net/"${ctName}"/address; then
        echo "mac invalid"
        false
    fi

    # Test hot-plugging physical device based on existing parent.
    # Make the MTU higher than the original boot time 1400 MTU above to check that the
    # parent device's MTU is reset on removal to the pre-boot value on host (expect >=1500).
    hyperve config device add "${ctName}" eth0 nic \
        nictype=physical \
        parent="${ctName}" \
        name=eth0 \
        hwaddr="${ctMAC}" \
        mtu=1402 #Higher than 1400 boot time value above

    # Check custom MTU is applied if feature available in HyperVE.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! hyperve exec "${ctName}" -- grep "1402" /sys/class/net/eth0/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check custom MAC is applied in container.
    if ! hyperve exec "${ctName}" -- grep -Fix "${ctMAC}" /sys/class/net/eth0/address; then
        echo "mac invalid"
        false
    fi

    # Test removing a physical device an check its MTU gets restored to default 1500 mtu
    hyperve config device remove "${ctName}" eth0

    # Check original MTU is restored on physical device.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! grep "1500" /sys/class/net/"${ctName}"/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check original MAC is restored on physical device.
    if ! grep -Fix "${dummyMAC}" /sys/class/net/"${ctName}"/address; then
        echo "mac invalid"
        false
    fi

    # Test hot-plugging physical device based on existing parent with new name that LXC doesn't know about.
    hyperve config device add "${ctName}" eth1 nic \
        nictype=physical \
        parent="${ctName}" \
        hwaddr="${ctMAC}" \
        mtu=1402 #Higher than 1400 boot time value above

    # Stop the container, LXC doesn't know about the nic, so we will rely on HyperVE to restore it.
    hyperve stop -f "${ctName}"

    # Check original MTU is restored on physical device.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! grep "1500" /sys/class/net/"${ctName}"/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

    # Check original MAC is restored on physical device.
    if ! grep -Fix "${dummyMAC}" /sys/class/net/"${ctName}"/address; then
        echo "mac invalid"
        false
    fi

    # create a dummy test network of type physical
    hyperve network create "${networkName}" --type=physical parent="${ctName}" mtu=1400

    # remove existing device nic of the container
    hyperve config device remove "${ctName}" eth1

    # Test adding a physical network to container
    hyperve config device add "${ctName}" eth1 nic \
        network="${networkName}"

    # Check that network config has been applied
    if ! hyperve config show "${ctName}" | grep "network: ${networkName}"; then
        echo "no network configuration detected"
        false
    fi

    # Check container can start with the physical network configuration
    hyperve start "${ctName}"

    # Check custom MTU is applied if feature available in HyperVE.
    if hyperve info | grep 'network_phys_macvlan_mtu: "true"'; then
        if ! hyperve exec "${ctName}" -- grep "1400" /sys/class/net/eth1/mtu; then
            echo "mtu invalid"
            false
        fi
    fi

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

    hyperve delete "${ctName}" -f

    hyperve network delete "${networkName}"

    # Check we haven't left any NICS lying around.
    endNicCount=$(find /sys/class/net | wc -l)
    if [ "$startNicCount" != "$endNicCount" ]; then
        echo "leftover NICS detected"
        false
    fi

    # Remove dummy interface (should still exist).
    ip link delete "${ctName}"
}
