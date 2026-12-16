(migration)=
# Migration

HyperVE provides tools and functionality to migrate instances in different contexts.

Migrate existing HyperVE instances between servers
: The most basic kind of migration is if you have an HyperVE instance on one server and want to move it to a different HyperVE server.
  For virtual machines, you can do that as a live migration, which means that you can migrate your VM while it is running and there will be no downtime.

  See {ref}`move-instances` for more information.

Migrate physical or virtual machines to HyperVE instances
: If you have an existing machine, either physical or virtual (VM or container), you can use the `hyperve-migrate` tool to create an HyperVE instance based on your existing machine.
  The tool copies the provided partition, disk or image to the HyperVE storage pool of the provided HyperVE server, sets up an instance using that storage and allows you to configure additional settings for the new instance.

  See {ref}`import-machines-to-instances` for more information.

Migrate instances from LXC to HyperVE
: If you are using LXC and want to migrate all or some of your LXC containers to an HyperVE installation on the same machine, you can use the `lxc-to-hyperve` tool.
  The tool analyzes the LXC configuration and copies the data and configuration of your existing LXC containers into new HyperVE containers.

  See {ref}`migrate-from-lxc` for more information.

```{toctree}
:maxdepth: 1
:hidden:

Move instances <howto/move_instances>
Import existing machines <howto/import_machines_to_instances>
Migrate from LXC <howto/migrate_from_lxc>
```
