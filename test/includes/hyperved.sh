# HyperVE-related test helpers.

spawn_hyperve() {
    set +x
    # HYPERVE_DIR is local here because since $(inc) is actually a function, it
    # overwrites the environment and we would lose HYPERVE_DIR's value otherwise.

    # shellcheck disable=2039,3043
    local HYPERVE_DIR hypervedir hyperve_backend

    hypervedir=${1}
    shift

    storage=${1}
    shift

    # shellcheck disable=SC2153
    if [ "$HYPERVE_BACKEND" = "random" ]; then
        hyperve_backend="$(random_storage_backend)"
    else
        hyperve_backend="$HYPERVE_BACKEND"
    fi

    if [ "${HYPERVE_BACKEND}" = "ceph" ] && [ -z "${HYPERVE_CEPH_CLUSTER:-}" ]; then
        echo "A cluster name must be specified when using the CEPH driver." >&2
        exit 1
    elif [ "${HYPERVE_BACKEND}" = "linstor" ] && [ -z "${HYPERVE_LINSTOR_CLUSTER:-}" ]; then
        echo "A cluster name must be specified when using the LINSTOR driver." >&2
        exit 1
    fi

    # setup storage
    "$hyperve_backend"_setup "${hypervedir}"
    echo "$hyperve_backend" > "${hypervedir}/hyperve.backend"

    echo "==> Spawning hyperved in ${hypervedir}"
    # shellcheck disable=SC2086

    if [ "${HYPERVE_NETNS}" = "" ]; then
        HYPERVE_DIR="${hypervedir}" hyperved --logfile "${hypervedir}/hyperve.log" "${DEBUG-}" "$@" 2>&1 &
    else
        # shellcheck disable=SC2153
        pid="$(cat "${TEST_DIR}/ns/${HYPERVE_NETNS}/PID")"
        HYPERVE_DIR="${hypervedir}" nsenter -n -m -t "${pid}" hyperved --logfile "${hypervedir}/hyperve.log" "${DEBUG-}" "$@" 2>&1 &
    fi
    HYPERVE_PID=$!
    echo "${HYPERVE_PID}" > "${hypervedir}/hyperve.pid"
    # shellcheck disable=SC2153
    echo "${hypervedir}" >> "${TEST_DIR}/daemons"
    echo "==> Spawned HyperVE (PID is ${HYPERVE_PID})"

    echo "==> Confirming hyperved is responsive (PID is ${HYPERVE_PID})"
    HYPERVE_DIR="${hypervedir}" hyperve admin waitready --timeout=300 || (
        echo "Killing PID ${HYPERVE_PID}"
        kill -9 "${HYPERVE_PID}"
        false
    )

    if [ "${HYPERVE_NETNS}" = "" ]; then
        echo "==> Binding to network"
        for _ in $(seq 10); do
            addr="127.0.0.1:$(local_tcp_port)"
            HYPERVE_DIR="${hypervedir}" hyperve config set core.https_address "${addr}" || continue
            echo "${addr}" > "${hypervedir}/hyperve.addr"
            echo "==> Bound to ${addr}"
            break
        done
    fi

    if [ -n "${DEBUG:-}" ]; then
        set -x
    fi

    if [ "${HYPERVE_NETNS}" = "" ]; then
        echo "==> Setting up networking"
        HYPERVE_DIR="${hypervedir}" hyperve profile device add default eth0 nic nictype=p2p name=eth0
    fi

    if [ "${storage}" = true ]; then
        echo "==> Configuring storage backend"
        "$hyperve_backend"_configure "${hypervedir}"
    fi
}

respawn_hyperve() {
    set +x
    # HYPERVE_DIR is local here because since $(inc) is actually a function, it
    # overwrites the environment and we would lose HYPERVE_DIR's value otherwise.

    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    hypervedir=${1}
    shift

    wait=${1}
    shift

    echo "==> Spawning hyperved in ${hypervedir}"
    # shellcheck disable=SC2086
    if [ "${HYPERVE_NETNS}" = "" ]; then
        HYPERVE_DIR="${hypervedir}" hyperved --logfile "${hypervedir}/hyperve.log" "${DEBUG-}" "$@" 2>&1 &
    else
        pid="$(cat "${TEST_DIR}/ns/${HYPERVE_NETNS}/PID")"
        HYPERVE_DIR="${hypervedir}" nsenter -n -m -t "${pid}" hyperved --logfile "${hypervedir}/hyperve.log" "${DEBUG-}" "$@" 2>&1 &
    fi
    HYPERVE_PID=$!
    echo "${HYPERVE_PID}" > "${hypervedir}/hyperve.pid"
    echo "==> Spawned HyperVE (PID is ${HYPERVE_PID})"

    if [ "${wait}" = true ]; then
        echo "==> Confirming hyperved is responsive (PID is ${HYPERVE_PID})"
        HYPERVE_DIR="${hypervedir}" hyperve admin waitready --timeout=300 || (
            echo "Killing PID ${HYPERVE_PID}"
            kill -9 "${HYPERVE_PID}"
            false
        )
    fi

    if [ -n "${DEBUG:-}" ]; then
        set -x
    fi
}

kill_hyperve() {
    # HYPERVE_DIR is local here because since $(inc) is actually a function, it
    # overwrites the environment and we would lose HYPERVE_DIR's value otherwise.

    # shellcheck disable=2039,3043
    local HYPERVE_DIR daemon_dir daemon_pid check_leftovers hyperve_backend

    daemon_dir=${1}
    HYPERVE_DIR=${daemon_dir}

    # Check if already killed
    if [ ! -f "${daemon_dir}/hyperve.pid" ]; then
        return
    fi

    daemon_pid=$(cat "${daemon_dir}/hyperve.pid")
    check_leftovers="false"
    hyperve_backend=$(storage_backend "$daemon_dir")
    echo "==> Killing HyperVE at ${daemon_dir} (${daemon_pid})"

    if [ -e "${daemon_dir}/unix.socket" ]; then
        # Delete all containers
        echo "==> Deleting all containers"
        for container in $(timeout -k 2 2 hyperve list --force-local --format csv --columns n); do
            timeout -k 20 20 hyperve delete "${container}" --force-local -f || true
        done

        # Delete all images
        echo "==> Deleting all images"
        for image in $(timeout -k 2 2 hyperve image list --force-local --format csv --columns f); do
            timeout -k 20 20 hyperve image delete "${image}" --force-local || true
        done

        # Delete all profiles
        echo "==> Deleting all profiles"
        for profile in $(timeout -k 2 2 hyperve profile list --force-local --format csv | cut -d, -f1); do
            timeout -k 30 30 hyperve profile delete "${profile}" --force-local || true
        done

        # Delete all networks
        echo "==> Deleting all managed networks"
        for network in $(timeout -k 2 2 hyperve network list --force-local --format csv | awk -F, '{if ($3 == "YES") {print $1}}'); do
            timeout -k 10 10 hyperve network delete "${network}" --force-local || true
        done

        # Clear config of the default profile since the profile itself cannot
        # be deleted.
        echo "==> Clearing config of default profile"
        printf 'config: {}\ndevices: {}' | timeout -k 5 5 hyperve profile edit default

        echo "==> Deleting all storage pools"
        for storage_pool in $(hyperve query "/1.0/storage-pools?recursion=1" | jq .[].name -r); do
            # Delete the storage volumes.
            for volume in $(hyperve query "/1.0/storage-pools/${storage_pool}/volumes/custom?recursion=1" | jq .[].name -r); do
                echo "==> Deleting storage volume ${volume} on ${storage_pool}"
                timeout -k 20 20 hyperve storage volume delete "${storage_pool}" "${volume}" --force-local || true
            done

            # Delete the storage buckets.
            for bucket in $(hyperve query "/1.0/storage-pools/${storage_pool}/buckets?recursion=1" | jq .[].name -r); do
                echo "==> Deleting storage bucket ${bucket} on ${storage_pool}"
                timeout -k 20 20 hyperve storage bucket delete "${storage_pool}" "${bucket}" --force-local || true
            done

            ## Delete the storage pool.
            timeout -k 20 20 hyperve storage delete "${storage_pool}" --force-local || true
        done

        echo "==> Checking for locked DB tables"
        for table in $(echo .tables | sqlite3 "${daemon_dir}/local.db"); do
            echo "SELECT * FROM ${table};" | sqlite3 "${daemon_dir}/local.db" > /dev/null
        done

        # Kill the daemon
        timeout -k 30 30 hyperve admin shutdown || kill -9 "${daemon_pid}" 2> /dev/null || true

        sleep 2

        # Cleanup shmounts (needed due to the forceful kill)
        find "${daemon_dir}" -name shmounts -exec "umount" "-l" "{}" \; > /dev/null 2>&1 || true
        find "${daemon_dir}" -name dev_hyperve -exec "umount" "-l" "{}" \; > /dev/null 2>&1 || true

        check_leftovers="true"
    fi

    if [ -n "${HYPERVE_LOGS:-}" ]; then
        echo "==> Copying the logs"
        mkdir -p "${HYPERVE_LOGS}/${daemon_pid}"
        cp -R "${daemon_dir}/logs/" "${HYPERVE_LOGS}/${daemon_pid}/"
        cp "${daemon_dir}/hyperve.log" "${HYPERVE_LOGS}/${daemon_pid}/"
    fi

    if [ "${check_leftovers}" = "true" ]; then
        echo "==> Checking for leftover files"
        rm -f "${daemon_dir}/containers/lxc-monitord.log"

        # Support AppArmor policy cache directory
        if apparmor_parser --help | grep -q -- '--print-cache.dir'; then
            apparmor_cache_dir="$(apparmor_parser -L "${daemon_dir}"/security/apparmor/cache --print-cache-dir)"
        else
            apparmor_cache_dir="${daemon_dir}/security/apparmor/cache"
        fi
        rm -f "${apparmor_cache_dir}/.features"
        check_empty "${daemon_dir}/containers/"
        check_empty "${daemon_dir}/devices/"
        check_empty "${daemon_dir}/images/"
        # FIXME: Once container logging rework is done, uncomment
        # check_empty "${daemon_dir}/logs/"
        check_empty "${apparmor_cache_dir}"
        check_empty "${daemon_dir}/security/apparmor/profiles/"
        check_empty "${daemon_dir}/security/seccomp/"
        check_empty "${daemon_dir}/shmounts/"
        check_empty "${daemon_dir}/containers-snapshots/"

        echo "==> Checking for leftover DB entries"
        check_empty_table "${daemon_dir}/database/global/db.bin" "instances"
        check_empty_table "${daemon_dir}/database/global/db.bin" "instances_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "instances_devices"
        check_empty_table "${daemon_dir}/database/global/db.bin" "instances_devices_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "instances_profiles"
        check_empty_table "${daemon_dir}/database/global/db.bin" "images"
        check_empty_table "${daemon_dir}/database/global/db.bin" "images_aliases"
        check_empty_table "${daemon_dir}/database/global/db.bin" "images_properties"
        check_empty_table "${daemon_dir}/database/global/db.bin" "images_source"
        check_empty_table "${daemon_dir}/database/global/db.bin" "images_nodes"
        check_empty_table "${daemon_dir}/database/global/db.bin" "networks"
        check_empty_table "${daemon_dir}/database/global/db.bin" "networks_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "profiles"
        check_empty_table "${daemon_dir}/database/global/db.bin" "profiles_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "profiles_devices"
        check_empty_table "${daemon_dir}/database/global/db.bin" "profiles_devices_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "storage_pools"
        check_empty_table "${daemon_dir}/database/global/db.bin" "storage_pools_nodes"
        check_empty_table "${daemon_dir}/database/global/db.bin" "storage_pools_config"
        check_empty_table "${daemon_dir}/database/global/db.bin" "storage_volumes"
        check_empty_table "${daemon_dir}/database/global/db.bin" "storage_volumes_config"
    fi

    # teardown storage
    "$hyperve_backend"_teardown "${daemon_dir}"

    # Wipe the daemon directory
    wipe "${daemon_dir}"

    # Remove the daemon from the list
    sed "\\|^${daemon_dir}|d" -i "${TEST_DIR}/daemons"
}

shutdown_hyperve() {
    # HYPERVE_DIR is local here because since $(inc) is actually a function, it
    # overwrites the environment and we would lose HYPERVE_DIR's value otherwise.

    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    daemon_dir=${1}
    # shellcheck disable=2034
    HYPERVE_DIR=${daemon_dir}
    daemon_pid=$(cat "${daemon_dir}/hyperve.pid")
    echo "==> Shutting down HyperVE at ${daemon_dir} (${daemon_pid})"

    # Shutting down the daemon
    hyperve admin shutdown || kill -9 "${daemon_pid}" 2> /dev/null || true

    # Wait for any cleanup activity that might be happening right
    # after the websocket is closed.
    sleep 0.5
}

wait_for() {
    # shellcheck disable=SC2039,3043
    local addr op

    addr=${1}
    shift
    op=$("$@" | jq -r .operation)
    my_curl "https://${addr}${op}/wait"
}

wipe() {
    if command -v btrfs > /dev/null 2>&1; then
        rm -Rf "${1}" 2> /dev/null || true
        if [ -d "${1}" ]; then
            find "${1}" | tac | xargs btrfs subvolume delete > /dev/null 2>&1 || true
        fi
    fi

    # shellcheck disable=SC2039,3043
    local pid
    # shellcheck disable=SC2009
    ps aux | grep lxc-monitord | grep "${1}" | awk '{print $2}' | while read -r pid; do
        kill -9 "${pid}" || true
    done

    if mountpoint -q "${1}"; then
        umount -l "${1}"
    fi

    rm -Rf "${1}"
}

# Kill and cleanup HyperVE instances and related resources
cleanup_hyperve() {
    # shellcheck disable=SC2039,3043
    local test_dir daemon_dir
    test_dir="$1"

    # Kill all HyperVE instances
    while read -r daemon_dir; do
        kill_hyperve "${daemon_dir}"
    done < "${test_dir}/daemons"

    # Cleanup leftover networks
    # shellcheck disable=SC2009
    ps aux | grep "interface=inct$$ " | grep -v grep | awk '{print $2}' | while read -r line; do
        kill -9 "${line}"
    done
    if [ -e "/sys/class/net/inct$$" ]; then
        ip link del inct$$
    fi

    # Cleanup clustering networking, if any
    teardown_clustering_netns
    teardown_clustering_bridge

    # Wipe the test environment
    wipe "$test_dir"

    umount_loops "$test_dir"
}
