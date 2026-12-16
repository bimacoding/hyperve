test_lxc_to_hyperve() {
    if ! command -v "lxc-create" > /dev/null 2>&1; then
        echo "==> SKIP: Skipping lxc-to-hyperve as system is missing LXC"
        return
    fi

    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    LXC_DIR="${TEST_DIR}/lxc"

    mkdir -p "${LXC_DIR}"

    hyperve network create lxcbr0

    # Create LXC containers
    lxc-create -P "${LXC_DIR}" -n c1 -B dir -t busybox
    lxc-start -P "${LXC_DIR}" -n c1
    lxc-attach -P "${LXC_DIR}" -n c1 -- touch /root/foo
    lxc-stop -P "${LXC_DIR}" -n c1 --kill

    lxc-create -P "${LXC_DIR}" -n c2 -B dir -t busybox
    lxc-create -P "${LXC_DIR}" -n c3 -B dir -t busybox

    # Convert single LXC container (dry run)
    lxc-to-hyperve --lxcpath "${LXC_DIR}" --dry-run --delete --containers c1

    # Ensure the LXC containers have not been deleted
    [ "$(lxc-ls -P "${LXC_DIR}" -1 | wc -l)" -eq "3" ]

    # Ensure no containers have been converted
    ! hyperve info c1 || false
    ! hyperve info c2 || false
    ! hyperve info c3 || false

    # Convert single LXC container
    lxc-to-hyperve --lxcpath "${LXC_DIR}" --containers c1

    # Ensure the LXC containers have not been deleted
    [ "$(lxc-ls -P "${LXC_DIR}" -1 | wc -l)" -eq 3 ]

    # Ensure only c1 has been converted
    hyperve info c1
    ! hyperve info c2 || false
    ! hyperve info c3 || false

    # Ensure the converted container is startable
    hyperve start c1
    hyperve exec c1 -- stat /root/foo
    hyperve delete -f c1

    # Convert some LXC containers
    lxc-to-hyperve --lxcpath "${LXC_DIR}" --delete --containers c1,c2

    # Ensure the LXC containers c1 and c2 have been deleted
    [ "$(lxc-ls -P "${LXC_DIR}" -1 | wc -l)" -eq 1 ]

    # Ensure all containers have been converted
    hyperve info c1
    hyperve info c2
    ! hyperve info c3 || false

    # Convert all LXC containers
    lxc-to-hyperve --lxcpath "${LXC_DIR}" --delete --all

    # Ensure the remaining LXC containers have been deleted
    [ "$(lxc-ls -P "${LXC_DIR}" -1 | wc -l)" -eq 0 ]

    # Ensure all containers have been converted
    hyperve info c1
    hyperve info c2
    hyperve info c3

    hyperve delete -f c1 c2 c3
    hyperve network delete lxcbr0
}
