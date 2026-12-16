# Packaging recommendations
Below are a few recommendations for packagers of HyperVE.

Following those recommendations should provide a more predictable experience across Linux distributions.

## Packages

It's usually a good idea to at least split things into an `hyperve` and `hyperve-client` package.
The latter allows for installing just the `hyperve` command line tool without bringing the daemon and its dependencies.

Additionally, it may be useful to have an `hyperve-tools` package with some of the less commonly used tools like `fuidshift`, `lxc-to-hyperve`, `hyperve-benchmark` and `hyperve-migrate`.

## Groups

Two groups should be provided:

- `hyperve-admin` which grants access to the `unix.socket` socket and effectively grants full control over HyperVE.
- `hyperve` which grants access to the `user.socket` socket which provides users with a restricted HyperVE project.

## Init scripts

The following assumes the use of `systemd`. Distributions not using
`systemd` should try to stick to a similar naming scheme but will likely
see some differences on things like socket activation.

- `hyperve.service` is the main unit that starts and stops the `hyperved` daemon.
- `hyperve.socket` is the socket-activation unit for the `hyperve.service` unit. If present, `hyperve.service` should not be made to start on its own.
- `hyperve-user.service` is the unit responsible for starting and stopping the `hyperve-user` daemon.
- `hyperve-user.socket` is the socket-activation unit for the `hyperve-user.service` unit. If present, `hyperve-user.service` should not be made to start on its own.
- `hyperve-startup.service` uses the `hyperved activateifneeded` command to trigger daemon startup if it is required. It also calls `hyperved shutdown` to handle orderly shutdown of instances on host shutdown.

## Binaries

The `hyperved` and `hyperve-user` daemons should be kept outside of the user's `PATH`.
The same is true of `hyperve-agent` which needs to be available in the daemon's `PATH` but not be visible to users.

The main binary that should be made visible to users is `hyperve`.

On top of those, the following optional binaries may also be made available:

- `fuidshift` (should be kept to root only)
- `hyperve-benchmark`
- `hyperve-migrate`
- `lxc-to-hyperve`

## HyperVE agent binaries

There are two ways to provide the `hyperve-agent` binary.

### Single agent setup

The simplest way is to have `hyperve-agent` be available in the `PATH` of `hyperved`.

In this scenario the agent should be a static build of `hyperve-agent` for the primary architecture of the system.

### Multiple agent setup

Alternatively, it's possible to provide multiple builds of the `hyperve-agent` binary, offering support for multiple architectures or operating systems.

To do that, the `HYPERVE_AGENT_PATH` environment variable should be set for the `hyperved` process and point to a path that includes the `hyperve-agent` builds.

Those builds should be named after the operating system name and architecture.
For example `hyperve-agent.linux.x86_64`, `hyperve-agent.linux.i686` or `hyperve-agent.linux.aarch64`.

## Documentation
### Web documentation
HyperVE can serve its own documentation when the network listener is enabled (`core.https_address`).

For that to work, the documentation provided in the release tarball
should be shipped as part of the package and its path be passed to HyperVE
through the `HYPERVE_DOCUMENTATION` environment variable.

### Manual pages
While we don't specifically write full `manpage` entries for HyperVE, it is possible to generate those from the CLI.

Running `hyperve manpage --all --format=man /target/path` will generate a separate page for each command/sub-command.

This is effectively the same as what's otherwise made available through `--help`,
so unless a distribution packaging policy requires all binaries have `manpages`,
it's usually best to rely on `--help` and `help` sub-commands.
