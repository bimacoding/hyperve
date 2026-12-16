test_cloud_init_vm() {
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

    echo "==> Create VM with cloud-init user data"
    hyperve init images:debian/13/cloud v1 --vm -s "${poolName}"
    hyperve config set v1 cloud-init.user-data=- << EOF
#cloud-config
runcmd:
  - [ touch, /root/cloud-init-ran ]
EOF
    [ "$(hyperve config get v1 volatile.apply_template)" = "create" ]

    # The agent seeds cloud-init on first boot and reboots once, then comes up.
    echo "==> Boot the VM"
    hyperve start v1
    for _ in $(seq 300); do
        hyperve exec v1 -- true > /dev/null 2>&1 && break
        sleep 1
    done
    hyperve exec v1 -- true
    [ "$(hyperve config get v1 volatile.apply_template)" = "" ]
    [ "$(hyperve config get v1 volatile.vm.needs_reset)" = "" ]

    # Check that cloud-init consumed the seed.
    hyperve exec v1 -- test -e /var/lib/cloud/seed/nocloud-net/user-data
    for _ in $(seq 60); do
        hyperve exec v1 -- test -e /root/cloud-init-ran && break
        sleep 1
    done
    hyperve exec v1 -- test -e /root/cloud-init-ran

    # Check that the VM stays up rather than rebooting again.
    bootID="$(hyperve exec v1 -- cat /proc/sys/kernel/random/boot_id)"
    sleep 30
    [ "$(hyperve exec v1 -- cat /proc/sys/kernel/random/boot_id)" = "${bootID}" ]

    # A restart must not seed cloud-init again.
    echo "==> Restart the VM"
    hyperve restart v1
    for _ in $(seq 300); do
        hyperve exec v1 -- true > /dev/null 2>&1 && break
        sleep 1
    done
    hyperve exec v1 -- true
    [ "$(hyperve config get v1 volatile.apply_template)" = "" ]
    bootID="$(hyperve exec v1 -- cat /proc/sys/kernel/random/boot_id)"
    sleep 30
    [ "$(hyperve exec v1 -- cat /proc/sys/kernel/random/boot_id)" = "${bootID}" ]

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
