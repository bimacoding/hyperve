test_storage_buckets_drivers() {
    poolDriverList="dir btrfs lvm lvm-thin zfs"

    hyperve project create test-buckets -c features.images=false
    hyperve project switch test-buckets

    buckets_addr="127.0.0.1:$(local_tcp_port)"
    hyperve config set core.storage_buckets_address "${buckets_addr}"

    poolName="bucketpool$$"

    for poolDriver in ${poolDriverList}; do
        if ! storage_backend_available "${poolDriver%-thin}"; then
            echo "==> Skipping driver ${poolDriver} (not available)"
            continue
        fi

        echo "==> Create storage pool using driver ${poolDriver}"
        if [ "${poolDriver}" = "dir" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" volume.size=5GB
        elif [ "${poolDriver}" = "lvm" ]; then
            hyperve storage create "${poolName}" "${poolDriver}" size=40GiB lvm.use_thinpool=false volume.size=5GB
        elif [ "${poolDriver}" = "lvm-thin" ]; then
            hyperve storage create "${poolName}" lvm size=20GiB volume.size=5GB
        else
            hyperve storage create "${poolName}" "${poolDriver}" size=20GB volume.size=5GB
        fi

        hyperve storage show "${poolName}"

        echo "==> Creating buckets"
        hyperve storage bucket create "${poolName}" bucket1

        echo "==> Deleting buckets and storage pool"
        hyperve storage bucket delete "${poolName}" bucket1
        hyperve storage rm "${poolName}"
    done

    hyperve config unset core.storage_buckets_address

    hyperve project switch default
    hyperve project delete test-buckets
}
