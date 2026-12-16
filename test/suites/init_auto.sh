test_init_auto() {
    # - hyperve admin init --auto --storage-backend zfs
    # and
    # - hyperve admin init --auto
    # can't be easily tested on jenkins since it hard-codes "default" as pool
    # naming. This can cause naming conflicts when multiple test-suites are run on
    # a single runner.

    if [ "$(storage_backend "$HYPERVE_DIR")" = "zfs" ]; then
        # hyperve admin init --auto --storage-backend zfs --storage-pool <name>
        HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_INIT_DIR}"
        spawn_hyperve "${HYPERVE_INIT_DIR}" false

        configure_loop_device loop_file_1 loop_device_1
        # shellcheck disable=SC2154
        zpool create -m none -O compression=on "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool" "${loop_device_1}"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --auto --storage-backend zfs --storage-pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve profile show default | grep -q "pool: default"

        kill_hyperve "${HYPERVE_INIT_DIR}"
        sed -i "\\|^${loop_device_1}|d" "${TEST_DIR}/loops"
        losetup -d "${loop_device_1}"

        # hyperve admin init --auto --storage-backend zfs --storage-pool <name>/<non-existing-dataset>
        HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_INIT_DIR}"
        spawn_hyperve "${HYPERVE_INIT_DIR}" false

        # shellcheck disable=SC2154
        configure_loop_device loop_file_1 loop_device_1
        zpool create -m none -O compression=on "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool" "${loop_device_1}"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --auto --storage-backend zfs --storage-pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool/non-existing-dataset"
        kill_hyperve "${HYPERVE_INIT_DIR}"

        # hyperve admin init --auto --storage-backend zfs --storage-pool <name>/<existing-dataset>
        HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_INIT_DIR}"
        spawn_hyperve "${HYPERVE_INIT_DIR}" false

        zfs create -p -o mountpoint=none "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool/existing-dataset"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --auto --storage-backend zfs --storage-pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool/existing-dataset"

        kill_hyperve "${HYPERVE_INIT_DIR}"
        zpool destroy "hypervetest-$(basename "${HYPERVE_DIR}")-pool1-existing-pool"
        sed -i "\\|^${loop_device_1}|d" "${TEST_DIR}/loops"
        losetup -d "${loop_device_1}"

        # hyperve admin init --storage-backend zfs --storage-create-loop 1 --storage-pool <name> --auto
        HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_INIT_DIR}"
        spawn_hyperve "${HYPERVE_INIT_DIR}" false

        ZFS_POOL="hypervetest-$(basename "${HYPERVE_DIR}")-init"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --storage-backend zfs --storage-create-loop 1 --storage-pool "${ZFS_POOL}" --auto

        kill_hyperve "${HYPERVE_INIT_DIR}"
    fi

    # hyperve admin init --network-address 127.0.0.1 --network-port LOCAL --auto
    HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_INIT_DIR}"
    spawn_hyperve "${HYPERVE_INIT_DIR}" false

    HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --network-address 127.0.0.1 --network-port "$(local_tcp_port)" --auto

    kill_hyperve "${HYPERVE_INIT_DIR}"
}
