test_container_local_cross_pool_handling() {
    ensure_import_testimage

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" true

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"
        ensure_import_testimage

        brName="inct$$"
        hyperve network create "${brName}"

        if storage_backend_available "btrfs"; then
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-btrfs" btrfs size=1GiB
        fi

        if storage_backend_available "ceph"; then
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-ceph" ceph volume.size=25MiB ceph.osd.pg_num=16
        fi

        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-dir" dir

        if storage_backend_available "lvm"; then
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-lvm" lvm volume.size=25MiB
        fi

        if storage_backend_available "zfs"; then
            hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-zfs" zfs size=1GiB
        fi

        for driver in "btrfs" "ceph" "dir" "lvm" "zfs"; do
            if [ "$hyperve_backend" = "$driver" ]; then
                pool_opts=

                if [ "$driver" = "btrfs" ] || [ "$driver" = "zfs" ]; then
                    pool_opts="size=1GiB"
                fi

                if [ "$driver" = "ceph" ]; then
                    pool_opts="volume.size=25MiB ceph.osd.pg_num=16"
                fi

                if [ "$driver" = "lvm" ]; then
                    pool_opts="volume.size=25MiB"
                fi

                if [ -n "${pool_opts}" ]; then
                    # shellcheck disable=SC2086
                    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" "${driver}" $pool_opts
                else
                    hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" "${driver}"
                fi

                hyperve init testimage c1
                hyperve config device add c1 eth0 nic network="${brName}"
                hyperve config show c1

                originalPool=$(hyperve profile device get default root pool)

                # Check volatile.apply_template is initialized during create.
                hyperve config get c1 volatile.apply_template | grep create
                hyperve copy c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1"

                # Check volatile.apply_template is altered during copy.
                hyperve config get c2 volatile.apply_template | grep copy
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2
                hyperve delete -f c2
                hyperve move c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1"

                # Check volatile.apply_template is not altered during move and rename.
                hyperve config get c2 volatile.apply_template | grep create
                ! hyperve info c1 || false
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2

                # Test moving back to original pool without renaming.
                hyperve move c2 -s "${originalPool}"
                hyperve config get c2 volatile.apply_template | grep create
                hyperve storage volume show "${originalPool}" container/c2
                hyperve delete -f c2

                hyperve init testimage c1
                hyperve snapshot create c1
                hyperve snapshot create c1
                hyperve copy c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" --instance-only
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2
                ! hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap0 || false
                ! hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap1 || false
                hyperve delete -f c2
                hyperve move c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" --instance-only
                ! hyperve info c1 || false
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2
                ! hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap0 || false
                ! hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap1 || false
                hyperve delete -f c2

                hyperve init testimage c1
                hyperve snapshot create c1
                hyperve snapshot create c1
                hyperve copy c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1"
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2
                hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap0
                hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap1
                hyperve delete -f c2
                hyperve move c1 c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1"
                ! hyperve info c1 || false
                hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2
                hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap0
                hyperve storage volume snapshot show "hypervetest-$(basename "${HYPERVE_DIR}")-${driver}1" container/c2 snap1
                hyperve delete -f c2
            fi
        done

        hyperve network delete "${brName}"
    )

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
