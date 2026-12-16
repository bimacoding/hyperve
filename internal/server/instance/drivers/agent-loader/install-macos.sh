#!/bin/sh

set -eu

if [ ! -e "launchd" ] || [ ! -e "hyperve-agent" ]; then
    echo "This script must be run from within the 9p mount"
    exit 1
fi

AGENT=org.linuxcontainers.hyperve.macos-agent

echo "Installing agent"

# Uninstall the previous daemon.
if launchctl print "system/$AGENT" >/dev/null 2>&1; then
    launchctl bootout system "/Library/LaunchDaemons/$AGENT.plist" || true
fi

# Install the daemon.
cp "launchd/$AGENT.plist" /Library/LaunchDaemons/
chown root:wheel "/Library/LaunchDaemons/$AGENT.plist"
mkdir -p /usr/local/bin
cp hyperve-agent-setup /usr/local/bin/
chown root:wheel /usr/local/bin/hyperve-agent-setup

# Bootstrap it.
launchctl bootstrap system "/Library/LaunchDaemons/$AGENT.plist"

# Enable it.
launchctl enable "system/$AGENT"

echo ""
echo "HyperVE agent has been installed, reboot to confirm setup."
echo "To start it now, run: sudo launchctl kickstart -k system/$AGENT"
echo "Don't forget to allow full disk access to sh."
