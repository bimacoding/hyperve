#!/bin/sh
set -eu

if [ ! -e "rc.d" ] || [ ! -e "hyperve-agent" ]; then
    echo "This script must be run from within the 9p mount"
    exit 1
fi

# Install the service.
mkdir -p /usr/local/etc/rc.d
mkdir -p /usr/local/libexec
cp rc.d/hyperve-agent /usr/local/etc/rc.d/
cp hyperve-agent-setup /usr/local/libexec/
sysrc hyperve_agent_enable=YES

echo ""
echo "HyperVE agent has been installed, reboot to confirm setup."
echo "To start it now, unmount this filesystem and run: service hyperve-agent start"
