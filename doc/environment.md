# Environment variables

The HyperVE client and daemon respect some environment variables to adapt to
the user's environment and to turn some advanced features on and off.

## Common

| Name                 | Description                                                                        |
| :---                 | :---                                                                               |
| `HYPERVE_DIR`          | The HyperVE data directory                                                           |
| `HYPERVE_INSECURE_TLS` | If set to true, allows all default Go ciphers both for client <-> server communication and server <-> image servers (server <-> server and clustering are not affected) |
| `PATH`               | List of paths to look into when resolving binaries                                 |
| `http_proxy`         | Proxy server URL for HTTP                                                          |
| `https_proxy`        | Proxy server URL for HTTPS                                                         |
| `no_proxy`           | List of domains, IP addresses or CIDR ranges that don't require the use of a proxy |

## Client environment variable

| Name                | Description                                                       |
| :---                | :---                                                              |
| `EDITOR`            | What text editor to use                                           |
| `HYPERVE_CONF`        | Path to the client configuration directory                        |
| `HYPERVE_GLOBAL_CONF` | Path to the global client configuration directory                 |
| `HYPERVE_PROJECT`     | Name of the project to use (overrides configured default project) |
| `HYPERVE_REMOTE`      | Name of the remote to use (overrides configured default remote)   |
| `VISUAL`            | What text editor to use (if `EDITOR` isn't set)                   |

## Server environment variable

| Name                            | Description                                                                    |
| :---                            | :---                                                                           |
| `HYPERVE_AGENT_PATH`              | Path to the directory including the `hyperve-agent` builds                       |
| `HYPERVE_CLUSTER_UPDATE`          | Script to call on a cluster update                                             |
| `HYPERVE_DEVMONITOR_DIR`          | Path to be monitored by the device monitor. This is primarily for testing      |
| `HYPERVE_DOCUMENTATION`           | Path to the documentation to serve through the web server                      |
| `HYPERVE_EDK2_PATH`               | Path to EDK2 firmware build including `*_CODE.fd` and `*_VARS.fd`              |
| `HYPERVE_EXEC_PATH`               | Full path to the HyperVE binary (used when forking subcommands)                  |
| `HYPERVE_IDMAPPED_MOUNTS_DISABLE` | Disable idmapped mounts support (useful when testing traditional UID shifting) |
| `HYPERVE_LXC_TEMPLATE_CONFIG`     | Path to the LXC template configuration directory                               |
| `HYPERVE_SECURITY_APPARMOR`       | If set to `false`, forces AppArmor off                                         |
| `HYPERVE_SECURITY_SELINUX`        | If set to `true`, turns on SELinux integration                                 |
| `HYPERVE_SKIP_INSTANCE_TYPES`     | If set to `true`, skip downloading instance type definitions                   |
| `HYPERVE_UI`                      | Path to the web UI to serve through the web server                             |
| `HYPERVE_USBIDS_PATH`             | Path to the hwdata `usb.ids` file                                              |
