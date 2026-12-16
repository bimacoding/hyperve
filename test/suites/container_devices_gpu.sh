test_container_devices_gpu() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    if [ ! -c /dev/dri/card0 ]; then
        echo "==> SKIP: No /dev/dri/card0 device found"
        return
    fi

    ctName="ct$$"
    hyperve launch testimage "${ctName}"

    # Unknown GPU types must be refused rather than treated as passthrough.
    ! hyperve config device add "${ctName}" gpu-bogus gpu gputype=bogus || false

    # Check adding all cards creates the correct device mounts and cleans up on removal.
    startMountCount=$(hyperve exec "${ctName}" -- mount | wc -l)
    startDevCount=$(find "${HYPERVE_DIR}"/devices/"${ctName}" -type c | wc -l)
    hyperve config device add "${ctName}" gpu-basic gpu mode=0600 id=0
    hyperve exec "${ctName}" -- mount | grep "/dev/dri/card0"
    hyperve exec "${ctName}" -- stat -c '%a' /dev/dri/card0 | grep 600
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--basic.dev-dri-card0 | grep 600
    hyperve config device remove "${ctName}" gpu-basic
    endMountCount=$(hyperve exec "${ctName}" -- mount | wc -l)
    endDevCount=$(find "${HYPERVE_DIR}"/devices/"${ctName}" -type c | wc -l)

    if [ "$startMountCount" != "$endMountCount" ]; then
        echo "leftover container mounts detected"
        false
    fi

    if [ "$startDevCount" != "$endDevCount" ]; then
        echo "leftover host devices detected"
        false
    fi

    # Check adding non-existent card fails.
    ! hyperve config device add "${ctName}" gpu-missing gpu id=9999

    # Check default create mode is 0660.
    hyperve config device add "${ctName}" gpu-default gpu
    hyperve exec "${ctName}" -- stat -c '%a' /dev/dri/card0 | grep 660
    hyperve config device remove "${ctName}" gpu-default

    # Check if nvidia GPU exists.
    if [ ! -c /dev/nvidia0 ]; then
        echo "==> SKIP: /dev/nvidia0 does not exist, skipping nvidia tests"
        hyperve delete -f "${ctName}"
        return
    fi

    # Check /usr/bin/nvidia-container-cli exists (requires libnvidia-container-tools be installed).
    if [ ! -f /usr/bin/nvidia-container-cli ]; then
        echo "==> SKIP: /usr/bin/nvidia-container-cli not available (please install libnvidia-container-tools)"
        hyperve delete -f "${ctName}"
        return
    fi

    # Check the Nvidia specific devices are mounted correctly.
    hyperve config device add "${ctName}" gpu-nvidia gpu mode=0600

    hyperve exec "${ctName}" -- mount | grep /dev/nvidia0
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--nvidia.dev-dri-card0 | grep 600

    hyperve exec "${ctName}" -- mount | grep /dev/nvidia-modeset
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--nvidia.dev-nvidia--modeset | grep 600

    hyperve exec "${ctName}" -- mount | grep /dev/nvidia-uvm
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--nvidia.dev-nvidia--uvm | grep 600

    hyperve exec "${ctName}" -- mount | grep /dev/nvidia-uvm-tools
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--nvidia.dev-nvidia--uvm--tools | grep 600

    hyperve exec "${ctName}" -- mount | grep /dev/nvidiactl
    stat -c '%a' "${HYPERVE_DIR}"/devices/"${ctName}"/unix.gpu--nvidia.dev-nvidiactl | grep 600

    hyperve config device remove "${ctName}" gpu-nvidia

    # Check support for nvidia runtime
    hyperve stop -f "${ctName}"
    hyperve config set "${ctName}" nvidia.runtime true
    hyperve start "${ctName}"
    nvidiaMountCount=$(hyperve exec "${ctName}" -- mount | grep -c nvidia)
    if [ "$nvidiaMountCount" != "16" ]; then
        echo "nvidia runtime mounts invalid"
        false
    fi

    hyperve delete -f "${ctName}"
}
