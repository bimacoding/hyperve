test_container_syscall_interception() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    if [ "$(awk '/^Seccomp:/ {print $2}' "/proc/self/status")" -eq "0" ]; then
        echo "==> SKIP: syscall interception (seccomp filtering is externally enabled)"
        return
    fi

    (
        cd syscall/sysinfo || return
        # Use -buildvcs=false here to prevent git complaining about untrusted directory when tests are run as root.
        go build -v -buildvcs=false ./...
    )

    hyperve init testimage c1
    hyperve config set c1 limits.memory=123MiB
    hyperve start c1
    hyperve file push syscall/sysinfo/sysinfo c1/root/sysinfo
    hyperve exec c1 -- /root/sysinfo
    ! hyperve exec c1 -- /root/sysinfo | grep "Totalram:128974848 " || false
    hyperve stop -f c1
    hyperve config set c1 security.syscalls.intercept.sysinfo=true
    hyperve start c1
    hyperve exec c1 -- /root/sysinfo
    hyperve exec c1 -- /root/sysinfo | grep "Totalram:128974848 "
    hyperve delete -f c1
}
