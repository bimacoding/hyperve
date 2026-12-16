test_kernel_limits() {
    echo "==> API extension kernel_limits"

    ensure_import_testimage
    hyperve init testimage limits
    # Set it to a limit < 65536 because older systemd's do not have my nofile
    # limit patch.
    hyperve config set limits limits.kernel.nofile 3000
    hyperve start limits
    pid="$(hyperve info limits | awk '/^PID/ {print $2}')"
    soft="$(awk '/^Max open files/ {print $4}' /proc/"${pid}"/limits)"
    hard="$(awk '/^Max open files/ {print $5}' /proc/"${pid}"/limits)"

    hyperve delete --force limits

    [ "${soft}" = "3000" ] && [ "${hard}" = "3000" ]
}
