test_storage_volume_rebuild() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    # Create a custom filesystem volume with some config and content.
    hyperve storage volume create "${pool}" vol1
    hyperve storage volume set "${pool}" vol1 user.foo=bar
    echo "data" | hyperve storage volume file push - "${pool}" vol1/testfile
    [ "$(hyperve storage volume file pull "${pool}" vol1/testfile -)" = "data" ]

    # Rebuilding wipes the content but keeps the volume and its config.
    hyperve storage volume rebuild "${pool}" vol1
    hyperve storage volume get "${pool}" vol1 user.foo | grep -Fx "bar"
    ! hyperve storage volume file pull "${pool}" vol1/testfile - || false

    # The explicit "custom/" type prefix is also accepted.
    echo "data" | hyperve storage volume file push - "${pool}" vol1/testfile
    hyperve storage volume rebuild "${pool}" custom/vol1
    ! hyperve storage volume file pull "${pool}" vol1/testfile - || false

    # Only custom volumes can be rebuilt.
    ! hyperve storage volume rebuild "${pool}" container/vol1 || false

    # A volume with snapshots cannot be rebuilt.
    hyperve storage volume snapshot create "${pool}" vol1
    ! hyperve storage volume rebuild "${pool}" vol1 || false
    hyperve storage volume snapshot delete "${pool}" vol1 snap0
    hyperve storage volume rebuild "${pool}" vol1

    # A volume used by a running instance cannot be rebuilt.
    hyperve launch testimage c1
    hyperve storage volume attach "${pool}" vol1 c1 vol1 /mnt/vol1
    ! hyperve storage volume rebuild "${pool}" vol1 || false

    # Stopping the instance allows the rebuild to proceed.
    hyperve stop -f c1
    hyperve storage volume rebuild "${pool}" vol1
    hyperve delete -f c1

    hyperve storage volume delete "${pool}" vol1
}
