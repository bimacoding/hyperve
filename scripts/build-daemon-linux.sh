#!/usr/bin/env bash
# Build HyperVE daemon (hyperved) and client on Linux.
# Uses bimacoding forks for cowsql/raft/LXC when building from this tree.
set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]]; then
	echo "This script must run on Linux (found $(uname -s))." >&2
	exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

export GOPATH="${GOPATH:-$(go env GOPATH)}"
export PATH="${PATH}:${GOPATH}/bin"

echo "==> Installing build packages (Debian/Ubuntu apt, if available)"
if command -v apt-get >/dev/null 2>&1; then
	sudo apt-get update
	sudo DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
		build-essential autoconf automake libtool pkg-config git make \
		libacl1-dev libcap-dev liblxc-dev libsqlite3-dev libudev-dev \
		liblz4-dev libuv1-dev tcl libseccomp-dev libapparmor-dev \
		meson ninja-build python3-pip \
		dnsmasq-base rsync squashfs-tools xz-utils attr acl \
		qemu-system-x86 qemu-utils genisoimage
fi

echo "==> Building LXC from bimacoding/lxc (optional override: SKIP_LXC=1)"
if [[ "${SKIP_LXC:-0}" != "1" ]]; then
	LXC_SRC="${LXC_SRC:-${GOPATH}/deps/lxc}"
	if [[ ! -d "${LXC_SRC}/.git" ]]; then
		git clone --depth=1 https://github.com/bimacoding/lxc.git "${LXC_SRC}"
	fi
	(
		cd "${LXC_SRC}"
		meson setup build --prefix=/usr \
			-Dexamples=false -Dman=false -Dtests=false \
			-Dmemfd-rexec=false -Dapparmor=true -Dseccomp=true \
			-Dselinux=false -Dcapabilities=true -Dio-uring-event-loop=false
		meson compile -C build
		sudo meson install -C build
		sudo ldconfig
	)
fi

echo "==> make deps (cowsql + raft from bimacoding forks)"
make deps

RAFT_PATH="${GOPATH}/deps/raft"
COWSQL_PATH="${GOPATH}/deps/cowsql"
if [[ -d "${ROOT}/vendor/raft" ]]; then
	RAFT_PATH="${ROOT}/vendor/raft"
	COWSQL_PATH="${ROOT}/vendor/cowsql"
fi

export CGO_CFLAGS="-I${RAFT_PATH}/include/ -I${COWSQL_PATH}/include/ ${CGO_CFLAGS:-}"
export CGO_LDFLAGS="-L${RAFT_PATH}/.libs -L${COWSQL_PATH}/.libs/ ${CGO_LDFLAGS:-}"
export LD_LIBRARY_PATH="${RAFT_PATH}/.libs/:${COWSQL_PATH}/.libs/:${LD_LIBRARY_PATH:-}"
export CGO_LDFLAGS_ALLOW="(-Wl,-wrap,pthread_create)|(-Wl,-z,now)"

echo "==> make (hyperved + hyperve + helpers)"
make

echo
echo "Build complete."
echo "Binaries: ${GOPATH}/bin/hyperved  ${GOPATH}/bin/hyperve"
echo
echo "Add to your shell profile:"
cat <<EOF
export PATH="\${PATH}:\$(go env GOPATH)/bin"
export LD_LIBRARY_PATH="${RAFT_PATH}/.libs/:${COWSQL_PATH}/.libs/:\${LD_LIBRARY_PATH}"
export CGO_CFLAGS="${CGO_CFLAGS}"
export CGO_LDFLAGS="${CGO_LDFLAGS}"
export CGO_LDFLAGS_ALLOW="${CGO_LDFLAGS_ALLOW}"
EOF
echo
echo "Start daemon (example):"
echo "  sudo -E PATH=\${PATH} LD_LIBRARY_PATH=\${LD_LIBRARY_PATH} \$(go env GOPATH)/bin/hyperved --group sudo"
