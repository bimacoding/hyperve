test_storage_volume_recover() {
    HYPERVE_IMPORT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_IMPORT_DIR}"
    spawn_hyperve "${HYPERVE_IMPORT_DIR}" true

    poolName=$(hyperve profile device get default root pool)
    poolDriver=$(hyperve storage show "${poolName}" | awk '/^driver:/ {print $2}')

    # Create custom block volume.
    hyperve storage volume create "${poolName}" vol1 --type=block

    # Import ISO.
    truncate -s 8MiB foo.iso
    hyperve storage volume import "${poolName}" ./foo.iso vol2 --type=iso

    # Delete database entry of the created custom block volume.
    hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='vol1'"
    hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='vol2'"

    # Ensure the custom block volume is no longer listed.
    ! hyperve storage volume show "${poolName}" vol1 || false
    ! hyperve storage volume show "${poolName}" vol2 || false

    if [ "$poolDriver" = "zfs" ]; then
        # Create filesystem volume.
        hyperve storage volume create "${poolName}" vol3

        # Create block_mode enabled volume.
        hyperve storage volume create "${poolName}" vol4 zfs.block_mode=true size=200MiB

        # Delete database entries of the created custom volumes.
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='vol3'"
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='vol4'"

        # Ensure the custom volumes are no longer listed.
        ! hyperve storage volume show "${poolName}" vol3 || false
        ! hyperve storage volume show "${poolName}" vol4 || false
    fi

    # Recover custom block volume.
    cat << EOF | hyperve admin recover
no
yes
yes
EOF

    # Ensure custom storage volume has been recovered.
    hyperve storage volume show "${poolName}" vol1 | grep -q 'content_type: block'
    hyperve storage volume show "${poolName}" vol2 | grep -q 'content_type: iso'

    if [ "$poolDriver" = "zfs" ]; then
        # Ensure custom storage volumes have been recovered.
        hyperve storage volume show "${poolName}" vol3 | grep -q 'content_type: filesystem'
        hyperve storage volume show "${poolName}" vol4 | grep -q 'content_type: filesystem'

        # Cleanup
        hyperve storage volume delete "${poolName}" vol3
        hyperve storage volume delete "${poolName}" vol4
    fi

    # Cleanup
    rm -f foo.iso
    hyperve storage volume delete "${poolName}" vol1
    hyperve storage volume delete "${poolName}" vol2
    shutdown_hyperve "${HYPERVE_IMPORT_DIR}"
}

test_container_recover() {
    HYPERVE_IMPORT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_IMPORT_DIR}"
    spawn_hyperve "${HYPERVE_IMPORT_DIR}" true

    (
        set -e

        # shellcheck disable=SC2030
        HYPERVE_DIR=${HYPERVE_IMPORT_DIR}
        hyperve_backend=$(storage_backend "$HYPERVE_DIR")

        ensure_import_testimage

        poolName=$(hyperve profile device get default root pool)
        poolDriver=$(hyperve storage show "${poolName}" | awk '/^driver:/ {print $2}')

        hyperve storage set "${poolName}" user.foo=bah
        hyperve project create test -c features.images=false -c features.profiles=true -c features.storage.volumes=true
        hyperve profile device add default root disk path=/ pool="${poolName}" --project test
        hyperve profile device add default eth0 nic nictype=p2p --project test
        hyperve project switch test

        # Basic no-op check.
        cat << EOF | hyperve admin recover | grep "No unknown storage pools or volumes found. Nothing to do."
no
yes
EOF

        # Recover container and custom volume that isn't mounted.
        hyperve init testimage c1
        hyperve storage volume create "${poolName}" vol1_test
        hyperve storage volume attach "${poolName}" vol1_test c1 vol1_test /mnt
        hyperve start c1
        hyperve exec c1 --project test -- mount | grep /mnt
        echo "hello world" | hyperve exec c1 --project test -- tee /mnt/test.txt
        hyperve exec c1 --project test -- grep -xF "hello world" /mnt/test.txt
        hyperve stop -f c1
        hyperve snapshot create c1
        hyperve info c1

        hyperve storage volume snapshot create "${poolName}" vol1_test snap0
        hyperve storage volume show "${poolName}" vol1_test
        hyperve storage volume snapshot show "${poolName}" vol1_test snap0

        # Remove container DB records and symlink.
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM instances WHERE name='c1'"
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='c1'"
        rm "${HYPERVE_DIR}/containers/test_c1"

        # Remove mount directories if block backed storage.
        if [ "$poolDriver" != "dir" ] && [ "$poolDriver" != "btrfs" ] && [ "$poolDriver" != "cephfs" ]; then
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/containers/test_c1"
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/containers-snapshots/test_c1/snap0"
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/containers-snapshots/test_c1"
        fi

        # Remove custom volume DB record.
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='vol1_test'"

        # Remove mount directories if block backed storage.
        if [ "$poolDriver" != "dir" ] && [ "$poolDriver" != "btrfs" ] && [ "$poolDriver" != "cephfs" ]; then
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/custom/test_vol1_test"
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/custom-snapshots/test_vol1_test/snap0"
            rmdir "${HYPERVE_DIR}/storage-pools/${poolName}/custom-snapshots/test_vol1_test"
        fi

        # Check container appears removed.
        ! ls "${HYPERVE_DIR}/containers/test_c1" || false
        ! hyperve info c1 || false
        ! hyperve storage volume show "${poolName}" container/c1 || false
        ! hyperve storage volume snapshot show "${poolName}" container/c1 snap0 || false

        if [ "$poolDriver" != "dir" ] && [ "$poolDriver" != "btrfs" ] && [ "$poolDriver" != "cephfs" ]; then
            ! ls "${HYPERVE_DIR}/storage-pools/${poolName}/containers/test_c1" || false
            ! ls "${HYPERVE_DIR}/storage-pools/${poolName}/containers-snapshots/test_c1" || false
        fi

        # Check custom volume appears removed.
        ! hyperve storage volume show "${poolName}" vol1_test || false
        ! hyperve storage volume snapshot show "${poolName}" vol1_test snap0 || false

        # Shutdown HyperVE so pools are unmounted.
        shutdown_hyperve "${HYPERVE_DIR}"

        # Remove empty directory structures for pool drivers that don't have a mounted root.
        # This is so we can test the restoration of the storage pool directory structure.
        if [ "$poolDriver" != "dir" ] && [ "$poolDriver" != "btrfs" ] && [ "$poolDriver" != "cephfs" ]; then
            rm -rvf "${HYPERVE_DIR}/storage-pools/${poolName}"
        fi

        respawn_hyperve "${HYPERVE_DIR}" true

        cat << EOF | hyperve admin recover
no
yes
yes
EOF

        # Check container mount directories have been restored.
        ls "${HYPERVE_DIR}/containers/test_c1"
        ls "${HYPERVE_DIR}/storage-pools/${poolName}/containers/test_c1"
        ls "${HYPERVE_DIR}/storage-pools/${poolName}/containers-snapshots/test_c1/snap0"

        # Check custom volume mount directories have been restored.
        ls "${HYPERVE_DIR}/storage-pools/${poolName}/custom/test_vol1_test"
        ls "${HYPERVE_DIR}/storage-pools/${poolName}/custom-snapshots/test_vol1_test/snap0"

        # Check custom volume record exists with snapshot.
        hyperve storage volume show "${poolName}" vol1_test
        hyperve storage volume snapshot show "${poolName}" vol1_test snap0

        # Check snapshot exists and container can be started.
        hyperve info c1 | grep snap0
        hyperve storage volume ls "${poolName}"
        hyperve storage volume show "${poolName}" container/c1
        hyperve storage volume snapshot show "${poolName}" container/c1 snap0
        hyperve start c1
        hyperve exec c1 --project test -- hostname

        # Check custom volume accessible.
        hyperve exec c1 --project test -- mount | grep /mnt
        hyperve exec c1 --project test -- grep -xF "hello world" /mnt/test.txt

        # Check snapshot can be restored.
        hyperve snapshot restore c1 snap0
        hyperve info c1
        hyperve exec c1 --project test -- hostname

        # Recover container that is running.
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM instances WHERE name='c1'"
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='c1'"

        # Restart HyperVE so internal mount counters are cleared for deleted (but running) container.
        shutdown_hyperve "${HYPERVE_DIR}"
        respawn_hyperve "${HYPERVE_DIR}" true

        cat << EOF | hyperve admin recover
no
yes
yes
EOF

        hyperve info c1 | grep snap0
        hyperve exec c1 --project test -- hostname
        hyperve snapshot restore c1 snap0
        hyperve info c1
        hyperve exec c1 --project test -- hostname

        # Test recover after pool DB config deletion too.
        poolConfigBefore=$(hyperve admin sql global "SELECT key,value FROM storage_pools_config JOIN storage_pools ON storage_pools.id = storage_pools_config.storage_pool_id WHERE storage_pools.name = '${poolName}' ORDER BY key")
        poolSource=$(hyperve storage get "${poolName}" source)
        poolExtraConfig=""

        case $poolDriver in
        lvm)
            poolExtraConfig="lvm.vg_name=$(hyperve storage get "${poolName}" lvm.vg_name)
"
            ;;
        zfs)
            zfsPoolName=$(hyperve storage get "${poolName}" zfs.pool_name)
            poolExtraConfig="zfs.pool_name=${zfsPoolName}
"
            ;;
        ceph)
            poolExtraConfig="ceph.cluster_name=$(hyperve storage get "${poolName}" ceph.cluster_name)
ceph.osd.pool_name=$(hyperve storage get "${poolName}" ceph.osd.pool_name)
ceph.user.name=$(hyperve storage get "${poolName}" ceph.user.name)
"
            ;;
        linstor)
            poolExtraConfig="linstor.resource_group.place_count=$(hyperve storage get "${poolName}" linstor.resource_group.place_count)
linstor.volume.prefix=$(hyperve storage get "${poolName}" linstor.volume.prefix)
linstor.resource_group.name=$(hyperve storage get "${poolName}" linstor.resource_group.name)
"
            ;;
        truenas)
            poolExtraConfig="$(truenas_config)
$(truenas_allow_insecure)
$(truenas_api_key)
"
            ;;
        esac

        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM instances WHERE name='c1'"
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_volumes WHERE name='c1'"
        hyperve admin sql global "PRAGMA foreign_keys=ON; DELETE FROM storage_pools WHERE name='${poolName}'"

        if [ "${poolDriver}" = "zfs" ]; then
            # Recovery must refuse a dataset that was never used by HyperVE.
            zfs create "${zfsPoolName}/empty"
            ! cat << EOF | hyperve admin recover || false
yes
${poolName}
${poolDriver}
${zfsPoolName}/empty

no
yes
yes
EOF
            [ "$(zfs list -H -r -o name "${zfsPoolName}/empty" | wc -l)" = "1" ]
            zfs destroy "${zfsPoolName}/empty"
        fi

        cat << EOF | hyperve admin recover
yes
${poolName}
${poolDriver}
${poolSource}
${poolExtraConfig}
no
yes
yes
EOF

        # Check recovered pool config (from instance backup file) matches what originally was there.
        hyperve storage show "${poolName}"
        poolConfigAfter=$(hyperve admin sql global "SELECT key,value FROM storage_pools_config JOIN storage_pools ON storage_pools.id = storage_pools_config.storage_pool_id WHERE storage_pools.name = '${poolName}' ORDER BY key")
        echo "Before:"
        echo "${poolConfigBefore}"

        echo "After:"
        echo "${poolConfigAfter}"

        [ "${poolConfigBefore}" = "${poolConfigAfter}" ] || false
        hyperve storage show "${poolName}"

        hyperve info c1 | grep snap0
        hyperve exec c1 --project test -- ls
        hyperve snapshot restore c1 snap0
        hyperve info c1
        hyperve exec c1 --project test -- ls
        hyperve delete -f c1
        hyperve storage volume delete "${poolName}" vol1_test
        hyperve project switch default
        hyperve project delete test
    )

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR=${HYPERVE_DIR}
    kill_hyperve "${HYPERVE_IMPORT_DIR}"
}

test_bucket_recover() {
    (
        set -e

        poolName=$(hyperve profile device get default root pool)
        poolDriver=$(hyperve storage show "${poolName}" | awk '/^driver:/ {print $2}')
        bucketName="bucket123"

        # Skip ceph, linstor and truenas drivers, as they do not support storage buckets
        if [ "${poolDriver}" = "ceph" ] || [ "${poolDriver}" = "linstor" ] || [ "${poolDriver}" = "truenas" ]; then
            return 0
        fi

        # Create storage bucket
        hyperve storage bucket create "${poolName}" "${bucketName}"

        # Remove bucket from global DB
        hyperve admin sql global "delete from storage_buckets where name = '${bucketName}'"

        # Recover bucket
        cat << EOF | hyperve admin recover
no
yes
yes
EOF

        # Verify bucket is recovered
        hyperve storage bucket ls "${poolName}" --format compact | grep "${bucketName}"
    )
}

test_backup_import() {
    test_backup_import_with_project
    test_backup_import_with_project fooproject
}

test_backup_import_with_project() {
    project="default"

    if [ "$#" -ne 0 ]; then
        # Create a projects
        project="$1"
        hyperve project create "$project"
        hyperve project create "$project-b"
        hyperve project switch "$project"

        deps/import-busybox --project "$project" --alias testimage
        deps/import-busybox --project "$project-b" --alias testimage

        # Add a root device to the default profile of the project
        pool="hypervetest-$(basename "${HYPERVE_DIR}")"
        hyperve profile device add default root disk path="/" pool="${pool}"
        hyperve profile device add default root disk path="/" pool="${pool}" --project "$project-b"
    fi

    ensure_import_testimage

    # shellcheck disable=2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve launch testimage c1
    hyperve launch testimage c2
    hyperve snapshot create c2

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    # container only

    # create backup
    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve export c1 "${HYPERVE_DIR}/c1-optimized.tar.gz" --optimized-storage --instance-only
    fi

    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz" --instance-only

    # Export without backup.yaml in the tarball, relying on the index config.
    hyperve export c1 "${HYPERVE_DIR}/c1-noconfig.tar" --instance-only --compression none
    tar --delete -f "${HYPERVE_DIR}/c1-noconfig.tar" backup/container/backup.yaml
    hyperve delete --force c1

    # import backup, and ensure it's valid and runnable
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"
    hyperve info c1
    hyperve start c1
    hyperve delete --force c1
    rm "${HYPERVE_DIR}/c1.tar.gz"

    # import backup relying on the config embedded in the index
    hyperve import "${HYPERVE_DIR}/c1-noconfig.tar"
    hyperve info c1
    hyperve start c1
    hyperve delete --force c1
    rm "${HYPERVE_DIR}/c1-noconfig.tar"

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve import "${HYPERVE_DIR}/c1-optimized.tar.gz"
        hyperve info c1
        hyperve start c1
        hyperve delete --force c1
        rm "${HYPERVE_DIR}/c1-optimized.tar.gz"
    fi

    # with snapshots

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve export c2 "${HYPERVE_DIR}/c2-optimized.tar.gz" --optimized-storage
    fi

    hyperve config set c2 user.foo=bar
    hyperve config device override c2 root user.foo=bar
    hyperve export c2 "${HYPERVE_DIR}/c2.tar.gz"
    hyperve delete --force c2

    hyperve import "${HYPERVE_DIR}/c2.tar.gz"

    # A second import needs a new identity.
    ! hyperve import "${HYPERVE_DIR}/c2.tar.gz" c3 || false
    ! hyperve import "${HYPERVE_DIR}/c2.tar.gz" c3 --copy -c volatile.uuid= || false
    hyperve import "${HYPERVE_DIR}/c2.tar.gz" c3 --copy -c user.foo= -c user.bar=baz -d root,user.foo= -d root,user.bar=baz
    [ "$(hyperve config get c3 volatile.uuid)" != "$(hyperve config get c2 volatile.uuid)" ]
    [ "$(hyperve config get c3 volatile.cloud-init.instance-id)" != "$(hyperve config get c2 volatile.cloud-init.instance-id)" ]
    [ "$(hyperve config get c3 volatile.apply_template)" = "copy" ]
    [ "$(hyperve query "/1.0/instances/c3/snapshots/snap0?project=${project}" | jq -r '.config["volatile.uuid"]')" = "$(hyperve config get c3 volatile.uuid)" ]
    hyperve info c2 | grep snap0
    hyperve info c3 | grep snap0

    # check the config and device overrides
    [ "$(hyperve config get c2 user.foo)" = "bar" ]
    [ "$(hyperve config device get c2 root user.foo)" = "bar" ]
    [ "$(hyperve config get c3 user.foo)" = "" ]
    [ "$(hyperve config get c3 user.bar)" = "baz" ]
    [ "$(hyperve config device get c3 root user.foo)" = "" ]
    [ "$(hyperve config device get c3 root user.bar)" = "baz" ]
    hyperve start c2
    hyperve start c3
    hyperve stop c2 --force
    hyperve stop c3 --force

    # Import into a restricted project, the volatile keys of the backup get regenerated.
    hyperve project create "$project-restricted" -c restricted=true -c restricted.snapshots=allow -c features.images=false
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")" --project "$project-restricted"
    hyperve import "${HYPERVE_DIR}/c2.tar.gz" --project "$project-restricted"
    hyperve info c2 --project "$project-restricted" | grep snap0
    hyperve start c2 --project "$project-restricted"
    hyperve stop c2 --project "$project-restricted" --force
    hyperve snapshot restore c2 snap0 --project "$project-restricted"
    hyperve delete c2 --project "$project-restricted"
    hyperve project delete "$project-restricted"

    if [ "$#" -ne 0 ]; then
        # Import into different project (before deleting earlier import).
        hyperve import "${HYPERVE_DIR}/c2.tar.gz" --project "$project-b" --copy
        hyperve import "${HYPERVE_DIR}/c2.tar.gz" --project "$project-b" c3 --copy
        hyperve info c2 --project "$project-b" | grep snap0
        hyperve info c3 --project "$project-b" | grep snap0
        hyperve start c2 --project "$project-b"
        hyperve start c3 --project "$project-b"
        hyperve stop c2 --project "$project-b" --force
        hyperve stop c3 --project "$project-b" --force
        hyperve snapshot restore c2 snap0 --project "$project-b"
        hyperve snapshot restore c3 snap0 --project "$project-b"
        hyperve delete --force c2 --project "$project-b"
        hyperve delete --force c3 --project "$project-b"
    fi

    hyperve snapshot restore c2 snap0
    hyperve snapshot restore c3 snap0
    hyperve start c2
    hyperve start c3
    hyperve delete --force c2
    hyperve delete --force c3
    rm "${HYPERVE_DIR}/c2.tar.gz"

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve import "${HYPERVE_DIR}/c2-optimized.tar.gz"
        hyperve import "${HYPERVE_DIR}/c2-optimized.tar.gz" c3 --copy
        hyperve info c2 | grep snap0
        hyperve info c3 | grep snap0
        hyperve start c2
        hyperve start c3
        hyperve stop c2 --force
        hyperve stop c3 --force
        hyperve snapshot restore c2 snap0
        hyperve snapshot restore c3 snap0
        hyperve start c2
        hyperve start c3
        hyperve delete --force c2
        hyperve delete --force c3
        rm "${HYPERVE_DIR}/c2-optimized.tar.gz"
    fi

    # Test exporting container and snapshot names that container hyphens.
    # Also check that the container storage volume config is correctly captured and restored.
    default_pool="$(hyperve profile device get default root pool)"

    hyperve launch testimage c1-foo
    hyperve storage volume set "${default_pool}" container/c1-foo user.foo=c1-foo-snap0
    hyperve snapshot create c1-foo c1-foo-snap0
    hyperve storage volume set "${default_pool}" container/c1-foo user.foo=c1-foo-snap1
    hyperve snapshot create c1-foo c1-foo-snap1
    hyperve storage volume set "${default_pool}" container/c1-foo user.foo=post-c1-foo-snap1

    hyperve export c1-foo "${HYPERVE_DIR}/c1-foo.tar.gz"
    hyperve delete --force c1-foo

    hyperve import "${HYPERVE_DIR}/c1-foo.tar.gz"
    hyperve storage volume ls "${default_pool}"
    hyperve storage volume get "${default_pool}" container/c1-foo user.foo | grep -Fx "post-c1-foo-snap1"
    hyperve storage volume get "${default_pool}" container/c1-foo/c1-foo-snap0 user.foo | grep -Fx "c1-foo-snap0"
    hyperve storage volume get "${default_pool}" container/c1-foo/c1-foo-snap1 user.foo | grep -Fx "c1-foo-snap1"
    hyperve delete --force c1-foo
    rm "${HYPERVE_DIR}/c1-foo.tar.gz"

    # Create new storage pools
    hyperve storage create pool_1 dir
    hyperve storage create pool_2 dir

    # Export created container
    hyperve init testimage c3 -s pool_1
    hyperve export c3 "${HYPERVE_DIR}/c3.tar.gz"

    # Remove container and storage pool
    hyperve rm -f c3
    hyperve storage delete pool_1

    # This should succeed as it will fall back on the default pool
    hyperve import "${HYPERVE_DIR}/c3.tar.gz"

    hyperve rm -f c3

    # Remove root device
    hyperve profile device remove default root

    # This should fail as the expected storage is not available, and there is no default
    ! hyperve import "${HYPERVE_DIR}/c3.tar.gz" || false

    # Specify pool explicitly; this should fails as the pool doesn't exist
    ! hyperve import "${HYPERVE_DIR}/c3.tar.gz" -s pool_1 || false

    # Specify pool explicitly
    hyperve import "${HYPERVE_DIR}/c3.tar.gz" -s pool_2

    hyperve rm -f c3

    # Import from stdin
    hyperve import - -s pool_2 < "${HYPERVE_DIR}/c3.tar.gz"
    hyperve rm -f c3

    rm "${HYPERVE_DIR}/c3.tar.gz"

    # Reset default storage pool
    hyperve profile device add default root disk path=/ pool="${default_pool}"

    hyperve storage delete pool_2

    if [ "$#" -ne 0 ]; then
        hyperve image rm testimage
        hyperve image rm testimage --project "$project-b"
        hyperve project switch default
        hyperve project delete "$project"
        hyperve project delete "$project-b"
    fi
}

test_backup_export() {
    test_backup_export_with_project
    test_backup_export_with_project fooproject
}

test_backup_export_with_project() {
    project="default"

    if [ "$#" -ne 0 ]; then
        # Create a project
        project="$1"
        hyperve project create "$project"
        hyperve project switch "$project"

        deps/import-busybox --project "$project" --alias testimage

        # Add a root device to the default profile of the project
        pool="hypervetest-$(basename "${HYPERVE_DIR}")"
        hyperve profile device add default root disk path="/" pool="${pool}"
    fi

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve launch testimage c1
    hyperve snapshot create c1

    mkdir "${HYPERVE_DIR}/optimized" "${HYPERVE_DIR}/non-optimized"
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    # container only

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve export c1 "${HYPERVE_DIR}/c1-optimized.tar.gz" --optimized-storage --instance-only
        tar -xzf "${HYPERVE_DIR}/c1-optimized.tar.gz" -C "${HYPERVE_DIR}/optimized"

        [ -f "${HYPERVE_DIR}/optimized/backup/index.yaml" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/container.bin" ]
        [ ! -d "${HYPERVE_DIR}/optimized/backup/snapshots" ]
        rm "${HYPERVE_DIR}/c1-optimized.tar.gz"
    fi

    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz" --instance-only
    tar -xzf "${HYPERVE_DIR}/c1.tar.gz" -C "${HYPERVE_DIR}/non-optimized"

    # check tarball content
    [ -f "${HYPERVE_DIR}/non-optimized/backup/index.yaml" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/container" ]
    [ ! -d "${HYPERVE_DIR}/non-optimized/backup/snapshots" ]

    rm -rf "${HYPERVE_DIR}/non-optimized/"* "${HYPERVE_DIR}/optimized/"*
    rm "${HYPERVE_DIR}/c1.tar.gz"

    # with snapshots

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve export c1 "${HYPERVE_DIR}/c1-optimized.tar.gz" --optimized-storage
        tar -xzf "${HYPERVE_DIR}/c1-optimized.tar.gz" -C "${HYPERVE_DIR}/optimized"

        [ -f "${HYPERVE_DIR}/optimized/backup/index.yaml" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/container.bin" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/snapshots/snap0.bin" ]
        rm "${HYPERVE_DIR}/c1-optimized.tar.gz"
    fi

    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
    tar -xzf "${HYPERVE_DIR}/c1.tar.gz" -C "${HYPERVE_DIR}/non-optimized"

    # check tarball content
    [ -f "${HYPERVE_DIR}/non-optimized/backup/index.yaml" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/container" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/snapshots/snap0" ]

    hyperve delete --force c1
    rm -rf "${HYPERVE_DIR}/optimized" "${HYPERVE_DIR}/non-optimized"
    rm "${HYPERVE_DIR}/c1.tar.gz"

    # Check if hyphens cause issues when creating backups
    hyperve launch testimage c1-foo
    hyperve snapshot create c1-foo

    hyperve export c1-foo "${HYPERVE_DIR}/c1-foo.tar.gz"

    # Export to stdout
    hyperve export c1-foo - > /dev/null

    hyperve delete --force c1-foo
    rm "${HYPERVE_DIR}/c1-foo.tar.gz"

    if [ "$#" -ne 0 ]; then
        hyperve image rm testimage
        hyperve project switch default
        hyperve project delete "$project"
    fi
}

test_backup_rename() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    if ! hyperve query -X POST /1.0/instances/c1/backups/backupmissing -d '{\"name\": \"backupnewname\"}' --wait 2>&1 | grep -q "Error: Instance backup not found"; then
        echo "invalid rename response for missing container"
        false
    fi

    hyperve init testimage c1

    if ! hyperve query -X POST /1.0/instances/c1/backups/backupmissing -d '{\"name\": \"backupnewname\"}' --wait 2>&1 | grep -q "Error: Instance backup not found"; then
        echo "invalid rename response for missing backup"
        false
    fi

    # Create backup
    hyperve query -X POST --wait -d '{\"name\":\"foo\"}' /1.0/instances/c1/backups

    # All backups should be listed
    hyperve query /1.0/instances/c1/backups | jq .'[0]' | grep instances/c1/backups/foo

    # The specific backup should exist
    hyperve query /1.0/instances/c1/backups/foo

    # Rename the container which should rename the backup(s) as well
    hyperve mv c1 c2

    # All backups should be listed
    hyperve query /1.0/instances/c2/backups | jq .'[0]' | grep instances/c2/backups/foo

    # The specific backup should exist
    hyperve query /1.0/instances/c2/backups/foo

    # The old backup should not exist
    ! hyperve query /1.0/instances/c1/backups/foo || false

    hyperve delete --force c2
}

test_backup_volume_export() {
    test_backup_volume_export_with_project default "hypervetest-$(basename "${HYPERVE_DIR}")"
    test_backup_volume_export_with_project fooproject "hypervetest-$(basename "${HYPERVE_DIR}")"

    if [ "$hyperve_backend" = "ceph" ] && [ -n "${HYPERVE_CEPH_CEPHFS:-}" ]; then
        custom_vol_pool="hypervetest-$(basename "${HYPERVE_DIR}")-cephfs"
        hyperve storage create "${custom_vol_pool}" cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")-cephfs"

        test_backup_volume_export_with_project default "${custom_vol_pool}"
        test_backup_volume_export_with_project fooproject "${custom_vol_pool}"

        hyperve storage rm "${custom_vol_pool}"
    fi
}

test_backup_volume_export_with_project() {
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    project="$1"
    custom_vol_pool="$2"

    if [ "${project}" != "default" ]; then
        # Create a project.
        hyperve project create "$project"
        hyperve project create "$project-b"
        hyperve project switch "$project"

        deps/import-busybox --project "$project" --alias testimage
        deps/import-busybox --project "$project-b" --alias testimage

        # Add a root device to the default profile of the project.
        hyperve profile device add default root disk path="/" pool="${pool}"
    fi

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    mkdir "${HYPERVE_DIR}/optimized" "${HYPERVE_DIR}/non-optimized"
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    # Create test container.
    hyperve init testimage c1

    # Create custom storage volume.
    hyperve storage volume create "${custom_vol_pool}" testvol

    # Attach storage volume to the test container and start.
    hyperve storage volume attach "${custom_vol_pool}" testvol c1 testvol /mnt
    hyperve start c1

    # Create file on the custom volume.
    echo foo | hyperve file push - c1/mnt/test

    # Snapshot the custom volume.
    hyperve storage volume set "${custom_vol_pool}" testvol user.foo=test-snap0
    hyperve storage volume snapshot create "${custom_vol_pool}" testvol test-snap0

    # Change the content (the snapshot will contain the old value).
    echo bar | hyperve file push - c1/mnt/test

    hyperve storage volume set "${custom_vol_pool}" testvol user.foo=test-snap1
    hyperve storage volume snapshot create "${custom_vol_pool}" testvol test-snap1
    hyperve storage volume set "${custom_vol_pool}" testvol user.foo=post-test-snap1

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        # Create optimized backup without snapshots.
        hyperve storage volume export "${custom_vol_pool}" testvol "${HYPERVE_DIR}/testvol-optimized.tar.gz" --volume-only --optimized-storage

        [ -f "${HYPERVE_DIR}/testvol-optimized.tar.gz" ]

        # Extract backup tarball.
        tar -xzf "${HYPERVE_DIR}/testvol-optimized.tar.gz" -C "${HYPERVE_DIR}/optimized"

        [ -f "${HYPERVE_DIR}/optimized/backup/index.yaml" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/volume.bin" ]
        [ ! -d "${HYPERVE_DIR}/optimized/backup/volume-snapshots" ]
        rm "${HYPERVE_DIR}/testvol-optimized.tar.gz"
    fi

    # Create non-optimized backup without snapshots.
    hyperve storage volume export "${custom_vol_pool}" testvol "${HYPERVE_DIR}/testvol.tar.gz" --volume-only

    [ -f "${HYPERVE_DIR}/testvol.tar.gz" ]

    # Extract non-optimized backup tarball.
    tar -xzf "${HYPERVE_DIR}/testvol.tar.gz" -C "${HYPERVE_DIR}/non-optimized"

    # Check tarball content.
    [ -f "${HYPERVE_DIR}/non-optimized/backup/index.yaml" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/volume" ]
    [ "$(cat "${HYPERVE_DIR}/non-optimized/backup/volume/test")" = "bar" ]
    [ ! -d "${HYPERVE_DIR}/non-optimized/backup/volume-snapshots" ]

    ! grep -q -- '- test-snap0' "${HYPERVE_DIR}/non-optimized/backup/index.yaml" || false

    rm -rf "${HYPERVE_DIR}/non-optimized/"*
    rm "${HYPERVE_DIR}/testvol.tar.gz"

    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        # Create optimized backup with snapshots.
        hyperve storage volume export "${custom_vol_pool}" testvol "${HYPERVE_DIR}/testvol-optimized.tar.gz" --optimized-storage

        [ -f "${HYPERVE_DIR}/testvol-optimized.tar.gz" ]

        # Extract backup tarball.
        tar -xzf "${HYPERVE_DIR}/testvol-optimized.tar.gz" -C "${HYPERVE_DIR}/optimized"

        [ -f "${HYPERVE_DIR}/optimized/backup/index.yaml" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/volume.bin" ]
        [ -f "${HYPERVE_DIR}/optimized/backup/volume-snapshots/test-snap0.bin" ]
    fi

    # Create non-optimized backup with snapshots.
    hyperve storage volume export "${custom_vol_pool}" testvol "${HYPERVE_DIR}/testvol.tar.gz"

    [ -f "${HYPERVE_DIR}/testvol.tar.gz" ]

    # Extract backup tarball.
    tar -xzf "${HYPERVE_DIR}/testvol.tar.gz" -C "${HYPERVE_DIR}/non-optimized"

    # Check tarball content.
    [ -f "${HYPERVE_DIR}/non-optimized/backup/index.yaml" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/volume" ]
    [ "$(cat "${HYPERVE_DIR}/non-optimized/backup/volume/test")" = "bar" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/volume-snapshots/test-snap0" ]
    [ "$(cat "${HYPERVE_DIR}/non-optimized/backup/volume-snapshots/test-snap0/test")" = "foo" ]

    grep -q -- '- test-snap0' "${HYPERVE_DIR}/non-optimized/backup/index.yaml"

    rm -rf "${HYPERVE_DIR}/non-optimized/"*

    # Test non-optimized import.
    hyperve stop -f c1
    hyperve storage volume detach "${custom_vol_pool}" testvol c1
    hyperve storage volume delete "${custom_vol_pool}" testvol
    hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol.tar.gz"
    hyperve storage volume ls "${custom_vol_pool}"
    hyperve storage volume get "${custom_vol_pool}" testvol user.foo | grep -Fx "post-test-snap1"
    hyperve storage volume snapshot show "${custom_vol_pool}" testvol test-snap0
    hyperve storage volume get "${custom_vol_pool}" testvol/test-snap0 user.foo | grep -Fx "test-snap0"
    hyperve storage volume get "${custom_vol_pool}" testvol/test-snap1 user.foo | grep -Fx "test-snap1"

    hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol.tar.gz" testvol2
    hyperve storage volume attach "${custom_vol_pool}" testvol c1 testvol /mnt
    hyperve storage volume attach "${custom_vol_pool}" testvol2 c1 testvol2 /mnt2
    hyperve start c1
    hyperve exec c1 --project "$project" -- stat /mnt/test
    hyperve exec c1 --project "$project" -- stat /mnt2/test
    hyperve stop -f c1

    if [ "${project}" != "default" ]; then
        # Import into different project (before deleting earlier import).
        hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol.tar.gz" --project "$project-b"
        hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol.tar.gz" --project "$project-b" testvol2
        hyperve storage volume delete "${custom_vol_pool}" testvol --project "$project-b"
        hyperve storage volume delete "${custom_vol_pool}" testvol2 --project "$project-b"
    fi

    # Test import from a URL.
    port="$(local_tcp_port)"
    python3 -m http.server --bind 127.0.0.1 --directory "${HYPERVE_DIR}" "${port}" > /dev/null 2>&1 &
    http_pid=$!
    while ! curl -s -o /dev/null "http://127.0.0.1:${port}/"; do
        sleep 0.1
    done

    hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/testvol.tar.gz" testvol3
    hyperve storage volume get "${custom_vol_pool}" testvol3 user.foo | grep -Fx "post-test-snap1"
    hyperve storage volume get "${custom_vol_pool}" testvol3/test-snap0 user.foo | grep -Fx "test-snap0"
    hyperve storage volume delete "${custom_vol_pool}" testvol3
    ! hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/missing.tar.gz" testvol3 || false

    # A file that isn't a backup is refused.
    head -c 1M /dev/zero > "${HYPERVE_DIR}/notbackup.iso"
    hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/notbackup.iso" testvol3 2>&1 | grep -F "isn't a volume backup"
    rm "${HYPERVE_DIR}/notbackup.iso"

    if [ "${project}" != "default" ]; then
        # Downloads are bounded by the project's disk budget.
        disk_usage="$(hyperve query "/1.0/projects/${project}-b/state" | jq -r .resources.disk.usage)"
        hyperve project set "$project-b" limits.disk="$((disk_usage + 10))B"
        hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/testvol.tar.gz" testvol3 --project "$project-b" 2>&1 | grep -F "exceeding quota"
        hyperve project unset "$project-b" limits.disk

        # Restricted projects only import from their allowed servers.
        hyperve project set "$project-b" restricted=true
        hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/testvol.tar.gz" testvol3 --project "$project-b" 2>&1 | grep -F "isn't allowed in this project"
        hyperve project set "$project-b" restricted.backups.servers="127.0.0.1:${port}"
        hyperve storage volume import-url "${custom_vol_pool}" "http://127.0.0.1:${port}/testvol.tar.gz" testvol3 --project "$project-b"
        hyperve storage volume delete "${custom_vol_pool}" testvol3 --project "$project-b"
        hyperve project unset "$project-b" restricted.backups.servers
        hyperve project unset "$project-b" restricted
    fi

    kill "${http_pid}"

    # Test optimized import.
    if [ "$hyperve_backend" = "btrfs" ] || [ "$hyperve_backend" = "zfs" ]; then
        hyperve storage volume detach "${custom_vol_pool}" testvol c1
        hyperve storage volume detach "${custom_vol_pool}" testvol2 c1
        hyperve storage volume delete "${custom_vol_pool}" testvol
        hyperve storage volume delete "${custom_vol_pool}" testvol2
        hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol-optimized.tar.gz"
        hyperve storage volume ls "${custom_vol_pool}"
        hyperve storage volume get "${custom_vol_pool}" testvol user.foo | grep -Fx "post-test-snap1"
        hyperve storage volume get "${custom_vol_pool}" testvol/test-snap0 user.foo | grep -Fx "test-snap0"
        hyperve storage volume get "${custom_vol_pool}" testvol/test-snap1 user.foo | grep -Fx "test-snap1"

        hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol-optimized.tar.gz" testvol2
        hyperve storage volume attach "${custom_vol_pool}" testvol c1 testvol /mnt
        hyperve storage volume attach "${custom_vol_pool}" testvol2 c1 testvol2 /mnt2
        hyperve start c1
        hyperve exec c1 --project "$project" -- stat /mnt/test
        hyperve exec c1 --project "$project" -- stat /mnt2/test
        hyperve stop -f c1

        if [ "${project}" != "default" ]; then
            # Import into different project (before deleting earlier import).
            hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol-optimized.tar.gz" --project "$project-b"
            hyperve storage volume import "${custom_vol_pool}" "${HYPERVE_DIR}/testvol-optimized.tar.gz" --project "$project-b" testvol2
            hyperve storage volume delete "${custom_vol_pool}" testvol --project "$project-b"
            hyperve storage volume delete "${custom_vol_pool}" testvol2 --project "$project-b"
        fi

        rm "${HYPERVE_DIR}/testvol-optimized.tar.gz"
    fi

    # Export to stdout / import from stdin
    hyperve storage volume detach "${custom_vol_pool}" testvol2 c1
    hyperve storage volume rm "${custom_vol_pool}" testvol2
    hyperve storage volume import "${custom_vol_pool}" - testvol2 < "${HYPERVE_DIR}/testvol.tar.gz"
    hyperve storage volume export "${custom_vol_pool}" testvol2 - > /dev/null

    # Clean up.
    rm -rf "${HYPERVE_DIR}/non-optimized/"* "${HYPERVE_DIR}/optimized/"*
    hyperve storage volume detach "${custom_vol_pool}" testvol c1
    hyperve storage volume rm "${custom_vol_pool}" testvol
    hyperve storage volume rm "${custom_vol_pool}" testvol2
    hyperve rm -f c1
    rmdir "${HYPERVE_DIR}/optimized"
    rmdir "${HYPERVE_DIR}/non-optimized"
    rm "${HYPERVE_DIR}/testvol.tar.gz"

    if [ "${project}" != "default" ]; then
        hyperve project switch default
        hyperve image rm testimage --project "$project"
        hyperve image rm testimage --project "$project-b"
        hyperve project delete "$project"
        hyperve project delete "$project-b"
    fi
}

test_backup_volume_rename_delete() {
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    # Create test volume.
    hyperve storage volume create "${pool}" vol1

    if ! hyperve query -X POST /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups/backupmissing -d '{\"name\": \"backupnewname\"}' --wait 2>&1 | grep -q "Error: Storage volume backup not found"; then
        echo "invalid rename response for missing storage volume"
        false
    fi

    # Create backup.
    hyperve query -X POST --wait -d '{\"name\":\"foo\"}' /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups

    # All backups should be listed.
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups | jq .'[0]' | grep storage-pools/"${pool}"/volumes/custom/vol1/backups/foo

    # The specific backup should exist.
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups/foo
    stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol1/foo

    # Delete backup and check it is removed from DB and disk.
    hyperve query -X DELETE --wait /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups/foo
    ! hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups/foo || false
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol1/foo || false
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol1 || false

    # Create backup again to test rename.
    hyperve query -X POST --wait -d '{\"name\":\"foo\"}' /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups

    # Rename the container which should rename the backup(s) as well.
    hyperve storage volume rename "${pool}" vol1 vol2

    # All backups should be listed.
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol2/backups | jq .'[0]' | grep storage-pools/"${pool}"/volumes/custom/vol2/backups/foo

    # The specific backup should exist.
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol2/backups/foo
    stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol2/foo

    # The old backup should not exist.
    ! hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol1/backups/foo || false
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol1/foo || false
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol1 || false

    # Rename backup itself and check its renamed in DB and on disk.
    hyperve query -X POST --wait -d '{\"name\":\"foo2\"}' /1.0/storage-pools/"${pool}"/volumes/custom/vol2/backups/foo
    hyperve query /1.0/storage-pools/"${pool}"/volumes/custom/vol2/backups | jq .'[0]' | grep storage-pools/"${pool}"/volumes/custom/vol2/backups/foo2
    stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol2/foo2
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol2/foo || false

    # Remove volume and check the backups are removed too.
    hyperve storage volume rm "${pool}" vol2
    ! stat "${HYPERVE_DIR}"/backups/custom/"${pool}"/default_vol2 || false
}

test_backup_different_instance_uuid() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    echo "==> Checking instances UUID during backup operation"
    hyperve launch testimage c1
    initialUUID=$(hyperve config get c1 volatile.uuid)
    initialGenerationID=$(hyperve config get c1 volatile.uuid.generation)

    # export and import to trigger new UUID generation
    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
    hyperve delete -f c1
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"
    rm "${HYPERVE_DIR}/c1.tar.gz"

    newUUID=$(hyperve config get c1 volatile.uuid)
    newGenerationID=$(hyperve config get c1 volatile.uuid.generation)

    if [ "${initialGenerationID}" != "${newGenerationID}" ] || [ "${initialUUID}" != "${newUUID}" ]; then
        echo "==> UUID of the instance should remain the same after importing the backup file"
        false
    fi

    hyperve delete -f c1
}

test_backup_volume_expiry() {
    poolName=$(hyperve profile device get default root pool)

    # Create custom volume.
    hyperve storage volume create "${poolName}" vol1

    # Create storage volume backups using the API directly.
    # The first one is created with an expiry date, the second one never expires.
    hyperve query -X POST -d '{\"expires_at\":\"2023-07-17T00:00:00Z\"}' /1.0/storage-pools/"${poolName}"/volumes/custom/vol1/backups
    hyperve query -X POST -d '{}' /1.0/storage-pools/"${poolName}"/volumes/custom/vol1/backups

    # Check that both backups are listed.
    [ "$(hyperve query /1.0/storage-pools/"${poolName}"/volumes/custom/vol1/backups | jq '.[]' | wc -l)" -eq 2 ]

    # Restart HyperVE which will trigger the task which removes expired volume backups.
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    # Check that there's only one backup remaining.
    [ "$(hyperve query /1.0/storage-pools/"${poolName}"/volumes/custom/vol1/backups | jq '.[]' | wc -l)" -eq 1 ]

    # Cleanup.
    hyperve storage volume delete "${poolName}" vol1
}

test_backup_export_import_recover() {
    (
        set -e

        poolName=$(hyperve profile device get default root pool)

        ensure_import_testimage
        ensure_has_localhost_remote "${HYPERVE_ADDR}"

        # Create and export an instance.
        hyperve launch testimage c1
        hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
        hyperve delete -f c1

        # Import instance and remove no longer required tarball.
        hyperve import "${HYPERVE_DIR}/c1.tar.gz" c2
        rm "${HYPERVE_DIR}/c1.tar.gz"

        # Remove imported instance entries from database.
        hyperve admin sql global "delete from instances where name = 'c2'"
        hyperve admin sql global "delete from storage_volumes where name = 'c2'"

        # Recover removed instance.
        cat << EOF | hyperve admin recover
no
yes
yes
EOF

        # Remove recovered instance.
        hyperve rm -f c2
    )
}

test_backup_export_import_instance_only() {
    poolName=$(hyperve profile device get default root pool)

    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Create an instance with snapshot.
    hyperve init testimage c1
    hyperve snapshot create c1

    # Export the instance and remove it.
    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz" --instance-only
    hyperve delete -f c1

    # Import the instance from tarball.
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"

    # Verify imported instance has no snapshots.
    [ "$(hyperve query "/1.0/storage-pools/${poolName}/volumes/container/c1/snapshots" | jq "length == 0")" = "true" ]

    rm "${HYPERVE_DIR}/c1.tar.gz"
    hyperve delete -f c1
}
