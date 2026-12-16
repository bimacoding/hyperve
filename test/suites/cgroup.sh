test_cgroup() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: External connectivity needed to pull test image"
        export TEST_UNMET_REQUIREMENT="external connectivity needed to pull test image"
        return
    fi

    if ! command -v iperf3 > /dev/null 2>&1; then
        echo "==> SKIP: iperf3 not available"
        export TEST_UNMET_REQUIREMENT="iperf3 not available"
        return
    fi

    if [ ! -d /var/lib/lxcfs/proc ] && [ ! -d /var/lib/hyperve-lxcfs/proc ]; then
        echo "==> SKIP: lxcfs isn't running"
        export TEST_UNMET_REQUIREMENT="lxcfs isn't running"
        return
    fi

    poolName=$(hyperve profile device get default root pool)

    hyperve network create hypervebr0
    hyperve init images:debian/13 c1 -s "${poolName}"
    hyperve config device add c1 eth0 nic network=hypervebr0 name=eth0

    echo "==> Start a container with no limits"
    hyperve start c1

    echo "==> Validate lxcfs is functional"
    hyperve exec c1 -- grep -qF lxcfs /proc/self/mounts

    echo "==> Validate default values"
    [ "$(hyperve exec c1 -- nproc)" = "$(nproc)" ]
    [ "$(hyperve exec c1 -- grep ^MemTotal /proc/meminfo)" = "$(grep ^MemTotal /proc/meminfo)" ]
    if [ -e "/sys/fs/cgroup/memory/memory.memsw.limit_in_bytes" ] || [ -e "/sys/fs/cgroup/system.slice/memory.swap.max" ]; then
        [ "$(hyperve exec c1 -- grep ^SwapTotal /proc/meminfo)" = "$(grep ^SwapTotal /proc/meminfo)" ]
    else
        [ "$(hyperve exec c1 -- grep ^SwapTotal /proc/meminfo)" = "SwapTotal:             0 kB" ]
    fi

    if [ -e "/sys/fs/cgroup/cpu" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.shares)" = "1024" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.weight)" = "100" ]
    fi

    if [ -e "/sys/fs/cgroup/pids" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/pids/pids.max)" = "max" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/pids.max)" = "max" ]
    fi

    if [ -e "/sys/fs/cgroup/memory" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/memory/memory.swappiness)" = "$(cat /sys/fs/cgroup/memory/memory.swappiness)" ]
    fi

    echo "==> Testing CPU limits"
    hyperve config set c1 limits.cpu=2
    [ "$(hyperve exec c1 -- nproc)" = "2" ]

    hyperve config set c1 limits.cpu=200
    [ "$(hyperve exec c1 -- nproc)" = "$(nproc)" ]

    hyperve config set c1 limits.cpu=0,2
    [ "$(hyperve exec c1 -- nproc)" = "2" ]

    hyperve config set c1 limits.cpu=2-2
    [ "$(hyperve exec c1 -- nproc)" = "1" ]

    hyperve config unset c1 limits.cpu
    [ "$(hyperve exec c1 -- nproc)" = "$(nproc)" ]

    hyperve config set c1 limits.cpu.priority 5
    if [ -e "/sys/fs/cgroup/cpu" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.shares)" = "1019" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.weight)" = "95" ]
    fi

    hyperve config unset c1 limits.cpu.priority
    if [ -e "/sys/fs/cgroup/cpu" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.shares)" = "1024" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.weight)" = "100" ]
    fi

    hyperve config set c1 limits.cpu.allowance 10%
    if [ -e "/sys/fs/cgroup/cpu" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.shares)" = "102" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.weight)" = "10" ]
    fi

    hyperve config set c1 limits.cpu.allowance 10ms/100ms
    if [ -e "/sys/fs/cgroup/cpu" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.shares)" = "1024" ]
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.cfs_period_us)" = "100000" ]
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us)" = "10000" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.weight)" = "100" ]
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/cpu.max)" = "10000 100000" ]
    fi
    hyperve config unset c1 limits.cpu.allowance

    echo "==> Testing memory limits"
    hyperve config set c1 limits.memory=2GiB
    [ "$(hyperve exec c1 -- grep ^MemTotal /proc/meminfo)" = "MemTotal:        2097152 kB" ]
    if [ -e "/sys/fs/cgroup/memory/memory.memsw.limit_in_bytes" ] || [ -e "/sys/fs/cgroup/memory.swap.max" ]; then
        [ "$(hyperve exec c1 -- grep ^SwapTotal /proc/meminfo)" = "SwapTotal:       2097152 kB" ]
    else
        [ "$(hyperve exec c1 -- grep ^SwapTotal /proc/meminfo)" = "SwapTotal:             0 kB" ]
    fi

    if [ -e "/sys/fs/cgroup/memory" ]; then
        hyperve config set c1 limits.memory.swap=false
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/memory/memory.swappiness)" = "0" ]
        [ "$(hyperve exec c1 -- grep ^SwapTotal /proc/meminfo)" = "SwapTotal:             0 kB" ]

        hyperve config set c1 limits.memory.swap=true
        hyperve config set c1 limits.memory.swap.priority=5
        # swappiness is 70 - 5 (priority)
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/memory/memory.swappiness)" = "65" ]
    fi

    if [ -e "/sys/fs/cgroup/memory/memory.memsw.limit_in_bytes" ] || [ -e "/sys/fs/cgroup/memory.swap.max" ]; then
        hyperve config set c1 limits.memory 128MiB
        [ "$(hyperve exec c1 -- grep ^MemTotal /proc/meminfo)" = "MemTotal:         131072 kB" ]

        hyperve exec c1 -- mkdir -p /root/dd
        hyperve exec c1 -- mount -t tmpfs tmpfs /root/dd -o size=2G
        hyperve exec c1 -- dd if=/dev/zero of=/root/dd/blob bs=4M count=16
        dmesg -c > /dev/null 2>&1
        # shellcheck disable=SC2251
        ! hyperve exec c1 -- dd if=/dev/zero of=/root/dd/blob bs=4M count=64
        dmesg | grep -q "Memory cgroup out of memory: Killed process"
        dmesg -c > /dev/null 2>&1

        # shellcheck disable=SC2251
        ! hyperve stop c1 --force

        # Wait for post-stop to complete
        sleep 2s

        hyperve config set c1 limits.memory.enforce soft
        hyperve start c1
        hyperve exec c1 -- mkdir -p /root/dd
        hyperve exec c1 -- mount -t tmpfs tmpfs /root/dd -o size=2G
        dmesg -c > /dev/null 2>&1
        hyperve exec c1 -- dd if=/dev/zero of=/root/dd/blob bs=4M count=64
        dmesg | grep -q "Memory cgroup out of memory: Killed process" && false
        dmesg -c > /dev/null 2>&1

        # shellcheck disable=SC2251
        ! hyperve stop c1 --force

        # Wait for post-stop to complete
        sleep 2s

        hyperve config unset c1 limits.memory
        hyperve config unset c1 limits.memory.enforce
        hyperve start c1
    fi

    echo "==> Testing process limits"
    hyperve config set c1 limits.processes=2000
    if [ -e "/sys/fs/cgroup/pids" ]; then
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/pids/pids.max)" = "2000" ]
    else
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/pids.max)" = "2000" ]
    fi

    echo "==> Testing network limits"
    hyperve restart c1 --force
    sleep 10s
    IP=$(hyperve network get hypervebr0 ipv4.address | cut -d/ -f1)
    hyperve exec c1 -- apt-get install --no-install-recommends --yes iperf3

    iperf3 -s -D
    hyperve exec c1 -- iperf3 -c "${IP}" -J > "${TEST_DIR}/iperf.json"
    E1=$(($(jq .end.sum_sent.bits_per_second < "${TEST_DIR}/iperf.json" | cut -d. -f1) / 1024 / 1024))
    hyperve exec c1 -- iperf3 -R -c "${IP}" -J > "${TEST_DIR}/iperf.json"
    I1=$(($(jq .end.sum_sent.bits_per_second < "${TEST_DIR}/iperf.json" | cut -d. -f1) / 1024 / 1024))
    echo "Throughput before limits: ${E1}Mbps / ${I1}Mbps"

    hyperve config device set c1 eth0 limits.egress=50Mbit limits.ingress=200Mbit
    hyperve exec c1 -- iperf3 -c "${IP}" -J > "${TEST_DIR}/iperf.json"
    E2=$(($(jq .end.sum_sent.bits_per_second < "${TEST_DIR}/iperf.json" | cut -d. -f1) / 1024 / 1024))
    hyperve exec c1 -- iperf3 -R -c "${IP}" -J > "${TEST_DIR}/iperf.json"
    I2=$(($(jq .end.sum_sent.bits_per_second < "${TEST_DIR}/iperf.json" | cut -d. -f1) / 1024 / 1024))
    echo "Throughput after limits: ${E2}Mbps / ${I2}Mbps"
    [ "${E2}" -lt "50" ]
    [ "${I2}" -lt "200" ]

    pkill -9 iperf3
    hyperve config device set c1 eth0 limits.egress= limits.ingress=

    echo "==> Testing disk limits"
    if [ -e /sys/fs/cgroup/init.scope/io.weight ]; then
        hyperve config set c1 limits.disk.priority=5
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/io.weight)" = "default 500" ]
    elif [ -e /sys/fs/cgroup/blkio/blkio.weight ]; then
        hyperve config set c1 limits.disk.priority=5
        [ "$(hyperve exec c1 -- cat /sys/fs/cgroup/blkio/blkio.weight)" = "500" ]
    fi

    hyperve config device set c1 root limits.read=10iops limits.write=20iops
    if [ -e /sys/fs/cgroup/init.scope/io.max ]; then
        hyperve exec c1 -- grep -q "riops=10 wiops=20" /sys/fs/cgroup/io.max
    else
        hyperve exec c1 -- grep -q "10$" /sys/fs/cgroup/blkio/blkio.throttle.read_iops_device
        hyperve exec c1 -- grep -q "20$" /sys/fs/cgroup/blkio/blkio.throttle.write_iops_device
    fi

    hyperve config device set c1 root limits.read=10MB limits.write=20MB
    if [ -e /sys/fs/cgroup/init.scope/io.max ]; then
        hyperve exec c1 -- grep -q "rbps=10000000 wbps=20000000" /sys/fs/cgroup/io.max
    else
        hyperve exec c1 -- grep -q "10000000$" /sys/fs/cgroup/blkio/blkio.throttle.read_bps_device
        hyperve exec c1 -- grep -q "20000000$" /sys/fs/cgroup/blkio/blkio.throttle.write_bps_device
    fi

    hyperve config device set c1 root limits.read= limits.write=

    echo "==> Testing disk limits at startup with multiple disks"
    hyperve stop -f c1
    hyperve storage volume create "${poolName}" c1-vol
    hyperve config device add c1 vol1 disk pool="${poolName}" source=c1-vol path=/mnt/vol1 limits.read=10MB limits.write=20MB
    hyperve config device add c1 vol2 disk pool="${poolName}" source=c1-vol path=/mnt/vol2
    hyperve start c1
    if [ -e /sys/fs/cgroup/init.scope/io.max ]; then
        hyperve exec c1 -- grep -q "rbps=10000000 wbps=20000000" /sys/fs/cgroup/io.max
    else
        hyperve exec c1 -- grep -q "10000000$" /sys/fs/cgroup/blkio/blkio.throttle.read_bps_device
        hyperve exec c1 -- grep -q "20000000$" /sys/fs/cgroup/blkio/blkio.throttle.write_bps_device
    fi

    echo "==> Testing the freezer"
    hyperve pause c1
    ! hyperve exec c1 bash || false
    hyperve start c1

    hyperve delete -f c1
    hyperve storage volume delete "${poolName}" c1-vol
    hyperve network delete hypervebr0
}
