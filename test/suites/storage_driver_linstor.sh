# shellcheck shell=sh

test_storage_driver_linstor() {
    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "linstor" ]; then
        return
    fi

    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false
    linstor_preconfigure "${HYPERVE_STORAGE_DIR}"

    (
        set -e
        # shellcheck disable=2030
        HYPERVE_DIR="${HYPERVE_STORAGE_DIR}"

        # shellcheck disable=SC1009
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" linstor linstor.resource_group.place_count=1

        # Set default storage pool for image import.
        hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        # Import image into default storage pool.
        ensure_import_testimage

        # Test that no invalid LINSTOR storage pool configuration keys can be set.
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor lvm.thinpool_name=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor lvm.use_thinpool=false || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor lvm.vg_name=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor drbd.auto_diskful=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor drbd.auto_diskful=1s || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor drbd.on_no_quorum=bla || false
        ! hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-invalid-linstor-pool-config" linstor drbd.auto_add_quorum_tiebreaker=bla || false

        # Test that all valid LINSTOR storage pool configuration keys can be set.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-valid-linstor-pool-config" linstor linstor.resource_group.place_count=2 linstor.resource_group.storage_pool=foo linstor.volume.prefix=bar drbd.auto_diskful=1h drbd.on_no_quorum=io-error drbd.auto_add_quorum_tiebreaker=true
        linstor resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-valid-linstor-pool-config" | grep 'DrbdOptions/auto-diskful.*60'
        linstor resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-valid-linstor-pool-config" | grep 'DrbdOptions/Resource/on-no-quorum.*io-error'
        linstor resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-valid-linstor-pool-config" | grep 'DrbdOptions/auto-add-quorum-tiebreaker.*true'
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-valid-linstor-pool-config"

        # Test that all valid LINSTOR volume configuration keys can be set (except DrbdOptions/Resource/on-no-quorum, which won’t appear here).
        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 drbd.auto_diskful=5m drbd.auto_add_quorum_tiebreaker=true
        linstor -m resource-definition list | jq -e 'any(.[0][];
                     .props["DrbdOptions/auto-add-quorum-tiebreaker"] == "true" and
                     .props["DrbdOptions/auto-diskful"] == "300" and
                     .props["Aux/HyperVE/name"] == "hyperve-volume-default_c3")'
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3

        # Muck around with some containers on our pool.
        hyperve init testimage c1 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c1 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        hyperve launch testimage c2 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c2 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"

        hyperve init testimage a -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve copy a b
        hyperve delete a
        hyperve init testimage a -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve copy a c
        hyperve delete a
        hyperve delete b
        hyperve delete c

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 c1

        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2
        hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2 testDevice /opt
        ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2 testDevice2 /opt || false
        hyperve storage volume detach "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2 c2

        hyperve delete -f c1
        hyperve delete -f c2

        # TODO: LINSTOR no longer allows shrinking volumes, uncomment when it gets implemented
        # hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 size 500MiB
        # hyperve storage volume unset "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1 size

        # Validate that we can restore to previous snapshots given that linstor.remove_snapshots is set
        hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3
        hyperve storage volume snapshot create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 snap0
        hyperve storage volume snapshot create "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 snap1
        ! hyperve storage volume snapshot restore "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 snap0 || false
        hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 linstor.remove_snapshots=true
        hyperve storage volume snapshot restore "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 snap0 || false
        hyperve storage volume snapshot list "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 | grep snap0
        ! hyperve storage volume snapshot list "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3 | grep snap1 || false

        # Functional test: verify that block.create_options are applied to the volume's filesystem.
        hyperve launch testimage c4 -s "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        hyperve list -c b c4 | grep "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" ext4 c4 volume
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" ext4 c4 pool
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" xfs  c4 volume
        storage_check_create_options_applied "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" xfs  c4 pool
        hyperve delete -f c4

        # Edit raw DRBD keys
        linstor -m resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" | jq -e 'any(.[0][]; .key == "DrbdOptions/Disk/rs-discard-granularity" and .value == "1048576")'
        hyperve storage set "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" linstor.raw.DrbdOptions/Disk/rs-discard-granularity=524288
        linstor -m resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" | jq -e 'any(.[0][]; .key == "DrbdOptions/Disk/rs-discard-granularity" and .value == "524288")'
        hyperve storage unset "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" linstor.raw.DrbdOptions/Disk/rs-discard-granularity
        linstor -m resource-group list-properties "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" | jq -e 'any(.[0][]; .key == "DrbdOptions/Disk/rs-discard-granularity" and .value == "1048576")'

        # Cleanup
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c1
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c2
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1" c3
        hyperve image delete testimage
        hyperve profile device remove default root
        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-pool1"
    )

    # shellcheck disable=SC2031
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
