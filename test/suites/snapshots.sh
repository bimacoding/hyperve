test_snapshots() {
    # shellcheck disable=2153
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return

    snapshots

    if [ "$(storage_backend "$HYPERVE_DIR")" = "lvm" ]; then
        # Test that non-thinpool lvm backends work fine with snapshots.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snapshots" lvm lvm.use_thinpool=false volume.size=25MiB
        hyperve profile device set default root pool "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snapshots"

        snapshots

        hyperve profile device set default root pool "hypervetest-$(basename "${HYPERVE_DIR}")"

        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snapshots"
    fi
}

snapshots() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve init testimage foo

    hyperve snapshot create foo
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/foo/snap0" ]
    fi

    hyperve snapshot create foo
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/foo/snap1" ]
    fi

    hyperve snapshot create foo tester
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/foo/tester" ]
    fi

    hyperve copy foo/tester foosnap1
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" != "lvm" ] && [ "$hyperve_backend" != "zfs" ] && [ "$hyperve_backend" != "ceph" ] && [ "$hyperve_backend" != "linstor" ] && [ "$hyperve_backend" != "truenas" ]; then
        [ -d "${HYPERVE_DIR}/containers/foosnap1/rootfs" ]
    fi

    hyperve snapshot delete foo snap0
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ ! -d "${HYPERVE_DIR}/containers-snapshots/foo/snap0" ]
    fi

    # test deleting multiple snapshots
    hyperve snapshot create foo snap2
    hyperve snapshot create foo snap3
    hyperve snapshot delete foo snap2
    hyperve snapshot delete foo snap3
    ! hyperve info foo | grep -q snap2 || false
    ! hyperve info foo | grep -q snap3 || false

    # no CLI for this, so we use the API directly (rename a snapshot)
    wait_for "${HYPERVE_ADDR}" my_curl -X POST "https://${HYPERVE_ADDR}/1.0/instances/foo/snapshots/tester" -d "{\"name\":\"tester2\"}"
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ ! -d "${HYPERVE_DIR}/containers-snapshots/foo/tester" ]
    fi

    hyperve snapshot rename foo tester2 tester-two
    hyperve snapshot delete foo tester-two
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ ! -d "${HYPERVE_DIR}/containers-snapshots/foo/tester-two" ]
    fi

    hyperve snapshot create foo namechange
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/foo/namechange" ]
    fi
    hyperve move foo foople
    [ ! -d "${HYPERVE_DIR}/containers/foo" ]
    [ -d "${HYPERVE_DIR}/containers/foople" ]
    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        [ -d "${HYPERVE_DIR}/containers-snapshots/foople/namechange" ]
        [ -d "${HYPERVE_DIR}/containers-snapshots/foople/namechange" ]
    fi

    hyperve delete foople
    hyperve delete foosnap1
    [ ! -d "${HYPERVE_DIR}/containers/foople" ]
    [ ! -d "${HYPERVE_DIR}/containers/foosnap1" ]
}

test_snap_restore() {
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return
    snap_restore

    if [ "$(storage_backend "$HYPERVE_DIR")" = "lvm" ]; then
        # Test that non-thinpool lvm backends work fine with snapshots.
        hyperve storage create "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snap-restore" lvm lvm.use_thinpool=false volume.size=25MiB
        hyperve profile device set default root pool "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snap-restore"

        snap_restore

        hyperve profile device set default root pool "hypervetest-$(basename "${HYPERVE_DIR}")"

        hyperve storage delete "hypervetest-$(basename "${HYPERVE_DIR}")-non-thinpool-lvm-snap-restore"
    fi
}

snap_restore() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    ##########################################################
    # PREPARATION
    ##########################################################

    ## create some state we will check for when snapshot is restored

    ## prepare snap0
    hyperve launch testimage bar
    echo snap0 > state
    hyperve file push state bar/root/state
    hyperve file push state bar/root/file_only_in_snap0
    hyperve exec bar -- mkdir /root/dir_only_in_snap0
    hyperve exec bar -- ln -s file_only_in_snap0 /root/statelink
    hyperve stop bar --force

    # Get container's pool.
    pool=$(hyperve config profile device get default root pool)

    hyperve storage volume set "${pool}" container/bar user.foo=snap0

    # Check parent volume.block.filesystem is copied to snapshot and not from pool.
    if [ "$hyperve_backend" = "lvm" ] || [ "$hyperve_backend" = "ceph" ] || [ "$hyperve_backend" = "truenas" ]; then
        # Change pool volume.block.filesystem setting after creation of instance and before snapshot.
        hyperve storage set "${pool}" volume.block.filesystem=xfs
    fi

    hyperve snapshot create bar snap0

    ## prepare snap1
    hyperve start bar
    echo snap1 > state
    hyperve file push state bar/root/state
    hyperve file push state bar/root/file_only_in_snap1

    hyperve exec bar -- rmdir /root/dir_only_in_snap0
    hyperve exec bar -- rm /root/file_only_in_snap0
    hyperve exec bar -- rm /root/statelink
    hyperve exec bar -- ln -s file_only_in_snap1 /root/statelink
    hyperve exec bar -- mkdir /root/dir_only_in_snap1
    initialUUID=$(hyperve config get bar volatile.uuid)
    initialGenerationID=$(hyperve config get bar volatile.uuid.generation)
    hyperve stop bar --force
    hyperve storage volume set "${pool}" container/bar user.foo=snap1

    # Delete the state file we created to prevent leaking.
    rm state

    hyperve config set bar limits.cpu 1

    hyperve snapshot create bar snap1
    hyperve storage volume set "${pool}" container/bar user.foo=postsnaps

    # Check volume.block.filesystem on storage volume in parent and snapshot match.
    if [ "${hyperve_backend}" = "lvm" ] || [ "${hyperve_backend}" = "ceph" ] || [ "${hyperve_backend}" = "truenas" ]; then
        # Change pool volume.block.filesystem setting after creation of instance and before snapshot.
        pool=$(hyperve config profile device get default root pool)
        parentFS=$(hyperve storage volume get "${pool}" container/bar block.filesystem)
        snapFS=$(hyperve storage volume get "${pool}" container/bar/snap0 block.filesystem)

        if [ "${parentFS}" != "${snapFS}" ]; then
            echo "block.filesystem settings do not match in parent and snapshot"
            false
        fi

        hyperve storage unset "${pool}" volume.block.filesystem
    fi

    ##########################################################

    # ZFS, LINSTOR and TrueNAS are limited to rollback only to the latest snapshots. Since
    # in this case we have a more recent snap1, we can't restore to snap0.
    if [ "$hyperve_backend" != "zfs" ] && [ "$hyperve_backend" != "linstor" ] && [ "$hyperve_backend" != "truenas" ]; then
        restore_and_compare_fs snap0

        # Check container config has been restored (limits.cpu is unset)
        cpus=$(hyperve config get bar limits.cpu)
        if [ -n "${cpus}" ]; then
            echo "==> config didn't match expected value after restore (${cpus})"
            false
        fi

        # Check storage volume has been restored (user.foo=snap0)
        hyperve storage volume get "${pool}" container/bar user.foo | grep -Fx "snap0"
    fi

    ##########################################################

    # test restore using full snapshot name
    restore_and_compare_fs snap1

    # Check that instances UUID remain the same before and after snapshotting
    newUUID=$(hyperve config get bar volatile.uuid)
    if [ "${initialUUID}" != "${newUUID}" ]; then
        echo "==> UUID of the instance should remain the same after restoring its snapshot"
        false
    fi

    # Check that the generation UUID from before changes compared to the one after snapshotting
    newGenerationID=$(hyperve config get bar volatile.uuid.generation)
    if [ "${initialGenerationID}" = "${newGenerationID}" ]; then
        echo "==> Generation UUID of the instance should change after restoring its snapshot"
        false
    fi

    # Check that instances UUIS remain the same before and after snapshotting  (stateful mode)
    if ! command -v criu > /dev/null 2>&1; then
        echo "==> SKIP: stateful snapshotting with CRIU (missing binary)"
    else
        initialUUID=$(hyperve config get bar volatile.uuid)
        initialGenerationID=$(hyperve config get bar volatile.uuid.generation)
        hyperve config set bar migration.stateful=true
        hyperve start bar
        hyperve snapshot create bar snap2 --stateful
        restore_and_compare_fs snap2

        newUUID=$(hyperve config get bar volatile.uuid)
        if [ "${initialUUID}" != "${newUUID}" ]; then
            echo "==> UUID of the instance should remain the same after restoring its stateful snapshot"
            false
        fi

        newGenerationID=$(hyperve config get bar volatile.uuid.generation)
        if [ "${initialGenerationID}" = "${newGenerationID}" ]; then
            echo "==> Generation UUID of the instance should change after restoring its stateful snapshot"
            false
        fi

        hyperve stop bar --force
    fi

    # Check that instances have two different UUID after a snapshot copy
    hyperve launch testimage bar2
    initialUUID=$(hyperve config get bar2 volatile.uuid)
    initialGenerationID=$(hyperve config get bar2 volatile.uuid.generation)
    hyperve copy bar2 bar3
    newUUID=$(hyperve config get bar3 volatile.uuid)
    newGenerationID=$(hyperve config get bar3 volatile.uuid.generation)

    if [ "${initialGenerationID}" = "${newGenerationID}" ] || [ "${initialUUID}" = "${newUUID}" ]; then
        echo "==> UUIDs of the instance should be different after copying snapshot into instance"
        false
    fi

    hyperve delete --force bar2
    hyperve delete --force bar3

    # Check config value in snapshot has been restored
    cpus=$(hyperve config get bar limits.cpu)
    if [ "${cpus}" != "1" ]; then
        echo "==> config didn't match expected value after restore (${cpus})"
        false
    fi

    # Check storage volume has been restored (user.foo=snap0)
    hyperve storage volume get "${pool}" container/bar user.foo | grep -Fx "snap1"

    ##########################################################

    # Start container and then restore snapshot to verify the running state after restore.
    hyperve start bar

    if [ "$hyperve_backend" != "zfs" ] && [ "$hyperve_backend" != "linstor" ] && [ "$hyperve_backend" != "truenas" ]; then
        # see comment above about snap0
        restore_and_compare_fs snap0

        # check container is running after restore
        hyperve list | grep bar | grep RUNNING
    fi

    hyperve stop --force bar

    hyperve delete bar

    # Test if container's with hyphen's in their names are treated correctly.
    hyperve launch testimage a-b
    hyperve snapshot create a-b base
    hyperve snapshot restore a-b base
    hyperve snapshot create a-b c-d
    hyperve snapshot restore a-b c-d
    hyperve delete -f a-b

    # Isolated containers in restricted projects, snapshots keep the instance's idmap.
    hyperve project create restricted-snap -c features.images=false
    hyperve project set restricted-snap restricted=true restricted.containers.lowlevel=block restricted.snapshots=allow
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")" --project restricted-snap
    hyperve launch testimage c1 --project restricted-snap -c security.idmap.isolated=true
    hyperve snapshot create c1 snap0 --project restricted-snap
    hyperve snapshot create c1 snap1 --project restricted-snap
    base="$(hyperve config get c1 volatile.idmap.base --project restricted-snap)"
    [ -n "${base}" ]
    [ "$(hyperve query "/1.0/instances/c1/snapshots/snap0?project=restricted-snap" | jq -r '.config["volatile.idmap.base"]')" = "${base}" ]
    [ "$(hyperve query "/1.0/instances/c1/snapshots/snap1?project=restricted-snap" | jq -r '.config["volatile.idmap.base"]')" = "${base}" ]
    hyperve stop -f c1 --project restricted-snap
    hyperve snapshot restore c1 snap1 --diskonly --project restricted-snap
    hyperve snapshot restore c1 snap1 --project restricted-snap
    [ "$(hyperve config get c1 volatile.idmap.base --project restricted-snap)" = "${base}" ]
    hyperve start c1 --project restricted-snap
    hyperve delete -f c1 --project restricted-snap
    hyperve project delete restricted-snap
}

restore_and_compare_fs() {
    snap=${1}
    echo "==> Restoring ${snap}"

    hyperve snapshot restore bar "${snap}"

    # FIXME: make this backend agnostic
    if [ "$(storage_backend "$HYPERVE_DIR")" = "dir" ]; then
        # Recursive diff of container FS
        diff -r "${HYPERVE_DIR}/containers/bar/rootfs" "${HYPERVE_DIR}/containers-snapshots/bar/${snap}/rootfs"
    fi
}

test_snap_expiry() {
    # shellcheck disable=2153
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return

    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve launch testimage c1
    hyperve snapshot create c1
    hyperve config show c1/snap0 | grep -q 'expires_at: 0001-01-01T00:00:00Z'

    hyperve config set c1 snapshots.expiry '1d'
    hyperve snapshot create c1
    ! hyperve config show c1/snap1 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false

    hyperve copy c1 c2
    ! hyperve config show c2/snap1 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false

    hyperve snapshot create c1 --no-expiry
    hyperve config show c1/snap2 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false

    hyperve rm -f c1
    hyperve rm -f c2
}

test_snap_schedule() {
    # shellcheck disable=2153
    [ "${HYPERVE_BACKEND}" = "linstor" ] && echo "==> SKIP: Linstor can't currently handle copies with snapshots" && return

    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Check we get a snapshot on first start
    hyperve launch testimage c1 -c snapshots.schedule='@startup'
    hyperve launch testimage c2 -c snapshots.schedule='@startup, @daily'
    hyperve launch testimage c3 -c snapshots.schedule='@startup, 10 5,6 * * *'
    hyperve launch testimage c4 -c snapshots.schedule='@startup, 10 5-8 * * *'
    hyperve launch testimage c5 -c snapshots.schedule='@startup, 10 2,5-8/2 * * *'
    hyperve info c1 | grep -q snap0
    hyperve info c2 | grep -q snap0
    hyperve info c3 | grep -q snap0
    hyperve info c4 | grep -q snap0
    hyperve info c5 | grep -q snap0

    # Check we get a new snapshot on restart
    hyperve restart c1 -f
    hyperve info c1 | grep -q snap1

    for i in c1 c2 c3 c4 c5; do
        hyperve rm -f "$i"
    done
}

test_snap_volume_db_recovery() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    poolName=$(hyperve profile device get default root pool)

    hyperve init testimage c1
    hyperve snapshot create c1
    hyperve snapshot create c1
    hyperve start c1
    hyperve stop -f c1
    echo 'DELETE FROM storage_volumes_snapshots' | hyperve admin sql global -                              # Remove volume snapshot DB records.
    echo 'DELETE FROM patches WHERE name = "storage_missing_snapshot_records"' | hyperve admin sql local - # Clear patch indicator.
    ! hyperve start c1 || false                                                                            # Shouldn't be able to start as backup.yaml generation checks for DB consistency.
    hyperve admin shutdown
    respawn_hyperve "${HYPERVE_DIR}" true
    hyperve storage volume snapshot show "${poolName}" container/c1 snap0 | grep "Auto repaired"
    hyperve storage volume snapshot show "${poolName}" container/c1 snap1 | grep "Auto repaired"
    hyperve start c1
    hyperve delete -f c1
}
