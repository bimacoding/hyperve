# Building HyperVE

## Client / agent (any OS with Go)

```bash
go install -v ./cmd/hyperve
go install -v ./cmd/hyperve-agent
go install -v ./cmd/hyperve-user
```

On macOS / Windows, the daemon (`hyperved`) and several Linux-only packages
cannot be built (`//go:build linux`).

## Daemon on Linux (recommended)

From a Debian/Ubuntu host (or VM/container):

```bash
chmod +x scripts/build-daemon-linux.sh
./scripts/build-daemon-linux.sh
```

This will:

1. Install toolchain and library packages via `apt` (when available)
2. Build and install [bimacoding/lxc](https://github.com/bimacoding/lxc) (set `SKIP_LXC=1` to skip)
3. Run `make deps` (raft + cowsql from bimacoding forks)
4. Run `make` to produce `hyperved`, `hyperve`, and helpers under `$(go env GOPATH)/bin`

Manual equivalent:

```bash
make deps
# then export the CGO_* / LD_LIBRARY_PATH lines printed by make deps
make
```

See also [doc/installing.md](doc/installing.md) for distribution packages and runtime setup (`subuid`/`subgid`, `hyperve-admin` group).

## Forks used at build time

| Component | Source |
|-----------|--------|
| Go module | `github.com/bimacoding/hyperve/v7` |
| LXC | `github.com/bimacoding/lxc` |
| cowsql / raft | `github.com/bimacoding/cowsql`, `github.com/bimacoding/raft` |
| go-lxc / go-cowsql | `replace` → bimacoding in `go.mod` |

Details: [FORKS.md](FORKS.md).
