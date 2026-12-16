test_guestapi_vm() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return
    fi

    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    hyperve network create hypervebr0
    hyperve profile device remove default eth0
    hyperve profile device add default eth0 nic network=hypervebr0 name=eth0

    # Use non-shared memory so the VMs can get transparent huge pages.
    hyperve profile set default security.nesting=true

    poolName="vmpool$$"

    echo "==> Create storage pool"
    hyperve storage create "${poolName}" dir

    echo "==> Create VM and boot"
    hyperve init images:debian/13 v1 --vm -s "${poolName}"
    hyperve start v1
    hyperve wait v1 agent --timeout=90 --interval=1
    hyperve info v1

    # Install curl
    hyperve exec v1 -- sh -c "apt-get update && apt-get install --no-install-recommends --yes curl"

    echo "==> Checking guestapi is working"

    # guestapi is enabled by default and should work
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0 | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/devices | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/config | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/meta-data | grep -q '#cloud-config'

    hyperve restart v1
    hyperve wait v1 agent --timeout=90 --interval=1

    # guestapi should be running after restart
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0 | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/devices | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/config | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/meta-data | grep -q '#cloud-config'

    # Disable guestapi
    hyperve config set v1 security.guestapi false

    echo "==> Checking guestapi is not working"

    ! hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0 || false

    hyperve restart v1
    hyperve wait v1 agent --timeout=90 --interval=1

    # guestapi should not be running after restart
    ! hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0 || false

    echo "==> Checking guestapi can be enabled live"

    # Enable guestapi
    hyperve config set v1 security.guestapi true

    # guestapi should be running after the config is enabled
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0 | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/devices | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/config | jq
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock http://custom.socket/1.0/meta-data | grep -q '#cloud-config'

    # test instance Ready state
    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock -X PATCH -d '{\"state\":\"Ready\"}' http://custom.socket/1.0
    [ "$(hyperve config get v1 volatile.last_state.ready)" = "true" ]

    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock -X PATCH -d '{\"state\":\"Started\"}' http://custom.socket/1.0
    [ "$(hyperve config get v1 volatile.last_state.ready)" = "false" ]

    hyperve exec v1 -- curl -s --unix-socket /dev/hyperve/sock -X PATCH -d '{\"state\":\"Ready\"}' http://custom.socket/1.0
    [ "$(hyperve config get v1 volatile.last_state.ready)" = "true" ]
    hyperve stop -f v1
    sleep 5
    [ "$(hyperve config get v1 volatile.last_state.ready)" = "false" ]

    # Test nested VM functionality.
    hyperve start v1
    hyperve wait v1 agent --timeout=90 --interval=1
    sleep 30

    # Install HyperVE
    curl -sL https://pkgs.zabbly.com/get/hyperve-daily | hyperve exec v1 -- sh
    hyperve exec v1 -- hyperve admin init --auto
    hyperve exec v1 -- hyperve launch images:debian/13 v1v1 --vm
    sleep 30
    hyperve exec v1 -- hyperve info v1v1 | grep -F RUNNING

    echo "==> Deleting VM"
    hyperve delete -f v1

    echo "==> Deleting storage pool"
    hyperve storage delete "${poolName}"

    echo "==> Restoring profile and deleting network"
    hyperve profile device remove default eth0
    hyperve profile device add default eth0 nic nictype=p2p name=eth0
    hyperve profile unset default security.nesting
    hyperve network delete hypervebr0
}
