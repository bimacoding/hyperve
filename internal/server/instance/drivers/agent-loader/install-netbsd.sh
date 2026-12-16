#!/bin/sh
set -eu

if [ ! -e "rc.d" ] || [ ! -e "hyperve-agent" ]; then
    echo "This script must be run from within the 9p mount"
    exit 1
fi

# Install the service.
mkdir -p /etc/rc.d
mkdir -p /usr/libexec
cp rc.d/hyperve-agent /etc/rc.d/
cp hyperve-agent-setup /usr/libexec/
sed -iE "/^hyperve_agent[=\[:space:]]/d" /etc/rc.conf
echo hyperve_agent=YES >> /etc/rc.conf

echo ""
echo "HyperVE agent has been installed, reboot to confirm setup."
echo "To start it now, unmount this filesystem and run: service hyperve-agent start"
