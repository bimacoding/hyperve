cpu_vm_wait_count() {
    # Wait for the VM to show the expected CPU count (hotplugged CPUs take a moment to come online).
    # shellcheck disable=2039,3043
    local vmName expected i
    vmName="${1}"
    expected="${2}"

    for i in $(seq 30); do
        if [ "$(hyperve exec "${vmName}" -- ls /sys/devices/system/cpu | grep -Ec 'cpu[[:digit:]]+')" -eq "${expected}" ]; then
            return 0
        fi

        sleep 1
    done

    echo "VM ${vmName} CPU count didn't reach ${expected} after ${i}s"
    return 1
}

cpu_vm_wait_metrics() {
    # Wait for the VM's effective CPU count in the metrics, which are cached for 8s.
    # shellcheck disable=2039,3043
    local vmName expected i
    vmName="${1}"
    expected="${2}"

    for i in $(seq 30); do
        if hyperve query /1.0/metrics | grep -qxF "hyperve_cpu_effective_total{name=\"${vmName}\",project=\"default\",type=\"virtual-machine\"} ${expected}"; then
            return 0
        fi

        sleep 1
    done

    echo "VM ${vmName} effective CPU count in the metrics didn't reach ${expected} after ${i}s"
    return 1
}

test_cpu_vm() {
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

    architecture="$(uname -m)"
    if [ "${architecture}" != "x86_64" ] && [ "${architecture}" != "s390x" ]; then
        echo "==> SKIP: CPU hotplugging not supported on ${architecture}"
        export TEST_UNMET_REQUIREMENT="CPU hotplugging not supported on ${architecture}"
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

    echo "==> Create ephemeral VM and boot"
    hyperve launch images:debian/13 v1 --vm -s "${poolName}" --ephemeral
    hyperve wait v1 agent --timeout=90 --interval=1
    hyperve info v1

    # Get number of CPUs
    # shellcheck disable=SC2010
    cpuCount="$(ls /sys/devices/system/cpu | grep -Ec 'cpu[[:digit:]]+')"

    # VMs should have only 1 CPU per default
    cpu_vm_wait_count v1 1
    cpu_vm_wait_metrics v1 1

    # Set valid CPU limits (low to high)
    for i in $(seq 2 "${cpuCount}"); do
        hyperve config set v1 limits.cpu="${i}"
        cpu_vm_wait_count v1 "${i}"
    done

    # Try setting more CPUs than available
    ! hyperve config set v1 limits.cpu="$((cpuCount + 1))" || false

    # Set valid CPU limits (high to low)
    for i in $(seq "${cpuCount}" -1 1); do
        hyperve config set v1 limits.cpu="${i}"
        cpu_vm_wait_count v1 "${i}"
    done

    # Try doing pinning while VM is running (shouldn't work)
    ! hyperve config set v1 limits.cpu=1,2 || false

    # Set max CPU count
    hyperve config set v1 limits.cpu="${cpuCount}"
    cpu_vm_wait_count v1 "${cpuCount}"

    # Unset CPU limit
    hyperve config unset v1 limits.cpu

    # Unsetting the limit should leave the VM with 1 CPU
    cpu_vm_wait_count v1 1

    echo "==> Stopping and deleting ephemeral VM"
    hyperve stop -f v1
    ! hyperve info v1 || false

    if [ "${cpuCount}" -ge 3 ]; then
        echo "==> Restore the VM state after CPU changes"
        # Older QEMU loses ACPI events to vCPUs plugged by a restore, so each direction gets a fresh VM.
        hyperve launch images:debian/13 v2 --vm -s "${poolName}" -c limits.cpu=2 -c migration.stateful=true -d root,size.state=2GiB
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve config set v2 limits.cpu=3
        cpu_vm_wait_count v2 3
        hyperve stop --stateful v2
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        cpu_vm_wait_count v2 3
        hyperve delete -f v2

        hyperve launch images:debian/13 v2 --vm -s "${poolName}" -c limits.cpu=3 -c migration.stateful=true -d root,size.state=2GiB
        hyperve wait v2 agent --timeout=90 --interval=1
        hyperve config set v2 limits.cpu=2
        cpu_vm_wait_count v2 2
        hyperve stop --stateful v2
        hyperve start v2
        hyperve wait v2 agent --timeout=90 --interval=1
        cpu_vm_wait_count v2 2
        hyperve delete -f v2
    fi

    echo "==> Deleting storage pool"
    hyperve storage delete "${poolName}"

    echo "==> Restoring profile and deleting network"
    hyperve profile device remove default eth0
    hyperve profile device add default eth0 nic nictype=p2p name=eth0
    hyperve profile unset default security.nesting
    hyperve network delete hypervebr0
}
