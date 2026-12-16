(installing)=
# How to install HyperVE

The easiest way to install HyperVE is to {ref}`install one of the available packages <installing-from-package>`, but you can also {ref}`install HyperVE from the sources <installing_from_source>`.

After installing HyperVE, make sure you have an `hyperve-admin` group on your system.
Users in this group can interact with HyperVE.
See {ref}`installing-manage-access` for instructions.

## Choose your release

% Include content from [support.md](support.md)
```{include} support.md
    :start-after: <!-- Include start release -->
    :end-before: <!-- Include end release -->
```

LTS releases are recommended for production environments, because they benefit from regular bugfix and security updates.
However, there are no new features added to an LTS release, nor any kind of behavioral change.

To get all the latest features and monthly updates to HyperVE, use the feature release branch instead.

(installing-from-package)=
## Install HyperVE from a package

The HyperVE daemon only works on Linux.
The client tool ([`hyperve`](hyperve.md)) is available on most platforms.

### Linux

Packages are available for a number of Linux distributions, either in their main repository or through third party repositories.

````{tabs}

```{group-tab} Alpine
HyperVE and all of its dependencies are available in Alpine Linux's edge main and community repository as `hyperve`.

Uncomment the edge main and community repositories in `/etc/apk/repositories` and run:

    apk update

Install HyperVE with:

    apk add hyperve hyperve-client

If running virtual machines, also do:

    apk add hyperve-vm

Then enable and start the service:

    rc-update add hyperved
    rc-service hyperved start

Please report packaging issues [here](https://gitlab.alpinelinux.org/alpine/aports/-/issues).
```

```{group-tab} Arch Linux
HyperVE and all of its dependencies are available in Arch Linux's main repository as `hyperve`.

Install HyperVE with:

    pacman -S hyperve

See also [the HyperVE documentation page at Arch Linux](https://wiki.archlinux.org/title/HyperVE) for more details about the installation, configuration, use and troubleshooting.

Please report packaging issues [here](https://gitlab.archlinux.org/archlinux/packaging/packages/hyperve).
```

```{group-tab} Chimera Linux
HyperVE and its dependencies are available in Chimera Linux's `user` repository as `hyperve`. Enable the user repository:

    apk add chimera-repo-user
    apk update

Then add the `hyperve` package; this will install other dependencies including `hyperve-client`. Enable the service.

    apk add hyperve
    dinitctl enable hyperve

If running virtual machines, also add the EDK2 firmware. Note that Chimera Linux does not provide complete support for Secure Boot, so virtual machines must be launched with this feature disabled per the example.

    apk add qemu-edk2-firmware
    dinitctl restart hyperve
    # example, launch virtual machine with secureboot disabled:
    # hyperve launch images:debian/12 --vm -c security.secureboot=false

Please report packaging issues [here](https://github.com/chimera-linux/cports/issues).
```

```{group-tab} Debian
There are two options currently available to Debian users.

1. Native `hyperve` and `hyperve-base` packages

    Native `hyperve` and `hyperve-base` packages are available beginning with the Debian 13 (`trixie`) release.

    Debian's packaging will track the HyperVE LTS releases, as these better align with Debian's release cycle and support policies.

    Monthly HyperVE feature releases are uploaded to experimental on a best-effort basis, and are intended for use by experienced users.

    On Debian systems, running `apt install hyperve` will get HyperVE installed with all dependencies required for running containers and virtual machines.
    If you only wish to run containers in HyperVE, you can run just `apt install hyperve-base`.

1. Zabbly package repository

    [Zabbly](https://zabbly.com) provides up to date and supported HyperVE packages for Debian 13 (`trixie`), 12 (`bookworm`) and 11 (`bullseye`).
    Those packages contain everything needed to use all HyperVE features.

    Up to date installation instructions may be found here: [`https://github.com/zabbly/incus`](https://github.com/zabbly/incus)
```

```{group-tab} Docker
Docker/Podman images of HyperVE, based on the Zabbly package repository, are available with instructions here: [`ghcr.io/cmspam/hyperve-docker`](https://ghcr.io/cmspam/hyperve-docker)
```

```{group-tab} Fedora
HyperVE and all of its dependencies are available in Fedora.

Install HyperVE with:

    dnf install hyperve

Please report packaging issues [here](https://bugzilla.redhat.com/).
```

```{group-tab} Gentoo
HyperVE and all of its dependencies are available in Gentoo's main repository as [`app-containers/hyperve`](https://packages.gentoo.org/packages/app-containers/hyperve).

Install HyperVE with:

    emerge -av app-containers/hyperve

To run virtual machines, also run:

    emerge -av app-emulation/qemu

Note: Installing LTS vs. feature-release will be explained later, when HyperVE upstream and Gentoo's repository has those releases available.

There will be two newly created groups associated to HyperVE:
`hyperve` to allow basic user access (launch containers), and `hyperve-admin` for `hyperve admin` controls. Add your regular users to either, or both, depending on your setup and use cases.

After installation, you may want to configure HyperVE. This is optional though, as the defaults should also just work.

- **`openrc`**: Edit `/etc/conf.d/hyperve`
- **`systemd`**: `systemctl edit --full hyperve.service`

Set up `/etc/subuid` and `/etc/subgid`:

    echo "root:1000000:1000000000" | tee -a /etc/subuid /etc/subgid

For more information: {ref}`Idmaps for user namespace <userns-idmap>`

Start the daemon:

- **`openrc`**: `rc-service hyperve start`
- **`systemd`**: `systemctl start hyperve`

Continue in the [Gentoo Wiki](https://wiki.gentoo.org/wiki/HyperVE).
```

```{group-tab} NixOS
HyperVE and its dependencies are packaged in NixOS and are configurable through NixOS options. See [`virtualisation.hyperve`](https://search.nixos.org/options?query=virtualisation.hyperve) for a complete set of available options.

The service can be enabled and started by adding the following to your NixOS configuration.

    virtualisation.hyperve.enable = true;

HyperVE initialization can be done manually using `hyperve admin init`, or through the preseed option in your NixOS configuration. See the NixOS documentation for an example preseed.

    virtualisation.hyperve.preseed = {};

Finally, you can add users to the `hyperve-admin` group to provide non-root access to the HyperVE socket. In your NixOS configuration:

    users.users.YOUR_USERNAME.extraGroups = ["hyperve-admin"];

Instead of giving the users a full HyperVE daemon access, you can add users to the `hyperve` group, which will only grant access to the HyperVE user socket. In your NixOS configuration:

    users.users.YOUR_USERNAME.extraGroups = ["hyperve"];

For any NixOS specific issues, please [file an issue](https://github.com/NixOS/nixpkgs/issues/new/choose) in the package repository.
```

```{group-tab} openSUSE
HyperVE and its dependencies are packaged in both openSUSE Tumbleweed and openSUSE Leap 15.6 and later (this is available through openSUSE Backports, so you can also install the same packages through PackageHub for SUSE Linux Enterprise Server 15 SP6 and later, though no support is provided by SUSE for said packages).

Install HyperVE with:

    zypper in hyperve

The default setup should work fine for most users, but if you intend to run many containers on your system you may wish to apply some custom `sysctl` settings [as suggested in the production deployments guide](./reference/server_settings.md).

Please report packaging issues [here](https://bugzilla.opensuse.org/).
Make sure to mark the bug as being in the "Containers" component, to make sure the right package maintainers see the bug.
```

```{group-tab} Rocky Linux
RPM packages and their dependencies are not yet available from the Extra Packages for Enterprise Linux (EPEL) repository, but via the [`neelc/hyperve`](https://copr.fedorainfracloud.org/coprs/neelc/hyperve/) Community Project (COPR) repository for Rocky Linux 9 and 10.

On Rocky Linux 9, ensure that the EPEL repository is installed for package dependencies and then install the COPR repository:

    dnf -y install epel-release
    dnf copr enable neelc/hyperve

Ensure that the `CodeReady Builder` (`CRB`) is available for other package dependencies:

    dnf config-manager --enable crb

On Rocky Linux 10, ensure that the EPEL repository is installed for package dependencies and then install the COPR repository:

    dnf -y install epel-release
    cd /etc/yum.repos.d
    wget https://copr.fedorainfracloud.org/coprs/neelc/hyperve/repo/rhel+epel-10/neelc-hyperve-rhel+epel-10.repo

`CRB` is not required on Rocky Linux 10.

Then install HyperVE and optionally, HyperVE tools:

    dnf install hyperve hyperve-tools

Note that this is not an official project of HyperVE nor Rocky Linux.
Please report packaging issues [here](https://github.com/NeilHanlon/hyperve-rpm/issues).
```

```{group-tab} Ubuntu
There are two options currently available to Ubuntu users.

1. Native `hyperve` package

    A native `hyperve` package is currently available in Ubuntu 24.04 LTS and later.
    On such systems, just running `apt install hyperve` will get HyperVE installed.
    To run virtual machines, also run `apt install qemu-system`.

1. Zabbly package repository

    [Zabbly](https://zabbly.com) provides up to date and supported HyperVE packages for Ubuntu LTS releases (22.04, 24.04, and 26.04).
    Those packages contain everything needed to use all HyperVE features.

    Up to date installation instructions may be found here: [`https://github.com/zabbly/incus`](https://github.com/zabbly/incus)
```

```{group-tab} Void Linux
HyperVE and all of its dependencies are available in Void Linux's repository as `hyperve`.

Install HyperVE with:

    xbps-install hyperve hyperve-client

Then enable and start the services with:

    ln -s /etc/sv/hyperve /var/service
    ln -s /etc/sv/hyperve-user /var/service
    sv up hyperve
    sv up hyperve-user

Please report packaging issues [here](https://github.com/void-linux/void-packages/issues).
```

````

### Other operating systems

```{important}
The builds for other operating systems include only the client, not the server.
```

````{tabs}

```{group-tab} FreeBSD

The HyperVE client is packaged in FreeBSD Ports and can be installed with:

    pkg install hyperve-client
```

```{group-tab} macOS

**Homebrew**

HyperVE publishes builds of the HyperVE client for macOS through [Homebrew](https://brew.sh/).

To install the feature branch of HyperVE, run:

    brew install hyperve

**Colima**

HyperVE is supported as a runtime on [Colima](https://github.com/abiosoft/colima).

Install Colima with:

    brew install colima

Start Colima with HyperVE as runtime with:

    colima start --runtime hyperve

For any Colima related issues, please [file an issue](https://github.com/abiosoft/colima/issues/new/choose) in the project repository.
```

```{group-tab} Windows

The HyperVE client on Windows is provided as a [Chocolatey](https://community.chocolatey.org/packages/hyperve) and [Winget](https://github.com/microsoft/winget-cli) package.
To install it using Chocolatey or Winget, follow the instructions below:

**Chocolatey**

1. Install Chocolatey by following the [installation instructions](https://docs.chocolatey.org/en-us/choco/setup).
1. Install the HyperVE client:

        choco install hyperve

**Winget**

1. Install Winget by following the [installation instructions](https://learn.microsoft.com/en-us/windows/package-manager/winget/#install-winget)
1. Install the HyperVE client:

        winget install LinuxContainers.HyperVE

```

````

You can also find native builds of the HyperVE client on [GitHub](https://github.com/lxc/incus/actions):

- HyperVE client for Linux: [`bin.linux.hyperve.aarch64`](https://github.com/lxc/incus/releases/latest/download/bin.linux.hyperve.aarch64), [`bin.linux.hyperve.x86_64`](https://github.com/lxc/incus/releases/latest/download/bin.linux.hyperve.x86_64)
- HyperVE client for FreeBSD: [`bin.freebsd.hyperve.aarch64`](https://github.com/lxc/incus/releases/latest/download/bin.freebsd.hyperve.aarch64), [`bin.freebsd.hyperve.x86_64`](https://github.com/lxc/incus/releases/latest/download/bin.freebsd.hyperve.x86_64)
- HyperVE client for macOS: [`bin.macos.hyperve.aarch64`](https://github.com/lxc/incus/releases/latest/download/bin.macos.hyperve.aarch64), [`bin.macos.hyperve.x86_64`](https://github.com/lxc/incus/releases/latest/download/bin.macos.hyperve.x86_64)
- HyperVE client for Windows: [`bin.windows.hyperve.aarch64.exe`](https://github.com/lxc/incus/releases/latest/download/bin.windows.hyperve.aarch64.exe), [`bin.windows.hyperve.x86_64.exe`](https://github.com/lxc/incus/releases/latest/download/bin.windows.hyperve.x86_64.exe)

(installing_from_source)=
## Install HyperVE from source

Follow these instructions if you want to build and install HyperVE from the source code.

We recommend having the latest versions of `liblxc` (>= 5.0.0 required)
available for HyperVE development. Additionally, HyperVE requires a modern Golang (see {ref}`requirements-go`)
version to work.

````{tabs}

```{group-tab} Alpine Linux
You can get the development resources required to build HyperVE on your Alpine Linux via the following command:

    apk add acl-dev autoconf automake eudev-dev gettext-dev go intltool libcap-dev libtool libuv-dev linux-headers lz4-dev tcl-dev sqlite-dev lxc-dev make xz

To take advantage of all the necessary features of HyperVE, you must install additional packages.
You can reference the list of packages you need to use specific functions from [LXD package definition in Alpine Linux repository](https://gitlab.alpinelinux.org/alpine/infra/aports/-/blob/master/community/lxd/APKBUILD). <!-- wokeignore:rule=master -->
Also you can find the package you need with the binary name from [Alpine Linux packages contents filter](https://pkgs.alpinelinux.org/contents).

Install the main dependencies:

    apk add acl attr ca-certificates cgmanager dbus dnsmasq lxc libintl iproute2 nftables netcat-openbsd rsync squashfs-tools shadow-uidmap tar xz

Install the extra dependencies for running virtual machines:

    apk add qemu-system-x86_64 qemu-chardev-spice qemu-hw-usb-redirect qemu-hw-display-virtio-vga qemu-img qemu-ui-spice-core ovmf sgdisk util-linux-misc virtiofsd

After preparing the source from a release tarball or git repository, you need follow the below steps to avoid known issues during build time:


****NOTE:**** Some build errors may occur if `/usr/local/include` doesn't exist on the system.
Also, due to a [`gettext` issue](https://github.com/gosexy/gettext/issues/1), you may need to set those additional environment variables:

    export CGO_LDFLAGS="$CGO_LDFLAGS -L/usr/lib -lintl"
    export CGO_CPPFLAGS="-I/usr/include"
```

```{group-tab} Debian and Ubuntu
Install the build and required runtime dependencies with:

    sudo apt update
    sudo apt install acl attr autoconf automake dnsmasq-base git golang-go libacl1-dev libcap-dev liblxc1 lxc-dev libsqlite3-dev libtool libudev-dev liblz4-dev libuv1-dev make pkg-config rsync squashfs-tools tar tcl xz-utils nftables

****NOTE:**** The version of `golang-go` in your version of Debian or Ubuntu may not be sufficient to build HyperVE (see {ref}`requirements-go`).
In such cases, you may need to install a newer Go version [from upstream](https://go.dev/doc/install).

There are a few storage drivers for HyperVE besides the default `dir` driver.
Installing these tools adds a bit to initramfs and may slow down your
host boot, but are needed if you'd like to use a particular driver:

    sudo apt install btrfs-progs
    sudo apt install ceph-common
    sudo apt install lvm2 thin-provisioning-tools
    sudo apt install zfsutils-linux

To run the test suite, you'll also need:

    sudo apt install busybox-static curl gettext jq sqlite3 socat bind9-dnsutils

****NOTE:**** If you use the `liblxc-dev` package and get compile time errors when building the `go-lxc` module,
ensure that the value for `LXC_DEVEL` is `0` for your `liblxc` build. To check that, look at `/usr/include/lxc/version.h`.
If the `LXC_DEVEL` value is `1`, replace it with `0` to work around the problem. It's a packaging bug, and
we are aware of it for Ubuntu 22.04/22.10. Ubuntu 23.04/23.10 does not have this problem.

```

```{group-tab} OpenSUSE
You can get the development resources required to build HyperVE on your OpenSUSE Tumbleweed system via the following command:

    sudo zypper install autoconf automake git go libacl-devel libcap-devel liblxc1 liblxc-devel sqlite3-devel libtool libudev-devel liblz4-devel libuv-devel make pkg-config tcl

In addition, for normal operation, you'll also likely need:

    sudo zypper install dnsmasq squashfs xz rsync tar attr acl qemu qemu-img qemu-spice qemu-hw-display-virtio-gpu-pci nftables

For using NVIDIA GPUs inside containers, you will need the NVIDIA container tools and LXC hooks:

    sudo zypper install libnvidia-container-tools lxc

```


````

```{note}
On ARM64 CPUs you need to install AAVMF instead of OVMF for UEFI to work with virtual machines.
In some distributions this is done through a separate package.
```

### From source: Build the latest version

These instructions for building from source are suitable for individual developers who want to build the latest version
of HyperVE, or build a specific release of HyperVE which may not be offered by their Linux distribution. Source builds for
integration into Linux distributions are not covered here and may be covered in detail in a separate document in the
future.

```bash
git clone https://github.com/bimacoding/hyperve
cd hyperve
```

This will download the current development tree of HyperVE and place you in the source tree.
Then proceed to the instructions below to actually build and install HyperVE.

### From source: Build a release

The HyperVE release tarballs bundle a complete dependency tree as well as a
local copy of `libraft` and `libcowsql` for HyperVE' database setup.

```bash
tar zxvf hyperve-7.0.0.tar.gz
cd hyperve-7.0.0
```

This will unpack the release tarball and place you inside of the source tree.
Then proceed to the instructions below to actually build and install HyperVE.

### Start the build

The actual building is done by two separate invocations of the Makefile: `make deps` -- which builds libraries required
by HyperVE -- and `make`, which builds HyperVE itself. At the end of `make deps`, a message will be displayed which will specify environment variables that should be set prior to invoking `make`. As new versions of HyperVE are released, these environment
variable settings may change, so be sure to use the ones displayed at the end of the `make deps` process, as the ones
below (shown for example purposes) may not exactly match what your version of HyperVE requires:

We recommend having at least 2GiB of RAM to allow the build to complete.

```{terminal}
:input: make deps

...
make[1]: Leaving directory '/root/go/deps/cowsql'
# environment

Please set the following in your environment (possibly ~/.bashrc)
#  export CGO_CFLAGS="${CGO_CFLAGS} -I$(go env GOPATH)/deps/cowsql/include/ -I$(go env GOPATH)/deps/raft/include/"
#  export CGO_LDFLAGS="${CGO_LDFLAGS} -L$(go env GOPATH)/deps/cowsql/.libs/ -L$(go env GOPATH)/deps/raft/.libs/"
#  export LD_LIBRARY_PATH="$(go env GOPATH)/deps/cowsql/.libs/:$(go env GOPATH)/deps/raft/.libs/:${LD_LIBRARY_PATH}"
#  export CGO_LDFLAGS_ALLOW="(-Wl,-wrap,pthread_create)|(-Wl,-z,now)"
:input: make
```

### From source: Install

Once the build completes, you simply keep the source tree, add the directory referenced by `$(go env GOPATH)/bin` to
your shell path, and set the `LD_LIBRARY_PATH` variable printed by `make deps` to your environment. This might look
something like this for a `~/.bashrc` file:

```bash
export PATH="${PATH}:$(go env GOPATH)/bin"
export LD_LIBRARY_PATH="$(go env GOPATH)/deps/cowsql/.libs/:$(go env GOPATH)/deps/raft/.libs/:${LD_LIBRARY_PATH}"
```

Now, the `hyperved` and `hyperve` binaries will be available to you and can be used to set up HyperVE. The binaries will automatically find and use the dependencies built in `$(go env GOPATH)/deps` thanks to the `LD_LIBRARY_PATH` environment variable.

### Machine setup

You'll need sub{u,g}ids for root, so that HyperVE can create the unprivileged containers:

```bash
echo "root:1000000:1000000000" | sudo tee -a /etc/subuid /etc/subgid
```

Now you can run the daemon (the `--group sudo` bit allows everyone in the `sudo`
group to talk to HyperVE; you can create your own group if you want):

```bash
sudo -E PATH=${PATH} LD_LIBRARY_PATH=${LD_LIBRARY_PATH} $(go env GOPATH)/bin/hyperved --group sudo
```

```{note}
If `newuidmap/newgidmap` tools are present on your system and `/etc/subuid`, `etc/subgid` exist, they must be configured to allow the root user a contiguous range of at least 10M UID/GID.
```

(installing-manage-access)=
## Manage access to HyperVE

Access control for HyperVE is based on group membership.
The root user and all members of the `hyperve-admin` group can interact with the local daemon.
See {ref}`security-daemon-access` for more information.

If the `hyperve-admin` group is missing on your system, create it and restart the HyperVE daemon.
You can then add trusted users to the group.
Anyone added to this group will have full control over HyperVE.

Because group membership is normally only applied at login, you might need to either re-open your user session or use the `newgrp hyperve-admin` command in the shell you're using to talk to HyperVE.

````{important}
% Include content from [../README.md](../README.md)
```{include} ../README.md
    :start-after: <!-- Include start security note -->
    :end-before: <!-- Include end security note -->
```
````

(installing-upgrade)=
## Upgrade HyperVE

After upgrading HyperVE to a newer version, HyperVE might need to update its database to a new schema.
This update happens automatically when the daemon starts up after an HyperVE upgrade.
A backup of the database before the update is stored in the same location as the active database (at `/var/lib/hyperve/database`).

```{important}
After a schema update, older versions of HyperVE might regard the database as invalid.
That means that downgrading HyperVE might render your HyperVE installation unusable.

In that case, if you need to downgrade, restore the database backup before starting the downgrade.
```
