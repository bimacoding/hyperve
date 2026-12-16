test_init_interactive() {
    # - hyperve admin init
    HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_INIT_DIR}"
    spawn_hyperve "${HYPERVE_INIT_DIR}" false

    (
        set -e
        # shellcheck disable=SC2034
        HYPERVE_DIR=${HYPERVE_INIT_DIR}

        # XXX We need to remove the eth0 device from the default profile, which
        #     is typically attached by spawn_hyperve.
        if hyperve profile show default | grep -q eth0; then
            hyperve profile device remove default eth0
        fi

        cat << EOF | hyperve admin init
no
yes
my-storage-pool
dir

yes
inct$$
auto
none
no
no
yes
EOF

        hyperve info | grep -q 'images.auto_update_interval: "0"'
        hyperve network list | grep -q "inct$$"
        hyperve storage list | grep -q "my-storage-pool"
        hyperve profile show default | grep -q "pool: my-storage-pool"
        hyperve profile show default | grep -q "network: inct$$"
        printf 'config: {}\ndevices: {}' | hyperve profile edit default
        hyperve network delete inct$$
    )
    kill_hyperve "${HYPERVE_INIT_DIR}"

    return
}
