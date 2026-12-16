(first-steps)=
# First steps with HyperVE

This tutorial guides you through the first steps with HyperVE.
It covers installing and initializing HyperVE, creating and configuring some instances, interacting with the instances, and creating snapshots.

After going through these steps, you will have a general idea of how to use HyperVE, and you can start exploring more advanced use cases!

## Install and initialize HyperVE

1. Install the HyperVE package

   HyperVE is available on most common Linux distributions.

   For detailed distribution-specific instructions, refer to {ref}`installing`.

1. Allow your user to control HyperVE

   Access to HyperVE in the packages above is controlled through two groups:

   - `hyperve` allows basic user access, no configuration and all actions restricted to a per-user project.
   - `hyperve-admin` allows full control over HyperVE.

   To control HyperVE without having to run all commands as root, you can add yourself to the `hyperve-admin` group:

       sudo adduser $USER hyperve-admin
       newgrp hyperve-admin

   The `newgrp` step is needed in any terminal that interacts with HyperVE until you restart your user session.

1. Initialize HyperVE

   HyperVE requires some initial setup for networking and storage. This can be done interactively through:

       hyperve admin init

   Or a basic automated configuration can be applied with just:

       hyperve admin init --minimal

   If you want to tune the initialization options, see {ref}`initialize` for more information.

## Launch and inspect instances

HyperVE is image based and can load images from different image servers.
In this tutorial, we will use the [official image server](https://images.linuxcontainers.org/).

You can list all images that are available on this server with:

    hyperve image list images:

See {ref}`images` for more information about the images that HyperVE uses.

Now, let's start by launching a few instances.
With *instance*, we mean either a container or a virtual machine.
See {ref}`containers-and-vms` for information about the difference between the two instance types.

For managing instances, we use the HyperVE command line client `hyperve`.

1. Launch a container called `first` using the Debian 12 image:

       hyperve launch images:debian/12 first

   ```{note}
   Launching this container takes a few seconds, because the image must be downloaded and unpacked first.
   ```

1. Launch a container called `second` using the same image:

       hyperve launch images:debian/12 second

   ```{note}
   Launching this container is quicker than launching the first, because the image is already available.
   ```

1. Copy the first container into a container called `third`:

       hyperve copy first third

1. Launch a VM called `debian-vm` using the Debian 12 image:

       hyperve launch images:debian/12 debian-vm --vm

   ```{note}
   Even though you are using the same image name to launch the instance, HyperVE downloads a slightly different image that is compatible with VMs.
   ```

1. Check the list of instances that you launched:

       hyperve list

   You will see that all but the third container are running.
   This is because you created the third container by copying the first, but you didn't start it.

   You can start the third container with:

       hyperve start third

1. Query more information about each instance with:

       hyperve info first
       hyperve info second
       hyperve info third
       hyperve info debian-vm

1. We don't need all of these instances for the remainder of the tutorial, so let's clean some of them up:

   1. Stop the second container:

          hyperve stop second

   1. Delete the second container:

          hyperve delete second

   1. Delete the third container:

          hyperve delete third

      Since this container is running, you get an error message that you must stop it first.
      Alternatively, you can force-delete it:

          hyperve delete third --force

See {ref}`instances-create` and {ref}`instances-manage` for more information.

## Configure instances

There are several limits and configuration options that you can set for your instances.
See {ref}`instance-options` for an overview.

Let's create another container with some resource limits:

1. Launch a container and limit it to one vCPU and 192 MiB of RAM:

       hyperve launch images:debian/12 limited --config limits.cpu=1 --config limits.memory=192MiB

1. Check the current configuration and compare it to the configuration of the first (unlimited) container:

       hyperve config show limited
       hyperve config show first

1. Check the amount of free and used memory on the parent system and on the two containers:

       free -m
       hyperve exec first -- free -m
       hyperve exec limited -- free -m

   ```{note}
   The total amount of memory is identical for the parent system and the first container, because by default, the container inherits the resources from its parent environment.
   The limited container, on the other hand, has only 192 MiB available.
   ```

1. Check the number of CPUs available on the parent system and on the two containers:

       nproc
       hyperve exec first -- nproc
       hyperve exec limited -- nproc

   ```{note}
   Again, the number is identical for the parent system and the first container, but reduced for the limited container.
   ```

1. You can also update the configuration while your container is running:

   1. Configure a memory limit for your container:

          hyperve config set limited limits.memory=128MiB

   1. Check that the configuration has been applied:

          hyperve config show limited

   1. Check the amount of memory that is available to the container:

          hyperve exec limited -- free -m

      Note that the number has changed.

1. Depending on the instance type and the storage drivers that you use, there are more configuration options that you can specify.
   For example, you can configure the size of the root disk device for a VM:

   1. Check the current size of the root disk device of the Debian VM:

      ```{terminal}
      :input: hyperve exec debian-vm -- df -h

      Filesystem      Size  Used Avail Use% Mounted on
      /dev/root       9.6G  1.4G  8.2G  15% /
      tmpfs           483M     0  483M   0% /dev/shm
      tmpfs           193M  604K  193M   1% /run
      tmpfs           5.0M     0  5.0M   0% /run/lock
      tmpfs            50M   14M   37M  27% /run/hyperve_agent
      /dev/sda15      105M  6.1M   99M   6% /boot/efi
      ```

   1. Override the size of the root disk device:

          hyperve config device override debian-vm root size=30GiB

   1. Restart the VM:

          hyperve restart debian-vm

   1. Check the size of the root disk device again:

       ```{terminal}
       :input: hyperve exec debian-vm -- df -h

       Filesystem      Size  Used Avail Use% Mounted on
       /dev/root        29G  1.4G   28G   5% /
       tmpfs           483M     0  483M   0% /dev/shm
       tmpfs           193M  588K  193M   1% /run
       tmpfs           5.0M     0  5.0M   0% /run/lock
       tmpfs            50M   14M   37M  27% /run/hyperve_agent
       /dev/sda15      105M  6.1M   99M   6% /boot/efi
       ```

See {ref}`instances-configure` and {ref}`instance-config` for more information.

## Interact with instances

You can interact with your instances by running commands in them (including an interactive shell) or accessing the files in the instance.

Start by launching an interactive shell in your instance:

1. Run the `bash` command in your container:

       hyperve exec first -- bash

1. Enter some commands, for example, display information about the operating system:

       cat /etc/*release

1. Exit the interactive shell:

       exit

Instead of logging on to the instance and running commands there, you can run commands directly from the host.

For example, you can install a command line tool on the instance and run it:

    hyperve exec first -- apt-get update
    hyperve exec first -- apt-get install sl -y
    hyperve exec first -- /usr/games/sl

See {ref}`run-commands` for more information.

You can also access the files from your instance and interact with them:

1. Pull a file from the container:

       hyperve file pull first/etc/hosts .

1. Add an entry to the file:

       echo "1.2.3.4 my-example" >> hosts

1. Push the file back to the container:

       hyperve file push hosts first/etc/hosts

1. Use the same mechanism to access log files:

       hyperve file pull first/var/log/syslog - | less

   ```{note}
   Press `q` to exit the `less` command.
   ```

See {ref}`instances-access-files` for more information.

## Manage snapshots

You can create a snapshot of your instance, which makes it easy to restore the instance to a previous state.

1. Create a snapshot called "clean":

       hyperve snapshot create first clean

1. Confirm that the snapshot has been created:

       hyperve list first
       hyperve info first

   ```{note}
   `hyperve list` shows the number of snapshots.
   `hyperve info` displays information about each snapshot.
   ```

1. Break the container:

       hyperve exec first -- rm /usr/bin/bash

1. Confirm the breakage:

       hyperve exec first -- bash

   ```{note}
   You do not get a shell, because you deleted the `bash` command.
   ```

1. Restore the container to the state of the snapshot:

       hyperve snapshot restore first clean

1. Confirm that everything is back to normal:

       hyperve exec first -- bash
       exit

1. Delete the snapshot:

       hyperve snapshot delete first clean

See {ref}`instances-snapshots` for more information.
