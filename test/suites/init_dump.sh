test_init_dump() {
    # - hyperve admin init --dump
    HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_INIT_DIR}"
    spawn_hyperve "${HYPERVE_INIT_DIR}" false

    HYPERVE_RESTORE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_RESTORE_DIR}"
    spawn_hyperve "${HYPERVE_RESTORE_DIR}" false

    (
        set -e
        # shellcheck disable=SC2034
        HYPERVE_DIR=${HYPERVE_INIT_DIR}

        storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")-data"

        hyperve storage create "${storage_pool}" dir
        hyperve profile device add default root disk path=/ pool="${storage_pool}"
        hyperve profile create test-profile --description "Test profile"
        hyperve profile set test-profile limits.memory=2GiB
        hyperve project create dump-test
        hyperve profile create example --project dump-test --description "Example profile"
        hyperve profile set example limits.memory=512MiB --project dump-test

        # Profiles from every project are dumped along with their project.
        hyperve admin init --dump > "${TEST_DIR}/dump.yaml"
        grep -q "project: dump-test" "${TEST_DIR}/dump.yaml"
        grep -q "name: example" "${TEST_DIR}/dump.yaml"

        # The dump recreates the same configuration on another server.
        init_address=$(hyperve config get core.https_address)
        restore_address=$(HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve config get core.https_address)
        sed -e "s#${HYPERVE_INIT_DIR}#${HYPERVE_RESTORE_DIR}#g" -e "s#${init_address}#${restore_address}#g" "${TEST_DIR}/dump.yaml" | HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve admin init --preseed
        HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve profile show default | grep -q "pool: ${storage_pool}"
        HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve profile show test-profile | grep -q "limits.memory: 2GiB"
        HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve profile show example --project dump-test | grep -q "limits.memory: 512MiB"
        HYPERVE_DIR="${HYPERVE_RESTORE_DIR}" hyperve admin init --dump | sed -e "s#${HYPERVE_RESTORE_DIR}#${HYPERVE_INIT_DIR}#g" -e "s#${restore_address}#${init_address}#g" | diff -u "${TEST_DIR}/dump.yaml" -

        for dir in "${HYPERVE_INIT_DIR}" "${HYPERVE_RESTORE_DIR}"; do
            HYPERVE_DIR="${dir}" hyperve profile delete example --project dump-test
            HYPERVE_DIR="${dir}" hyperve project delete dump-test
        done
    )
    rm -f "${TEST_DIR}/dump.yaml"
    kill_hyperve "${HYPERVE_RESTORE_DIR}"
    kill_hyperve "${HYPERVE_INIT_DIR}"
}
