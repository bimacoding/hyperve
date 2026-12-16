#!/bin/sh
if [ ! -e "systemd" ] || [ ! -e "hyperve-agent" ]; then
    echo "This script must be run from within the 9p mount"
    exit 1
fi

# Find target path.
TARGET=""
for alternative in /usr/lib /lib /etc; do
    [ -w "${alternative}/systemd" ] || continue
    [ -w "${alternative}/udev" ] || continue

    TARGET="${alternative}"
    break
done

if [ "${TARGET}" = "" ]; then
    echo "This script only works on systemd systems"
    exit 1
fi

echo "Installing agent into ${TARGET}"

# Install the units.
cp udev/99-hyperve-agent.rules "${TARGET}/udev/rules.d/"
cp systemd/hyperve-agent.service "${TARGET}/systemd/system/"
cp systemd/hyperve-agent-setup "${TARGET}/systemd/"

# Replacing the variables.
sed -i "s#TARGET#${TARGET}#g" "${TARGET}/udev/rules.d/99-hyperve-agent.rules"
sed -i "s#TARGET#${TARGET}#g" "${TARGET}/systemd/system/hyperve-agent.service"
sed -i "s#TARGET#${TARGET}#g" "${TARGET}/systemd/hyperve-agent-setup"

# Make sure systemd is aware of them.
systemctl daemon-reload

# SELinux handling.
if getenforce >/dev/null 2>&1 && type semanage >/dev/null 2>&1; then
    # Run semanage for both /var/run and /run due to different distro policies
    for run_path in /var/run /run; do
        semanage fcontext -a -t bin_t "${run_path}/hyperve_agent/hyperve-agent" >/dev/null 2>&1
    done
fi

echo ""
echo "HyperVE agent has been installed, reboot to confirm setup."
echo "To start it now, unmount this filesystem and run: systemctl start hyperve-agent"
