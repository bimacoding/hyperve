test_storage_profiles() {
    # shellcheck disable=2039

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false
    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        HAS_ZFS="dir"
        if command -v zfs > /dev/null 2>&1; then
            HAS_ZFS="zfs"
        fi

        HAS_BTRFS="dir"
        if command -v btrfs > /dev/null 2>&1; then
            HAS_BTRFS="btrfs"
        fi

        # shellcheck disable=SC1009
        # Create loop file zfs pool.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" "${HAS_ZFS}"

        # Create loop file btrfs pool.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" "${HAS_BTRFS}"

        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool4" dir

        # Set default storage pool for image import.
        hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Import image into default storage pool.
        ensure_import_testimage

        hyperve profile create test

        # Create a new profile that provides a root device for some containers.
        hyperve profile device add test rootfs disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Begin interesting test cases.

        for i in $(seq 1 3); do
            hyperve launch testimage c"${i}" --profile test
        done

        # Check that we can't remove or change the root disk device since containers
        # are actually using it.
        ! hyperve profile device remove test rootfs || false
        ! hyperve profile device set test rootfs pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" || false

        # Give all the containers we started their own local root disk device.
        for i in $(seq 1 2); do
            ! hyperve config device add c"${i}" root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1" || false
            hyperve config device add c"${i}" rootfs disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        done

        # Try to set new pool. This should fail since there is a single container
        # that has no local root disk device.
        ! hyperve profile device set test rootfs pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" || false
        # This should work since it doesn't change the pool property.
        hyperve profile device set test rootfs pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        # Check that we can not remove the root disk device since there is a single
        # container that is still using it.
        ! hyperve profile device remove test rootfs || false

        # Give the last container a local root disk device.
        ! hyperve config device add c3 root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1" || false
        hyperve config device add c3 rootfs disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Try to set new pool. This should work since the container has a local disk
        hyperve profile device set test rootfs pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool2"
        hyperve profile device set test rootfs pool "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        # Check that we can now remove the root disk device since no container is
        # actually using it.
        hyperve profile device remove test rootfs

        # Add back a root device to the profile.
        ! hyperve profile device add test rootfs1 disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1" || false

        # Try to add another root device to the profile that tries to set a pool
        # property. This should fail. This is also a test for whether it is possible
        # to put multiple disk devices on the same path. This must fail!
        ! hyperve profile device add test rootfs2 disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool2" || false

        # Add another root device to the profile that does not set a pool property.
        # This should not work since it would use the same path.
        ! hyperve profile device add test rootfs3 disk path="/" || false

        # Create a second profile.
        hyperve profile create testDup
        hyperve profile device add testDup rootfs1 disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Create a third profile
        hyperve profile create testNoDup
        hyperve profile device add testNoDup rootfs2 disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool2"

        # Verify that we cannot create a container with profiles that have
        # contradicting root devices.
        ! hyperve launch testimage cConflictingProfiles -p test -p testDup -p testNoDup || false

        # And that even with a local disk, a container can't have multiple root devices
        ! hyperve launch testimage cConflictingProfiles -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool2" -p test -p testDup -p testNoDup || false

        # Check that we cannot assign conflicting profiles to a container that
        # relies on another profiles root disk device.
        hyperve launch testimage cOnDefault
        ! hyperve profile assign cOnDefault default testDup testNoDup || false

        # Verify that we can create a container with two profiles that specify the
        # same root disk device.
        hyperve launch testimage cNonConflictingProfiles -p test -p testDup

        # Try to remove the root disk device from one of the profiles.
        hyperve profile device remove test rootfs1

        # Try to remove the root disk device from the second profile.
        ! hyperve profile device remove testDup rootfs1 || false

        # Test that we can't remove the root disk device from the containers config
        # when the profile it is attached to specifies no root device.
        for i in $(seq 1 3); do
            ! hyperve config device remove c"${i}" root || false
            # Must fail.
            ! hyperve profile assign c"${i}" testDup testNoDup || false
        done

        hyperve delete -f cNonConflictingProfiles
        hyperve delete -f cOnDefault
        for i in $(seq 1 3); do
            hyperve delete -f c"${i}"
        done

    )

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
