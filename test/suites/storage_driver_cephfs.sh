test_storage_driver_cephfs() {
    # shellcheck disable=2039,3043
    local hyperve_backend usage

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" != "ceph" ] || [ -z "${HYPERVE_CEPH_CEPHFS:-}" ]; then
        return
    fi

    # Simple create/delete attempt
    hyperve storage create cephfs cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")"
    hyperve storage delete cephfs

    # Test invalid key combinations for auto-creation of cephfs entities.
    ! hyperve storage create cephfs cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")" cephfs.osd_pg_num=32 || true
    ! hyperve storage create cephfs cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")" cephfs.meta_pool=xyz || true
    ! hyperve storage create cephfs cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")" cephfs.data_pool=xyz || true
    ! hyperve storage create cephfs cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")" cephfs.create_missing=true cephfs.data_pool=xyz_data cephfs.meta_pool=xyz_meta || true

    # Test cephfs storage volumes.
    for fs in "cephfs" "cephfs2"; do
        if [ "${fs}" = "cephfs" ]; then
            # Create one cephfs with pre-existing OSDs.
            hyperve storage create "${fs}" cephfs source="${HYPERVE_CEPH_CEPHFS}/$(basename "${HYPERVE_DIR}")"
        else
            # Create one cephfs by creating the OSDs and the cephfs itself.
            hyperve storage create "${fs}" cephfs source=cephfs2 cephfs.create_missing=true cephfs.data_pool=xyz_data cephfs.meta_pool=xyz_meta
        fi

        # Confirm got cleaned up properly
        hyperve storage info "${fs}"

        # Creation, rename and deletion
        hyperve storage volume create "${fs}" vol1
        hyperve storage volume set "${fs}" vol1 size 100MiB
        hyperve storage volume rename "${fs}" vol1 vol2
        hyperve storage volume copy "${fs}"/vol2 "${fs}"/vol1
        hyperve storage volume delete "${fs}" vol1
        hyperve storage volume delete "${fs}" vol2

        # Usage reports written data
        hyperve storage volume create "${fs}" vol1 size=100MiB
        [ "$(hyperve query "/1.0/storage-pools/${fs}/volumes/custom/vol1/state" | jq '.usage.used // 0')" = "0" ]
        dd if=/dev/zero of="${HYPERVE_DIR}/storage-pools/${fs}/custom/default_vol1/data" bs=1M count=10 conv=fsync

        # CephFS usage report is async
        usage=0
        for _ in $(seq 1 30); do
            usage=$(hyperve query "/1.0/storage-pools/${fs}/volumes/custom/vol1/state" | jq '.usage.used // 0')
            [ "${usage}" -ge 10485760 ] && break
            sleep 1
        done

        [ "${usage}" -ge 10485760 ]
        [ "${usage}" -lt 104857600 ]
        hyperve storage volume delete "${fs}" vol1

        # Snapshots
        hyperve storage volume create "${fs}" vol1
        hyperve storage volume snapshot create "${fs}" vol1
        hyperve storage volume snapshot create "${fs}" vol1
        hyperve storage volume snapshot create "${fs}" vol1 blah1
        hyperve storage volume snapshot rename "${fs}" vol1 blah1 blah2
        hyperve storage volume snapshot create "${fs}" vol1 blah1
        hyperve storage volume snapshot delete "${fs}" vol1 snap0
        hyperve storage volume snapshot delete "${fs}" vol1 snap1
        hyperve storage volume snapshot restore "${fs}" vol1 blah1
        hyperve storage volume copy "${fs}"/vol1 "${fs}"/vol2 --volume-only
        hyperve storage volume copy "${fs}"/vol1 "${fs}"/vol3 --volume-only
        hyperve storage volume delete "${fs}" vol1
        hyperve storage volume delete "${fs}" vol2
        hyperve storage volume delete "${fs}" vol3

        # Export and import, the export reads from a temporary snapshot.
        hyperve storage volume create "${fs}" vol1
        hyperve storage volume snapshot create "${fs}" vol1 snap0
        hyperve storage volume export "${fs}" vol1 "${HYPERVE_DIR}/vol1.tar.gz"
        hyperve storage volume import "${fs}" "${HYPERVE_DIR}/vol1.tar.gz" vol2
        hyperve storage volume snapshot list "${fs}" vol2 -f csv -c n | grep -xF snap0
        hyperve storage volume delete "${fs}" vol1
        hyperve storage volume delete "${fs}" vol2
        rm "${HYPERVE_DIR}/vol1.tar.gz"

        # Cleanup
        hyperve storage delete "${fs}"

        # Remove the filesystem so we can create a new one.
        ceph fs fail "${fs}"
        ceph fs rm "${fs}" --yes-i-really-mean-it
    done

    # Recreate the fs for other tests.
    ceph fs new cephfs cephfs_meta cephfs_data --force
}
