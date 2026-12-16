test_container_devices_tpm() {
    if ! command -v swtpm > /dev/null 2>&1; then
        echo "==> SKIP: No swtpm binary could be found"
        return
    fi

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"
    ctName="ct$$"
    hyperve launch testimage "${ctName}"

    # Check adding a device with no path
    ! hyperve config device add "${ctName}" test-dev-invalid

    # Add device
    hyperve config device add "${ctName}" test-dev1 tpm path=/dev/tpm0 pathrm=/dev/tpmrm0
    hyperve exec "${ctName}" -- stat /dev/tpm0
    hyperve exec "${ctName}" -- stat /dev/tpmrm0

    # Remove device
    hyperve config device rm "${ctName}" test-dev1
    ! hyperve exec "${ctName}" -- stat /dev/tpm0
    ! hyperve exec "${ctName}" -- stat /dev/tpmrm0

    # Clean up
    hyperve rm -f "${ctName}"
}
