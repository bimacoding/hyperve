test_security() {
    ensure_import_testimage

    # shellcheck disable=2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # CVE-2016-1581
    if [ "$(storage_backend "$HYPERVE_DIR")" = "zfs" ]; then
        HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_INIT_DIR}"
        spawn_hyperve "${HYPERVE_INIT_DIR}" false

        ZFS_POOL="hypervetest-$(basename "${HYPERVE_DIR}")-init"
        HYPERVE_DIR=${HYPERVE_INIT_DIR} hyperve admin init --storage-backend zfs --storage-create-loop 1 --storage-pool "${ZFS_POOL}" --auto

        PERM=$(stat -c %a "${HYPERVE_INIT_DIR}/disks/${ZFS_POOL}.img")
        if [ "${PERM}" != "600" ]; then
            echo "Bad zfs.img permissions: ${PERM}"
            false
        fi

        kill_hyperve "${HYPERVE_INIT_DIR}"
    fi

    # CVE-2016-1582
    hyperve launch testimage test-priv -c security.privileged=true

    PERM=$(stat -L -c %a "${HYPERVE_DIR}/containers/test-priv")
    UID=$(stat -L -c %u "${HYPERVE_DIR}/containers/test-priv")
    if [ "${PERM}" != "100" ]; then
        echo "Bad container permissions: ${PERM}"
        false
    fi

    if [ "${UID}" != "0" ]; then
        echo "Bad container owner: ${UID}"
        false
    fi

    hyperve config set test-priv security.privileged false
    hyperve restart test-priv --force
    hyperve config set test-priv security.privileged true
    hyperve restart test-priv --force

    PERM=$(stat -L -c %a "${HYPERVE_DIR}/containers/test-priv")
    UID=$(stat -L -c %u "${HYPERVE_DIR}/containers/test-priv")
    if [ "${PERM}" != "100" ]; then
        echo "Bad container permissions: ${PERM}"
        false
    fi

    if [ "${UID}" != "0" ]; then
        echo "Bad container owner: ${UID}"
        false
    fi

    hyperve delete test-priv --force

    hyperve launch testimage test-unpriv
    hyperve config set test-unpriv security.privileged true
    hyperve restart test-unpriv --force

    PERM=$(stat -L -c %a "${HYPERVE_DIR}/containers/test-unpriv")
    UID=$(stat -L -c %u "${HYPERVE_DIR}/containers/test-unpriv")
    if [ "${PERM}" != "100" ]; then
        echo "Bad container permissions: ${PERM}"
        false
    fi

    if [ "${UID}" != "0" ]; then
        echo "Bad container owner: ${UID}"
        false
    fi

    hyperve config set test-unpriv security.privileged false
    hyperve restart test-unpriv --force

    PERM=$(stat -L -c %a "${HYPERVE_DIR}/containers/test-unpriv")
    UID=$(stat -L -c %u "${HYPERVE_DIR}/containers/test-unpriv")
    if [ "${PERM}" != "100" ]; then
        echo "Bad container permissions: ${PERM}"
        false
    fi

    if [ "${UID}" = "0" ]; then
        echo "Bad container owner: ${UID}"
        false
    fi

    hyperve delete test-unpriv --force

    # Spawn a separate daemon

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" true

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        # Enforce that only unprivileged containers can be created, allowing the test suite's unmanaged NIC.
        hyperve project set default restricted=true restricted.devices.nic=allow

        # Import image into default storage pool.
        ensure_import_testimage

        # Verify that no privileged container can be created
        ! hyperve launch testimage c1 -c security.privileged=true || false

        # Verify that unprivileged container can be created
        hyperve launch testimage c1

        # Verify that we can't be tricked into using privileged containers
        ! hyperve config set c1 security.privileged true || false
        ! hyperve config set c1 raw.idmap "both 0 1000" || false
        ! hyperve config set c1 raw.lxc "lxc.idmap=" || false
        ! hyperve config set c1 raw.lxc "lxc.include=" || false

        # Verify that we can still unset and set to security.privileged to "false"
        hyperve config set c1 security.privileged false
        hyperve config unset c1 security.privileged

        # Verify that a profile can't be changed to trick us into using privileged
        # containers
        ! hyperve profile set default security.privileged true || false
        ! hyperve profile set default raw.idmap "both 0 1000" || false
        ! hyperve profile set default raw.lxc "lxc.idmap=" || false
        ! hyperve profile set default raw.lxc "lxc.include=" || false

        # Verify that we can still unset and set to security.privileged to "false"
        hyperve profile set default security.privileged false
        hyperve profile unset default security.privileged

        hyperve delete -f c1
    )

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}

test_security_protection() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Test deletion protecton
    hyperve init testimage c1
    hyperve snapshot create c1
    hyperve delete c1

    hyperve profile set default security.protection.delete true

    hyperve init testimage c1
    hyperve snapshot create c1
    hyperve snapshot delete c1 snap0
    ! hyperve delete c1 || false

    hyperve config set c1 security.protection.delete false
    hyperve delete c1

    hyperve profile unset default security.protection.delete

    # Test shifting protection

    # Respawn HyperVE with kernel ID shifting support disabled to force manual shifting.
    shutdown_hyperve "${HYPERVE_DIR}"
    hyperveIdmappedMountsDisable=${HYPERVE_IDMAPPED_MOUNTS_DISABLE:-}

    export HYPERVE_IDMAPPED_MOUNTS_DISABLE=1
    respawn_hyperve "${HYPERVE_DIR}" true

    hyperve init testimage c1
    hyperve start c1
    hyperve stop c1 --force

    hyperve profile set default security.protection.shift true
    hyperve start c1
    hyperve stop c1 --force

    hyperve publish c1 --alias=protected
    hyperve image delete protected

    hyperve snapshot create c1
    hyperve publish c1/snap0 --alias=protected
    hyperve image delete protected

    hyperve config set c1 security.privileged true
    ! hyperve start c1 || false
    hyperve config set c1 security.protection.shift false
    hyperve start c1
    hyperve stop c1 --force

    hyperve delete c1
    hyperve profile unset default security.protection.shift

    # Respawn HyperVE to restore default kernel shifting support.
    shutdown_hyperve "${HYPERVE_DIR}"
    export HYPERVE_IDMAPPED_MOUNTS_DISABLE="${hyperveIdmappedMountsDisable}"

    respawn_hyperve "${HYPERVE_DIR}" true
}
