test_storage_volume_snapshots() {
    ensure_import_testimage

    # shellcheck disable=2039,3043
    local HYPERVE_STORAGE_DIR hyperve_backend

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    HYPERVE_STORAGE_DIR=$(mktemp -d -p "${TEST_DIR}" XXXXXXXXX)
    chmod +x "${HYPERVE_STORAGE_DIR}"
    spawn_hyperve "${HYPERVE_STORAGE_DIR}" false
    token="$(HYPERVE_DIR=${HYPERVE_DIR} hyperve config trust add foo -q)"
    # shellcheck disable=2153
    hyperve remote add test "${HYPERVE_ADDR}" --accept-certificate --token "${token}"

    # shellcheck disable=2039,3043
    local storage_pool storage_volume
    storage_pool="hypervetest-$(basename "${HYPERVE_STORAGE_DIR}")-pool"
    storage_pool2="${storage_pool}2"
    storage_volume="${storage_pool}-vol"

    if [ "${hyperve_backend}" = "linstor" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" linstor.resource_group.place_count=1
    elif [ "${hyperve_backend}" = "truenas" ]; then
        hyperve storage create "$storage_pool" "$hyperve_backend" "$(truenas_source)/" "$(truenas_config)" "$(truenas_allow_insecure)" "$(truenas_api_key)"
    else
        hyperve storage create "$storage_pool" "$hyperve_backend"
    fi

    hyperve storage volume create "${storage_pool}" "${storage_volume}"
    hyperve launch testimage c1 -s "${storage_pool}"
    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 "${storage_volume}" /mnt
    # Create file on volume
    echo foobar > "${TEST_DIR}/testfile"
    hyperve file push "${TEST_DIR}/testfile" c1/mnt/testfile

    # Validate file
    hyperve exec c1 -- test -f /mnt/testfile
    [ "$(hyperve exec c1 -- cat /mnt/testfile)" = 'foobar' ]

    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1
    # This will create a snapshot named 'snap0'
    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}"
    hyperve storage volume snapshot list "${storage_pool}" "${storage_volume}" | grep -q "snap0"
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep 'name: snap0'
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep 'expires_at: 0001-01-01T00:00:00Z'

    # edit volume snapshot description
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | sed 's/^description:.*/description: foo/' | hyperve storage volume edit "${storage_pool}" "${storage_volume}/snap0"
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep -q 'description: foo'

    # edit volume snapshot expiry date
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | sed 's/^expires_at:.*/expires_at: 2100-01-02T15:04:05Z/' | hyperve storage volume edit "${storage_pool}" "${storage_volume}/snap0"
    # Depending on the timezone of the runner, some values will be different.
    # Both the year (2100) and the month (01) will be constant though.
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep -q '^expires_at: 2100-01'
    # Reset/remove expiry date
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | sed '/^expires_at:/d' | hyperve storage volume edit "${storage_pool}" "${storage_volume}/snap0"
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep -q '^expires_at: 0001-01-01T00:00:00Z'

    hyperve storage volume set "${storage_pool}" "${storage_volume}" snapshots.expiry '1d'
    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}"
    ! hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap1 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false

    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}" --no-expiry
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap2 | grep -q 'expires_at: 0001-01-01T00:00:00Z' || false

    hyperve storage volume snapshot rm "${storage_pool}" "${storage_volume}" "snap2"
    hyperve storage volume snapshot rm "${storage_pool}" "${storage_volume}" "snap1"

    # Test snapshot renaming
    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}"
    hyperve storage volume snapshot list "${storage_pool}" "${storage_volume}" | grep -q "snap1"
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap1 | grep 'name: snap1'
    hyperve storage volume snapshot rename "${storage_pool}" "${storage_volume}" snap1 foo
    hyperve storage volume snapshot list "${storage_pool}" "${storage_volume}" | grep -q "foo"
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" foo | grep 'name: foo'

    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 "${storage_volume}" /mnt
    # Delete file on volume
    hyperve file delete c1/mnt/testfile

    # Validate file
    ! hyperve exec c1 -- test -f /mnt/testfile || false

    # This should fail since you cannot restore a snapshot when the target volume
    # is attached to the container
    ! hyperve storage volume snapshot restore "${storage_pool}" "${storage_volume}" snap0 || false

    hyperve stop -f c1
    hyperve storage volume snapshot restore "${storage_pool}" "${storage_volume}" foo

    hyperve start c1
    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1
    hyperve storage volume snapshot restore "${storage_pool}" "${storage_volume}" foo
    hyperve storage volume attach "${storage_pool}" "${storage_volume}" c1 "${storage_volume}" /mnt

    # Validate file
    hyperve exec c1 -- test -f /mnt/testfile
    [ "$(hyperve exec c1 -- cat /mnt/testfile)" = 'foobar' ]

    hyperve storage volume detach "${storage_pool}" "${storage_volume}" c1
    hyperve delete -f c1
    hyperve storage volume delete "${storage_pool}" "${storage_volume}"

    # Check snapshots naming conflicts.
    hyperve storage volume create "${storage_pool}" "vol1"
    hyperve storage volume create "${storage_pool}" "vol1-snap0"
    hyperve storage volume snapshot create "${storage_pool}" "vol1" "snap0"
    hyperve storage volume delete "${storage_pool}" "vol1"
    hyperve storage volume delete "${storage_pool}" "vol1-snap0"

    # Check snapshot pattern
    hyperve storage volume create "${storage_pool}" "vol1"
    hyperve storage volume snapshot create "${storage_pool}" "vol1"
    hyperve storage volume snapshot show "${storage_pool}" "vol1" "snap0"
    hyperve storage volume set "${storage_pool}" "vol1" snapshots.pattern="test%d"
    hyperve storage volume snapshot create "${storage_pool}" "vol1"
    hyperve storage volume snapshot show "${storage_pool}" "vol1" "test0"
    hyperve storage volume delete "${storage_pool}" "vol1"

    # Check snapshot restore of type block volumes.
    hyperve storage volume create "${storage_pool}" "vol1" --type block
    hyperve storage volume snapshot create "${storage_pool}" "vol1" "snap0"
    hyperve storage volume snapshot restore "${storage_pool}" "vol1" "snap0"
    hyperve storage volume delete "${storage_pool}" "vol1"

    # Check filesystem specific config keys cannot be applied on type block volumes.
    ! hyperve storage volume create "${storage_pool}" "vol1" --type block block.filesystem=btrfs || false
    ! hyperve storage volume create "${storage_pool}" "vol1" --type block block.mount_options=xyz || false

    # Check snapshot copy (mode pull).
    hyperve launch testimage "c1"
    hyperve storage volume create "${storage_pool}" "vol1"
    hyperve storage volume attach "${storage_pool}" "vol1" "c1" "vol1" /mnt
    hyperve exec "c1" -- touch /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume snapshot create "${storage_pool}" "vol1" "snap0"
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2" --mode pull
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy (mode pull, remote).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2" --mode pull
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy (mode push).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2" --mode push
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy (mode push, remote).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2" --mode push
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy (mode relay).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2" --mode relay
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy (mode relay, remote).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2" --mode relay
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy between pools.
    hyperve storage create "${storage_pool2}" dir
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool2}/vol2"
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool2}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool2}" "vol2"
    hyperve storage delete "${storage_pool2}"

    # Check snapshot copy between pools (remote).
    hyperve storage create "${storage_pool2}" dir
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool2}/vol2"
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool2}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool2}" "vol2"
    hyperve storage volume copy "test:${storage_pool}/vol1/snap0" "${storage_pool2}/vol2"
    hyperve launch testimage "c1"
    hyperve storage volume attach "${storage_pool2}" "vol2" "c1" "vol2" /mnt
    hyperve exec "c1" -- test -f /mnt/foo
    hyperve delete -f "c1"
    hyperve storage volume delete "${storage_pool2}" "vol2"
    hyperve storage delete "${storage_pool2}"

    # Check snapshot volume only copy.
    ! hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2" --volume-only || false
    hyperve storage volume copy "${storage_pool}/vol1" "${storage_pool}/vol2" --volume-only
    [ "$(hyperve query "/1.0/storage-pools/${storage_pool}/volumes/custom/vol2/snapshots" | jq "length == 0")" = "true" ]
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot volume only copy (remote).
    ! hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2" --volume-only || false
    hyperve storage volume copy "${storage_pool}/vol1" "test:${storage_pool}/vol2" --volume-only
    [ "$(hyperve query "/1.0/storage-pools/${storage_pool}/volumes/custom/vol2/snapshots" | jq "length == 0")" = "true" ]
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot refresh.
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2"
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol2" --refresh
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot refresh (remote).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2"
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol2" --refresh
    hyperve storage volume delete "${storage_pool}" "vol2"

    # Check snapshot copy between projects.
    hyperve project create project1
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "${storage_pool}/vol1" --target-project project1
    [ "$(hyperve query "/1.0/storage-pools/${storage_pool}/volumes?project=project1" | jq "length == 1")" = "true" ]
    hyperve storage volume delete "${storage_pool}" "vol1" --project project1

    # Check snapshot copy between projects (remote).
    hyperve storage volume copy "${storage_pool}/vol1/snap0" "test:${storage_pool}/vol1" --target-project project1
    [ "$(hyperve query "/1.0/storage-pools/${storage_pool}/volumes?project=project1" | jq "length == 1")" = "true" ]
    hyperve storage volume delete "${storage_pool}" "vol1" --project project1

    hyperve storage volume delete "${storage_pool}" "vol1"
    hyperve project delete "project1"
    hyperve storage delete "${storage_pool}"
    hyperve remote remove "test"

    # shellcheck disable=SC2031,2269
    HYPERVE_DIR="${HYPERVE_DIR}"
    kill_hyperve "${HYPERVE_STORAGE_DIR}"
}
