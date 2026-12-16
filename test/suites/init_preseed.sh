test_init_preseed() {
    # - hyperve admin init --preseed
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    HYPERVE_INIT_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_INIT_DIR}"
    spawn_hyperve "${HYPERVE_INIT_DIR}" false

    (
        set -e
        # shellcheck disable=SC2034
        HYPERVE_DIR=${HYPERVE_INIT_DIR}

        storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")-data"
        storage_volume="${storage_pool}-volume"
        # In case we're running against the ZFS backend, let's test
        # creating a zfs storage pool, otherwise just use dir.
        if [ "$hyperve_backend" = "zfs" ]; then
            configure_loop_device loop_file_4 loop_device_4
            # shellcheck disable=SC2154
            zpool create -f -m none -O compression=on "hypervetest-$(basename "${HYPERVE_DIR}")-preseed-pool" "${loop_device_4}"
            driver="zfs"
            source="hypervetest-$(basename "${HYPERVE_DIR}")-preseed-pool"
        elif [ "$hyperve_backend" = "ceph" ]; then
            driver="ceph"
            source=""
        else
            driver="dir"
            source=""
        fi

        cat << EOF | hyperve admin init --preseed
config:
  core.https_address: 127.0.0.1:9999
  images.auto_update_interval: 15
storage_pools:
- name: ${storage_pool}
  driver: $driver
  config:
    source: $source
storage_volumes:
- name: ${storage_volume}
  pool: ${storage_pool}
networks:
- name: inct$$
  type: bridge
  config:
    ipv4.address: none
    ipv6.address: none
profiles:
- name: default
  devices:
    root:
      path: /
      pool: ${storage_pool}
      type: disk
- name: test-profile
  description: "Test profile"
  config:
    limits.memory: 2GiB
  devices:
    test0:
      name: test0
      nictype: bridged
      parent: inct$$
      type: nic
EOF

        hyperve info | grep -q 'core.https_address: 127.0.0.1:9999'
        hyperve info | grep -q 'images.auto_update_interval: "15"'
        hyperve network list | grep -q "inct$$"
        hyperve storage list | grep -q "${storage_pool}"
        hyperve storage show "${storage_pool}" | grep -q "$source"
        hyperve storage volume list "${storage_pool}" | grep -q "${storage_volume}"
        hyperve profile list | grep -q "test-profile"
        hyperve profile show default | grep -q "pool: ${storage_pool}"
        hyperve profile show test-profile | grep -q "limits.memory: 2GiB"
        hyperve profile show test-profile | grep -q "nictype: bridged"
        hyperve profile show test-profile | grep -q "parent: inct$$"
        printf 'config: {}\ndevices: {}' | hyperve profile edit default
        hyperve profile delete test-profile
        hyperve network delete inct$$
        hyperve storage volume delete "${storage_pool}" "${storage_volume}"
        hyperve storage delete "${storage_pool}"

        if [ "$hyperve_backend" = "zfs" ]; then
            # shellcheck disable=SC2154
            deconfigure_loop_device "${loop_file_4}" "${loop_device_4}"
        fi
    )
    kill_hyperve "${HYPERVE_INIT_DIR}"
}
