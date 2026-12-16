# Managed forks

HyperVE (this tree) is [bimacoding/hyperve](https://github.com/bimacoding/hyperve), a fork of [lxc/incus](https://github.com/lxc/incus).

Related HyperVE/LXC/cowsql repositories were forked to the same GitHub account so they can be managed independently of upstream.

Go module path for this tree is `github.com/bimacoding/hyperve/v7`. Dependency forks are pulled via `go.mod` `replace` and Makefile/CI clone URLs.

Build instructions (client anywhere, daemon on Linux): [BUILD.md](BUILD.md) and `scripts/build-daemon-linux.sh`.

## Core (used to build/run HyperVE)

| Fork | Upstream | Used by this tree |
| --- | --- | --- |
| [bimacoding/hyperve](https://github.com/bimacoding/hyperve) | lxc/incus | This repository |
| [bimacoding/lxc](https://github.com/bimacoding/lxc) | lxc/lxc | CI (`.github/actions/build-lxc`) |
| [bimacoding/lxcfs](https://github.com/bimacoding/lxcfs) | lxc/lxcfs | CI (optional LXCFS) |
| [bimacoding/go-lxc](https://github.com/bimacoding/go-lxc) | lxc/go-lxc | `go.mod` replace |
| [bimacoding/incus-os](https://github.com/bimacoding/incus-os) | lxc/incus-os | `go.mod` replace |
| [bimacoding/cowsql](https://github.com/bimacoding/cowsql) | cowsql/cowsql | `make deps`, goreleaser |
| [bimacoding/raft](https://github.com/bimacoding/raft) | cowsql/raft | `make deps`, goreleaser |
| [bimacoding/go-cowsql](https://github.com/bimacoding/go-cowsql) | cowsql/go-cowsql | `go.mod` replace |

## Tooling (forked, not vendored into this tree)

| Fork | Upstream |
| --- | --- |
| [bimacoding/distrobuilder](https://github.com/bimacoding/distrobuilder) | lxc/distrobuilder |
| [bimacoding/incus-ui](https://github.com/bimacoding/incus-ui) | lxc/incus-ui |
| [bimacoding/incus-compose](https://github.com/bimacoding/incus-compose) | lxc/incus-compose |
| [bimacoding/incus-deploy](https://github.com/bimacoding/incus-deploy) | lxc/incus-deploy |
| [bimacoding/terraform-provider-incus](https://github.com/bimacoding/terraform-provider-incus) | lxc/terraform-provider-incus |
| [bimacoding/cluster-api-provider-incus](https://github.com/bimacoding/cluster-api-provider-incus) | lxc/cluster-api-provider-incus |

## Not forked

- Binding/packaging/archived repos under `lxc/` (python/ruby/lua LXC, cgmanager, packaging snaps, demo server, website).
- Image server `https://images.linuxcontainers.org` (runtime artifacts, not git).
- Unrelated Go modules (AWS, cobra, OpenFGA, …).
