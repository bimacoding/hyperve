# Use the default project.
test_projects_default() {
    # The default project is used by the default profile
    hyperve project show default | grep -q "/1.0/profiles/default$"

    # Containers and images are assigned to the default project
    ensure_import_testimage
    hyperve init testimage c1
    hyperve project show default | grep -q "/1.0/profiles/default$"
    hyperve project show default | grep -q "/1.0/images/"
    hyperve delete c1
}

# CRUD operations on project.
test_projects_crud() {
    # Create a project
    hyperve project create foo

    # All features are enabled by default
    hyperve project show foo | grep -q 'features.images: "true"'
    hyperve project get foo "features.profiles" | grep -q 'true'

    # Trying to create a project with the same name fails
    ! hyperve project create foo || false

    # Monitoring a missing project fails with a clear error
    hyperve monitor --project bar 2>&1 | grep -xF "Error: Project not found"

    # Trying to create a project containing an underscore fails
    ! hyperve project create foo_banned || false

    # Rename the project to a banned name fails
    ! hyperve project rename foo bar_banned || false

    # Rename the project and check it occurs
    hyperve project rename foo bar
    hyperve project show bar

    # Edit the project
    hyperve project show bar | sed 's/^description:.*/description: "Bar project"/' | hyperve project edit bar
    hyperve project show bar | grep -q "description: Bar project"

    # Patching the project keeps the other config keys and the description
    hyperve query -X PATCH -d '{\"config\":{\"user.note\":\"x\"}}' /1.0/projects/bar
    [ "$(hyperve project get bar user.note)" = "x" ]
    [ "$(hyperve project get bar features.images)" = "true" ]
    hyperve project show bar | grep -q "description: Bar project"

    # Create a second project
    hyperve project create foo

    # Trying to rename a project using an existing name fails
    ! hyperve project rename bar foo || false

    hyperve project switch foo

    # Turning off the profiles feature makes the project see the default profile
    # from the default project.
    hyperve project set foo features.profiles false
    hyperve profile show default | grep -E -q '^description: Default HyperVE profile$'

    # Turning on the profiles feature creates a project-specific default
    # profile.
    hyperve project set foo features.profiles true
    hyperve profile show default | grep -E -q '^description: Default HyperVE profile for project foo$'

    # Invalid config values are rejected.
    ! hyperve project set foo garbage xxx || false

    hyperve project switch default

    # Create a project with a description
    hyperve project create baz --description "Test description"
    hyperve project list | grep -q -F 'Test description'
    hyperve project show baz | grep -q -F 'description: Test description'

    # Delete the projects
    hyperve project delete foo
    hyperve project delete bar
    hyperve project delete baz

    # We're back to the default project
    [ "$(hyperve project get-current)" = "default" ]
}

# Use containers in a project.
test_projects_containers() {
    # Create a project and switch to it
    hyperve project create foo
    hyperve project switch foo

    deps/import-busybox --project foo --alias testimage
    fingerprint="$(hyperve image list -c f --format json | jq -r .[0].fingerprint)"

    # Add a root device to the default profile of the project
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile device add default root disk path="/" pool="${pool}"

    # Create a container in the project
    hyperve init testimage c1

    # The container is listed when using this project
    hyperve list | grep -q c1
    hyperve info c1 | grep -q "Name: c1"

    # The container's volume is listed too.
    hyperve storage volume list "${pool}" | grep container | grep -q c1

    # For backends with optimized storage, we can see the image volume inside the
    # project.
    driver="$(storage_backend "$HYPERVE_DIR")"
    if [ "${driver}" != "dir" ]; then
        hyperve storage volume list "${pool}" | grep image | grep -q "${fingerprint}"
    fi

    # Start the container
    hyperve start c1
    hyperve list | grep c1 | grep -q RUNNING
    echo "abc" | hyperve exec c1 cat | grep -q abc

    # The container can't be managed when using the default project
    hyperve project switch default
    ! hyperve list | grep -q c1 || false
    ! hyperve info c1 || false
    ! hyperve delete c1 || false
    ! hyperve storage volume list "${pool}" | grep container | grep -q c1 || false

    # Trying to delete a project which is in use fails
    ! hyperve project delete foo || false

    # Trying to change features of a project which is in use fails
    ! hyperve project show foo | sed 's/features.profiles:.*/features.profiles: "false"/' | hyperve project edit foo || false
    ! hyperve project set foo "features.profiles" "false" || false
    hyperve project show foo | grep -q 'features.profiles: "true"'

    # Create a container with the same name in the default project
    ensure_import_testimage
    hyperve init testimage c1
    hyperve start c1
    hyperve list | grep c1 | grep -q RUNNING
    hyperve stop --force c1

    # Delete the container
    hyperve project switch foo

    hyperve stop --force c1
    hyperve delete c1
    hyperve image delete testimage

    # Delete the project
    hyperve project delete foo

    # The container in the default project can still be used
    hyperve start c1
    hyperve list | grep c1 | grep -q RUNNING
    hyperve stop --force c1
    hyperve delete c1
}

# Copy/move between projects
test_projects_copy() {
    ensure_import_testimage

    # Create a couple of projects
    hyperve project create foo -c features.profiles=false -c features.images=false
    hyperve project create bar -c features.profiles=false -c features.images=false

    # Create a container in the project
    hyperve --project foo init testimage c1
    hyperve --project foo copy c1 c1 --target-project bar
    hyperve --project bar start c1
    hyperve --project bar delete c1 -f

    hyperve --project foo snapshot c1
    hyperve --project foo snapshot c1
    hyperve --project foo snapshot c1

    hyperve --project foo copy c1/snap0 c1 --target-project bar
    hyperve --project bar start c1
    hyperve --project bar delete c1 -f

    hyperve --project foo copy c1 c1 --target-project bar
    hyperve --project foo start c1
    hyperve --project bar start c1

    hyperve --project foo delete c1 -f
    hyperve --project bar stop c1 -f
    hyperve --project bar move c1 c1 --target-project foo
    hyperve --project foo start c1
    hyperve --project foo delete c1 -f

    # Move storage volume between projects
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    hyperve --project foo storage volume create "${pool}" vol1
    hyperve --project foo --target-project bar storage volume move "${pool}"/vol1 "${pool}"/vol1

    # Clean things up
    hyperve --project bar storage volume delete "${pool}" vol1
    hyperve project delete foo
    hyperve project delete bar
}

# Use snapshots in a project.
test_projects_snapshots() {
    # Create a project and switch to it
    hyperve project create foo
    hyperve project switch foo

    # Import an image into the project
    deps/import-busybox --project foo --alias testimage

    # Add a root device to the default profile of the project
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    # Create a container in the project
    hyperve init testimage c1

    # Create, rename, restore and delete a snapshot
    hyperve snapshot create c1
    hyperve info c1 | grep -q snap0
    hyperve config show c1/snap0 | grep -q BusyBox
    hyperve snapshot rename c1 snap0 foo
    hyperve snapshot restore c1 foo
    hyperve snapshot delete c1 foo

    # Test copies
    hyperve snapshot create c1
    hyperve snapshot create c1
    hyperve copy c1 c2
    hyperve delete c2

    # Create a snapshot in this project and another one in the default project
    hyperve snapshot create c1

    hyperve project switch default
    ensure_import_testimage
    hyperve init testimage c1
    hyperve snapshot create c1
    hyperve delete c1

    # Switch back to the project
    hyperve project switch foo

    # Delete the container
    hyperve delete c1

    # Delete the project
    hyperve image delete testimage
    hyperve project delete foo
}

# Use backups in a project.
test_projects_backups() {
    # Create a project and switch to it
    hyperve project create foo
    hyperve project switch foo

    # Import an image into the project
    deps/import-busybox --project foo --alias testimage

    # Add a root device to the default profile of the project
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    # Create a container in the project
    hyperve init testimage c1

    mkdir "${HYPERVE_DIR}/non-optimized"

    # Create a backup.
    hyperve export c1 "${HYPERVE_DIR}/c1.tar.gz"
    tar -xzf "${HYPERVE_DIR}/c1.tar.gz" -C "${HYPERVE_DIR}/non-optimized"

    # Check tarball content
    [ -f "${HYPERVE_DIR}/non-optimized/backup/index.yaml" ]
    [ -d "${HYPERVE_DIR}/non-optimized/backup/container" ]

    # Delete the container
    hyperve delete c1

    # Import the backup.
    hyperve import "${HYPERVE_DIR}/c1.tar.gz"
    hyperve info c1
    hyperve delete c1
    rm "${HYPERVE_DIR}/c1.tar.gz"

    # Delete the project
    rm -rf "${HYPERVE_DIR}/non-optimized/"
    hyperve image delete testimage
    hyperve project delete foo
}

# Use private profiles in a project.
test_projects_profiles() {
    # Create a project and switch to it
    hyperve project create foo
    hyperve project switch foo

    # List profiles
    hyperve profile list | grep -q 'default'
    hyperve profile show default | grep -q 'description: Default HyperVE profile for project foo'

    # Create a profile in this project
    hyperve profile create p1
    hyperve profile list | grep -q 'p1'

    # Set a config key on this profile
    hyperve profile set p1 user.x y
    hyperve profile get p1 user.x | grep -q 'y'

    # The profile is not visible in the default project
    hyperve project switch default
    ! hyperve profile list | grep -q 'p1' || false

    # A profile with the same name can be created in the default project
    hyperve profile create p1

    # The same key can have a different value
    hyperve profile set p1 user.x z
    hyperve profile get p1 user.x | grep -q 'z'

    # Switch back to the project
    hyperve project switch foo

    # The profile has still the original config
    hyperve profile get p1 user.x | grep -q 'y'

    # Delete the profile from the project
    hyperve profile delete p1

    # Delete the project
    hyperve project delete foo

    # Delete the profile from the default project
    hyperve profile delete p1

    # Try project copy
    hyperve project create foo
    hyperve profile set --project default default user.x z
    hyperve profile copy --project default --target-project foo default bar
    # copy to an existing profile without --refresh should fail
    ! hyperve profile copy --project default --target-project foo default bar
    hyperve profile copy --project default --target-project foo default bar --refresh
    hyperve profile get --project foo bar user.x | grep -q 'z'
    hyperve profile copy --project default --target-project foo default bar-non-existent --refresh
    hyperve profile delete bar --project foo
    hyperve profile delete bar-non-existent --project foo
    hyperve project delete foo
}

# Use global profiles in a project.
test_projects_profiles_default() {
    # Create a new project, without the features.profiles config.
    hyperve project create -c features.profiles=false foo
    hyperve project switch foo

    # Import an image into the project and grab its fingerprint
    deps/import-busybox --project foo
    fingerprint="$(hyperve image list -c f --format json | jq .[0].fingerprint)"

    # Create a container
    hyperve init "${fingerprint}" c1

    # Switch back the default project
    hyperve project switch default

    # Try updating the default profile
    hyperve profile set default user.foo bar
    hyperve profile unset default user.foo

    # Create a container in the default project as well.
    ensure_import_testimage
    hyperve init testimage c1

    # If we look at the global profile we see that it's being used by both the
    # container in the above project and the one we just created.
    hyperve profile show default | grep -E -q '^  - /1.0/instances/c1$'
    hyperve profile show default | grep -E -q '^  - /1.0/instances/c1\?project=foo$'

    hyperve delete c1

    hyperve project switch foo

    # Delete the project
    hyperve delete c1
    hyperve image delete "${fingerprint}"
    hyperve project delete foo
}

# Use private images in a project.
test_projects_images() {
    # Create a project and switch to it
    hyperve project create foo
    hyperve project switch foo

    # Import an image into the project and grab its fingerprint
    deps/import-busybox --project foo
    fingerprint="$(hyperve image list -c f --format json | jq .[0].fingerprint)"

    # The imported image is not visible in the default project.
    hyperve project switch default
    ! hyperve image list | grep -q "${fingerprint}" || false

    # Switch back to the project and clean it up.
    hyperve project switch foo
    hyperve image delete "${fingerprint}"

    # Now Import an image into the project assigning it an alias
    deps/import-busybox --project foo --alias foo-image

    # The image alias shows up in the project
    hyperve image list | grep -q foo-image

    # However the image alias is not visible in the default project.
    hyperve project switch default
    ! hyperve image list | grep -q foo-project || false

    # Let's import the same image in the default project
    ensure_import_testimage

    # Switch back to the project.
    hyperve project switch foo

    # The image alias from the default project is not visible here
    ! hyperve image list | grep -q testimage || false

    # Rename the image alias in the project using the same it has in the default
    # one.
    hyperve image alias rename foo-image testimage

    # Create another alias for the image
    hyperve image alias create egg-image "${fingerprint}"

    # Delete the old alias
    hyperve image alias delete testimage

    # Delete the project and image altogether
    hyperve image delete egg-image
    hyperve project delete foo

    # We automatically switched to the default project, which still has the alias
    hyperve image list | grep -q testimage
}

# Use global images in a project.
test_projects_images_default() {
    # Make sure that there's an image in the default project
    ensure_import_testimage

    # Create a new project, without the features.images config.
    hyperve project create foo
    hyperve project switch foo
    hyperve project set foo "features.images" "false"

    # Create another project, without the features.images config.
    hyperve project create bar
    hyperve project set bar "features.images" "false"

    # The project can see images from the default project
    hyperve image list | grep -q testimage

    # The image from the default project has correct profile assigned
    fingerprint="$(hyperve image list --format json | jq -r .[0].fingerprint)"
    hyperve query "/1.0/images/${fingerprint}?project=foo" | jq -r ".profiles[0]" | grep -xq default

    # The project can delete images in the default project
    hyperve image delete testimage

    # Images imported into the project show up in the default project
    deps/import-busybox --project foo --alias foo-image
    hyperve image list | grep -q foo-image
    hyperve project switch default
    hyperve image list | grep -q foo-image

    # Correct profile assigned to images from another project
    fingerprint="$(hyperve image list --format json | jq -r '.[] | select(.aliases[0].name == "foo-image") | .fingerprint')"
    hyperve query "/1.0/images/${fingerprint}?project=bar" | jq -r ".profiles[0]" | grep -xq default

    hyperve image delete foo-image

    hyperve project delete bar
    hyperve project delete foo
}

# Interaction between projects and storage pools.
test_projects_storage() {
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    hyperve storage volume create "${pool}" vol

    hyperve project create foo -c features.storage.volumes=false
    hyperve project switch foo

    hyperve storage volume list "${pool}" | grep custom | grep -q vol

    # Profiles using the volume are listed from both projects and with all projects.
    hyperve profile create volprofile
    hyperve profile device add volprofile vol disk pool="${pool}" source=vol path=/mnt/vol
    hyperve profile create volprofile --project default
    hyperve profile device add volprofile vol disk pool="${pool}" source=vol path=/mnt/vol --project default
    expected="/1.0/profiles/volprofile /1.0/profiles/volprofile?project=foo"
    [ "$(hyperve query "/1.0/storage-pools/${pool}/volumes/custom/vol?project=foo" | jq -r '.used_by | sort | join(" ")')" = "${expected}" ]
    [ "$(hyperve query "/1.0/storage-pools/${pool}/volumes/custom/vol?project=default" | jq -r '.used_by | sort | join(" ")')" = "${expected}" ]
    [ "$(hyperve query "/1.0/storage-pools/${pool}/volumes?recursion=1&all-projects=true" | jq -r '.[] | select(.type == "custom" and .name == "vol") | .used_by | sort | join(" ")')" = "${expected}" ]
    hyperve profile delete volprofile
    hyperve profile delete volprofile --project default

    hyperve storage volume delete "${pool}" vol

    hyperve project switch default

    ! hyperve storage volume list "${pool}" | grep custom | grep -q vol || false

    hyperve project set foo features.storage.volumes=true
    hyperve storage volume create "${pool}" vol
    hyperve project switch foo
    ! hyperve storage volume list "${pool}" | grep custom | grep -q vol

    hyperve storage volume create "${pool}" vol
    hyperve storage volume delete "${pool}" vol

    hyperve storage volume create "${pool}" vol2
    hyperve project switch default
    ! hyperve storage volume list "${pool}" | grep custom | grep -q vol2

    hyperve project switch foo
    hyperve storage volume delete "${pool}" vol2

    hyperve project switch default
    hyperve storage volume delete "${pool}" vol
    hyperve project delete foo
}

# Interaction between projects and networks.
test_projects_network() {
    # Standard bridge with random subnet and a bunch of options
    network="inct$$"
    hyperve network create "${network}"

    hyperve project create foo
    hyperve project switch foo

    # Import an image into the project
    deps/import-busybox --project foo --alias testimage

    # Add a root device to the default profile of the project
    hyperve profile device add default root disk path="/" pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    # Create a container in the project
    hyperve init -n "${network}" testimage c1

    hyperve network show "${network}" | grep -q "/1.0/instances/c1?project=foo"

    # Delete the container
    hyperve delete c1

    # Delete the project
    hyperve image delete testimage
    hyperve project delete foo

    hyperve network delete "${network}"
}

# Set resource limits on projects.
test_projects_limits() {
    # Create a project
    hyperve project create p1

    # Instance limits validation
    ! hyperve project set p1 limits.containers xxx || false
    ! hyperve project set p1 limits.virtual-machines -1 || false

    hyperve project switch p1

    # Add a root device to the default profile of the project and import an image.
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile device add default root disk path="/" pool="${pool}"

    deps/import-busybox --project p1 --alias testimage

    # Test per-pool limits.
    hyperve storage create limit1 dir
    hyperve storage create limit2 dir

    hyperve project set p1 limits.disk=50MiB
    hyperve project set p1 limits.disk.pool.limit1=0
    hyperve project set p1 limits.disk.pool.limit2=0

    ! hyperve storage list | grep -q limit1 || false
    ! hyperve storage list | grep -q limit2 || false

    hyperve storage volume create "${pool}" foo size=10MiB
    ! hyperve storage volume create "${pool}" bar size=50MiB || false
    hyperve storage volume delete "${pool}" foo

    ! hyperve storage volume create limit1 foo size=10GiB || false
    ! hyperve storage volume create limit2 foo size=10GiB || false

    hyperve project set p1 limits.disk.pool.limit1=10MiB
    hyperve project set p1 limits.disk.pool.limit2=10MiB
    hyperve storage volume create limit1 foo size=10MiB
    ! hyperve storage volume create limit1 bar size=10MiB || false
    hyperve storage volume create limit2 foo size=10MiB
    ! hyperve storage volume create limit2 bar size=10MiB || false

    ! hyperve storage volume create "${pool}" foo size=40MiB || false
    hyperve storage volume delete limit1 foo
    hyperve storage volume delete limit2 foo
    hyperve storage volume create "${pool}" foo size=40MiB

    hyperve storage volume delete "${pool}" foo
    hyperve project unset p1 limits.disk.pool.limit1
    hyperve project unset p1 limits.disk.pool.limit2
    hyperve project unset p1 limits.disk
    hyperve storage delete limit1
    hyperve storage delete limit2

    # Create a couple of containers in the project.
    hyperve init testimage c1
    hyperve init testimage c2

    # Can't set the containers limit below the current count.
    ! hyperve project set p1 limits.containers 1 || false

    # Can't create containers anymore after the limit is reached.
    hyperve project set p1 limits.containers 2
    ! hyperve init testimage c3 || false

    # Can't set the project's memory limit to a percentage value.
    ! hyperve project set p1 limits.memory 10% || false

    # Can't set the project's memory limit because not all instances have
    # limits.memory defined.
    ! hyperve project set p1 limits.memory 10GiB || false

    # Set limits.memory on the default profile.
    hyperve profile set default limits.memory 1GiB

    # Can't set the memory limit below the current total usage.
    ! hyperve project set p1 limits.memory 1GiB || false

    # Configure a valid project memory limit.
    hyperve project set p1 limits.memory 3GiB

    # Validate that snapshots don't fail with limits.
    hyperve snapshot create c2
    hyperve snapshot restore c2 snap0

    hyperve delete c2

    # Create a new profile which does not define "limits.memory".
    hyperve profile create unrestricted
    hyperve profile device add unrestricted root disk path="/" pool="${pool}"

    # Can't create a new container without defining "limits.memory"
    ! hyperve init testimage c2 -p unrestricted || false

    # Can't create a new container if "limits.memory" is too high
    ! hyperve init testimage c2 -p unrestricted -c limits.memory=4GiB || false

    # Can't create a new container if "limits.memory" is a percentage
    ! hyperve init testimage c2 -p unrestricted -c limits.memory=10% || false

    # No error occurs if we define "limits.memory" and stay within the limits.
    hyperve init testimage c2 -p unrestricted -c limits.memory=1GiB

    # Can't change the container's "limits.memory" if it would overflow the limit.
    ! hyperve config set c2 limits.memory=4GiB || false

    # Can't unset the instance's "limits.memory".
    ! hyperve config unset c2 limits.memory || false

    # Can't unset the default profile's "limits.memory", as it would leave c1
    # without an effective "limits.memory".
    ! hyperve profile unset default limits.memory || false

    # Can't check the default profile's "limits.memory" to a value that would
    # violate project's limits.
    ! hyperve profile set default limits.memory=4GiB || false

    # Can't change limits.memory to a percentage.
    ! hyperve profile set default limits.memory=10% || false
    ! hyperve config set c2 limits.memory=10% || false

    # It's possible to change both a profile and an instance memory limit, if they
    # don't break the project's aggregate allowance.
    hyperve profile set default limits.memory=2GiB
    hyperve config set c2 limits.memory=512MiB

    # Can't set the project's processes limit because no instance has
    # limits.processes defined.
    ! hyperve project set p1 limits.processes 100 || false

    # Set processes limits on the default profile and on c2.
    hyperve profile set default limits.processes=50
    hyperve config set c2 limits.processes=50

    # Can't set the project's processes limit if it's below the current total.
    ! hyperve project set p1 limits.processes 75 || false

    # Set the project's processes limit.
    hyperve project set p1 limits.processes 150

    # Changing profile and instance processes limits within the aggregate
    # project's limit is fine.
    hyperve profile set default limits.processes=75
    hyperve config set c2 limits.processes=75

    # Changing profile and instance processes limits above the aggregate project's
    # limit is not possible.
    ! hyperve profile set default limits.processes=80 || false
    ! hyperve config set c2 limits.processes=80 || false

    # Changing the project's processes limit below the current aggregate amount is
    # not possible.
    ! hyperve project set p1 limits.processes 125 || false

    # Set a cpu limit on the default profile and on the instance, with c2
    # using CPU pinning.
    hyperve profile set default limits.cpu=2
    hyperve config set c2 limits.cpu=0,1

    # It's not possible to set the project's cpu limit since c2 is using CPU
    # pinning.
    ! hyperve project set p1 limits.cpu 4 || false

    # Change c2's from cpu pinning to a regular cpu count limit.
    hyperve config set c2 limits.cpu=2

    # Can't set the project's cpu limit below the current aggregate count.
    ! hyperve project set p1 limits.cpu 3 || false

    # Set the project's cpu limit
    hyperve project set p1 limits.cpu 4

    # Can't update the project's cpu limit below the current aggregate count.
    ! hyperve project set p1 limits.cpu 3 || false

    # Changing profile and instance cpu limits above the aggregate project's
    # limit is not possible.
    ! hyperve profile set default limits.cpu=3 || false
    ! hyperve config set c2 limits.cpu=3 || false

    # CPU limits can be updated if they stay within limits.
    hyperve project set p1 limits.cpu 7
    hyperve profile set default limits.cpu=3
    hyperve config set c2 limits.cpu=3

    # Can't set the project's disk limit because not all instances have
    # the "size" config defined on the root device.
    ! hyperve project set p1 limits.disk 1GiB || false

    # Set a disk limit on the default profile and also on instance c2
    hyperve profile device set default root size=200MiB
    hyperve config device add c2 root disk path="/" pool="${pool}" size=150MiB

    if [ "${HYPERVE_BACKEND}" = "lvm" ]; then
        # Can't set the project's disk limit because not all volumes have
        # the "size" config defined.
        pool1="inctest1-$(basename "${HYPERVE_DIR}")"
        hyperve storage create "${pool1}" lvm size=1GiB
        hyperve storage volume create "${pool1}" v1
        ! hyperve project set p1 limits.disk 1GiB || false
        hyperve storage volume delete "${pool1}" v1
        hyperve storage delete "${pool1}"
    fi

    # Create a custom volume without any size property defined.
    hyperve storage volume create "${pool}" v1

    # Set a size on the custom volume.
    hyperve storage volume set "${pool}" v1 size 150MiB

    # Can't set the project's disk limit below the current aggregate count.
    ! hyperve project set p1 limits.disk 490MiB || false

    # Set the project's disk limit
    hyperve project set p1 limits.disk 550MiB

    # Can't update the project's disk limit below the current aggregate count.
    ! hyperve project set p1 limits.disk 490MiB || false

    # Changing profile or instance root device size or volume size above the
    # aggregate project's limit is not possible.
    ! hyperve profile device set default root size=300MiB || false
    ! hyperve config device set c2 root size 250MiB || false
    ! hyperve storage volume set "${pool}" v1 size 250MiB || false

    # Can't create a custom volume without specifying a size.
    ! hyperve storage volume create "${pool}" v2 || false

    # Disk limits can be updated if they stay within limits.
    hyperve project set p1 limits.disk 541MiB
    hyperve profile device set default root size=190MiB
    hyperve config device set c2 root size 200MiB

    # Can't upload an image if that would exceed the current quota.
    ! deps/import-busybox --project p1 --template start --alias otherimage || false

    # Can't export publish an instance as image if that would exceed the current
    # quota.
    ! hyperve publish c1 --alias=c1image || false

    # Run the following part of the test only against the dir or zfs backend,
    # since it on other backends it requires resize the rootfs to a value which is
    # too small for resize2fs.
    if [ "${HYPERVE_BACKEND}" = "dir" ] || [ "${HYPERVE_BACKEND}" = "zfs" ]; then
        # Add a remote HyperVE to be used as image server.
        # shellcheck disable=2039,3043
        local HYPERVE_REMOTE_DIR
        HYPERVE_REMOTE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
        chmod +x "${HYPERVE_REMOTE_DIR}"

        # Switch to default project to spawn new HyperVE server, and then switch back to p1.
        hyperve project switch default
        spawn_hyperve "${HYPERVE_REMOTE_DIR}" true
        hyperve project switch p1

        HYPERVE_REMOTE_ADDR=$(cat "${HYPERVE_REMOTE_DIR}/hyperve.addr")
        (HYPERVE_DIR=${HYPERVE_REMOTE_DIR} deps/import-busybox --alias remoteimage --template start --public)

        token="$(HYPERVE_DIR=${HYPERVE_REMOTE_DIR} hyperve config trust add foo -q)"
        hyperve remote add l2 "${HYPERVE_REMOTE_ADDR}" --accept-certificate --token "${token}"

        # Relax all constraints except the disk limits, which won't be enough for the
        # image to be downloaded.
        hyperve profile device set default root size=500KiB
        disk_usage="$(hyperve query /1.0/projects/p1/state | jq -r .resources.disk.usage)"
        hyperve project set p1 limits.disk "$((disk_usage + 102400))B"
        hyperve project unset p1 limits.containers
        hyperve project unset p1 limits.cpu
        hyperve project unset p1 limits.memory
        hyperve project unset p1 limits.processes

        # Can't download a remote image if that would exceed the current quota.
        ! hyperve init l2:remoteimage c3 || false
    fi

    hyperve storage volume delete "${pool}" v1
    hyperve delete c1
    hyperve delete c2
    hyperve image delete testimage
    hyperve profile delete unrestricted

    hyperve project switch default
    hyperve project delete p1

    # Start with clean project.
    hyperve project create p1
    hyperve project switch p1

    # Relaxing restricted.containers.lowlevel to 'allow' makes it possible set
    # low-level keys.
    hyperve project set p1 restricted.containers.lowlevel allow

    # Add a root device to the default profile of the project and import an image.
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile device add default root disk path="/" pool="${pool}"

    deps/import-busybox --project p1 --alias testimage

    # Create a couple of containers in the project.
    hyperve init testimage c1 -c limits.memory=1GiB
    hyperve init testimage c2 -c limits.memory=1GiB

    hyperve export c1
    hyperve delete c1

    # Configure a valid project memory limit.
    hyperve project set p1 limits.memory 1GiB

    # Can't import the backup as it would exceed the 1GiB project memory limit.
    ! hyperve import c1.tar.gz || false

    rm c1.tar.gz
    hyperve delete c2
    hyperve image delete testimage
    hyperve project switch default
    hyperve project delete p1

    if [ "${HYPERVE_BACKEND}" = "dir" ] || [ "${HYPERVE_BACKEND}" = "zfs" ]; then
        hyperve remote remove l2
        kill_hyperve "$HYPERVE_REMOTE_DIR"
    fi
}

# Set restrictions on projects.
test_projects_restrictions() {
    # Add a managed network.
    netManaged="inc$$"
    hyperve network create "${netManaged}"

    netUnmanaged="${netManaged}-unm"
    ip link add "${netUnmanaged}" type bridge

    # Create a project and switch to it
    hyperve project create p1 -c features.storage.volumes=false
    hyperve project switch p1

    # Check with restricted unset and restricted.devices.nic unset that managed & unmanaged networks are accessible.
    hyperve network list | grep -F "${netManaged}"
    hyperve network list | grep -F "${netUnmanaged}"
    hyperve network show "${netManaged}"
    hyperve network show "${netUnmanaged}"

    # Check with restricted unset and restricted.devices.nic=block that managed & unmanaged networks are accessible.
    hyperve project set p1 restricted.devices.nic=block
    hyperve network list | grep -F "${netManaged}"
    hyperve network list | grep -F "${netUnmanaged}"
    hyperve network show "${netManaged}"
    hyperve network show "${netUnmanaged}"

    # Check with restricted=true and restricted.devices.nic=block that managed & unmanaged networks are inaccessible.
    hyperve project set p1 restricted=true
    ! hyperve network list | grep -F "${netManaged}" || false
    ! hyperve network show "${netManaged}" || false
    ! hyperve network list | grep -F "${netUnmanaged}" || false
    ! hyperve network show "${netUnmanaged}" || false

    # Check with restricted=true and restricted.devices.nic=managed that managed networks are accessible and that
    # unmanaged networks are inaccessible.
    hyperve project set p1 restricted.devices.nic=managed
    hyperve network list | grep -F "${netManaged}"
    hyperve network show "${netManaged}"
    ! hyperve network list | grep -F "${netUnmanaged}" || false
    ! hyperve network show "${netUnmanaged}" || false

    # Check with restricted.devices.nic=allow and restricted.networks.access set to a network other than the existing
    # managed and unmanaged ones that they are inaccessible.
    hyperve project set p1 restricted.devices.nic=allow
    hyperve project set p1 restricted.networks.access=foo
    ! hyperve network list | grep -F "${netManaged}" || false
    ! hyperve network show "${netManaged}" || false
    ! hyperve network info "${netManaged}" || false

    ! hyperve network list | grep -F "${netUnmanaged}" || false
    ! hyperve network show "${netUnmanaged}" || false
    ! hyperve network info "${netUnmanaged}" || false

    ! hyperve network set "${netManaged}" user.foo=bah || false
    ! hyperve network get "${netManaged}" ipv4.address || false
    ! hyperve network info "${netManaged}" || false
    ! hyperve network delete "${netManaged}" || false

    ! hyperve profile device add default eth0 nic nictype=bridge parent=netManaged || false
    ! hyperve profile device add default eth0 nic nictype=bridge parent=netUnmanaged || false

    ip link delete "${netUnmanaged}"

    # Disable restrictions to allow devices to be added to profile.
    hyperve project unset p1 restricted.networks.access
    hyperve project set p1 restricted.devices.nic=managed
    hyperve project set p1 restricted=false

    # Add a root device to the default profile of the project and import an image.
    pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile device add default root disk path="/" pool="${pool}"

    deps/import-busybox --project p1 --alias testimage
    fingerprint="$(hyperve image list -c f --format json | jq -r .[0].fingerprint)"

    # Add a volume.
    hyperve storage volume create "${pool}" "v-proj$$"

    # Enable all restrictions.
    hyperve project set p1 restricted=true

    # Restricting image servers still allows local images and refuses other servers.
    hyperve project set p1 restricted.images.servers=images.example.net
    hyperve init testimage c1
    hyperve delete c1
    hyperve query -X POST "/1.0/instances?project=p1" -d '{\"name\":\"c1\",\"source\":{\"type\":\"image\",\"server\":\"https://other.example.net\",\"protocol\":\"simplestreams\",\"alias\":\"foo\"}}' 2>&1 | grep -F "Image server \"other.example.net\" isn't allowed in this project"
    hyperve project unset p1 restricted.images.servers

    # It's not possible to create nested containers.
    ! hyperve profile set default security.nesting=true || false
    ! hyperve init testimage c1 -c security.nesting=true || false

    # It's not possible to use forbidden low-level options
    ! hyperve profile set default "raw.idmap=both 0 0" || false
    ! hyperve init testimage c1 -c "raw.idmap=both 0 0" || false
    ! hyperve init testimage c1 -c volatile.uuid="foo" || false

    # It's not possible to create privileged containers.
    ! hyperve profile set default security.privileged=true || false
    ! hyperve init testimage c1 -c security.privileged=true || false

    # It's possible to create non-isolated containers.
    hyperve init testimage c1 -c security.idmap.isolated=false

    # It's not possible to change low-level options
    ! hyperve config set c1 "raw.idmap=both 0 0" || false
    ! hyperve config set c1 volatile.uuid="foo" || false

    # It's not possible to attach character devices.
    ! hyperve profile device add default tty unix-char path=/dev/ttyS0 || false
    ! hyperve config device add c1 tty unix-char path=/dev/ttyS0 || false

    # It's not possible to attach raw network devices.
    ! hyperve profile device add default eth0 nic nictype=p2p || false

    # It's not possible to attach non-managed disk devices.
    ! hyperve profile device add default testdir disk source="${TEST_DIR}" path=/mnt || false
    ! hyperve config device add c1 testdir disk source="${TEST_DIR}" path=/mnt || false

    # It's possible to attach managed network devices.
    hyperve profile device add default eth0 nic network="${netManaged}"

    # It's possible to attach disks backed by a pool.
    hyperve config device add c1 data disk pool="${pool}" path=/mnt source="v-proj$$"

    # It's not possible to set restricted.containers.nic to 'block' because
    # there's an instance using the managed network.
    ! hyperve project set p1 restricted.devices.nic=block || false

    # Relaxing restricted.containers.nic to 'allow' makes it possible to attach
    # raw network devices.
    hyperve project set p1 restricted.devices.nic=allow
    hyperve config device add c1 eth1 nic nictype=p2p

    # Relaxing restricted.containers.disk to 'allow' makes it possible to attach
    # non-managed disks.
    hyperve project set p1 restricted.devices.disk=allow
    hyperve config device add c1 testdir disk source="${TEST_DIR}" path=/foo

    # The autostart delay is a low-level key as it holds up the daemon startup.
    ! hyperve config set c1 boot.autostart.delay=10 || false

    # Relaxing restricted.containers.lowlevel to 'allow' makes it possible set
    # low-level keys.
    hyperve project set p1 restricted.containers.lowlevel=allow
    hyperve config set c1 "raw.idmap=both 0 0"
    hyperve config set c1 boot.autostart.delay=10

    hyperve delete c1

    # Setting restricted.containers.disk to 'block' allows only the root disk
    # device.
    hyperve project set p1 restricted.devices.disk=block
    ! hyperve profile device add default data disk pool="${pool}" path=/mnt source="v-proj$$" || false

    # Setting restricted.containers.nesting to 'allow' makes it possible to create
    # nested containers.
    hyperve project set p1 restricted.containers.nesting=allow
    hyperve init testimage c1 -c security.nesting=true

    # It's not possible to set restricted.containers.nesting back to 'block',
    # because there's an instance with security.nesting=true.
    ! hyperve project set p1 restricted.containers.nesting=block || false

    # Restrictions are only checked while the project is restricted.
    hyperve project set p1 restricted=false
    hyperve project set p1 restricted.containers.nesting=block
    hyperve project set p1 restricted.containers.nesting=allow
    hyperve project set p1 restricted=true

    hyperve delete c1

    # It's not possible to restrict a project holding an instance that conflicts
    # with the restrictions.
    hyperve project set p1 restricted=false
    hyperve init testimage c1 -c security.privileged=true
    ! hyperve project set p1 restricted=true || false
    hyperve delete c1
    hyperve project set p1 restricted=true

    # Setting restricted.containers.lowlevel to 'allow' makes it possible to set
    # low-level options.
    hyperve project set p1 restricted.containers.lowlevel=allow
    hyperve init testimage c1 -c "raw.idmap=both 0 0" || false

    # It's not possible to set restricted.containers.lowlevel back to 'block',
    # because there's an instance with raw.idmap set.
    ! hyperve project set p1 restricted.containers.lowlevel=block || false

    hyperve delete c1

    # Snapshots can be restored with restricted.containers.lowlevel set to
    # 'block' even though their server-generated volatile keys differ.
    hyperve project set p1 restricted.containers.lowlevel=block
    hyperve project set p1 restricted.snapshots=allow
    hyperve init testimage c1
    hyperve snapshot create c1 snap0
    hyperve start c1
    hyperve stop c1 --force
    hyperve snapshot restore c1 snap0
    hyperve snapshot restore c1 snap0
    hyperve delete c1

    # Restoring a snapshot with a low-level option is still refused.
    hyperve project set p1 restricted.containers.lowlevel=allow
    hyperve init testimage c1 -c "raw.idmap=both 0 0"
    hyperve snapshot create c1 snap0
    hyperve config unset c1 raw.idmap
    hyperve project set p1 restricted.containers.lowlevel=block
    ! hyperve snapshot restore c1 snap0 || false
    hyperve delete c1
    hyperve project unset p1 restricted.snapshots

    # Setting restricted.containers.privilege to 'allow' makes it possible to create
    # privileged containers.
    hyperve project set p1 restricted.containers.privilege=allow
    hyperve init testimage c1 -c security.privileged=true

    # It's not possible to set restricted.containers.privilege back to
    # 'unprivileged', because there's an instance with security.privileged=true.
    ! hyperve project set p1 restricted.containers.privilege=unprivileged || false

    # Test expected syscall interception behavior.
    ! hyperve config set c1 security.syscalls.intercept.mknod=true || false
    hyperve config set c1 security.syscalls.intercept.mknod=false
    hyperve project set p1 restricted.containers.interception=block
    ! hyperve config set c1 security.syscalls.intercept.mknod=true || false
    hyperve project set p1 restricted.containers.interception=allow
    hyperve config set c1 security.syscalls.intercept.mknod=true
    hyperve config set c1 security.syscalls.intercept.mount=true
    ! hyperve config set c1 security.syscalls.intercept.mount.allow=ext4 || false

    hyperve delete c1

    hyperve image delete testimage

    hyperve project switch default
    hyperve project delete p1

    hyperve network delete "${netManaged}"
    hyperve storage volume delete "${pool}" "v-proj$$"
}

# Test that the boot order of a project doesn't hold up other projects
test_projects_boot_order() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve project create p1 -c features.images=false -c features.profiles=false
    hyperve project create p2 -c features.images=false -c features.profiles=false

    hyperve launch testimage a --project p1 -c boot.autostart=true -c boot.autostart.priority=2 -c boot.autostart.delay=10
    hyperve launch testimage b --project p1 -c boot.autostart=true -c boot.autostart.priority=1
    hyperve launch testimage c --project p2 -c boot.autostart=true -c boot.autostart.priority=1

    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    started() {
        date -d "$(hyperve query "/1.0/instances/${1}?project=${2}" | jq -r .last_used_at)" +%s
    }

    # The delay applies within the project, not to the other one.
    [ "$(started b p1)" -ge "$(($(started a p1) + 10))" ]
    [ "$(started c p2)" -lt "$(started b p1)" ]

    hyperve delete -f a b --project p1
    hyperve delete -f c --project p2
    hyperve project delete p1
    hyperve project delete p2
}

# Test project state api
test_projects_usage() {
    # Set configuration on the default project
    hyperve project create test-usage \
        -c limits.cpu=5 \
        -c limits.memory=1GiB \
        -c limits.disk=10GiB \
        -c limits.networks=3 \
        -c limits.processes=40

    # Create a profile defining resource allocations
    hyperve profile show default --project default | hyperve profile edit default --project test-usage
    hyperve profile set default --project test-usage \
        limits.cpu=1 \
        limits.memory=512MiB \
        limits.processes=20
    hyperve profile device set default root size=300MiB --project test-usage

    # Spin up a container
    deps/import-busybox --project test-usage --alias testimage
    hyperve init testimage c1 --project test-usage
    hyperve project info test-usage

    hyperve project info test-usage --format csv | grep -q "CONTAINERS,UNLIMITED,1"
    hyperve project info test-usage --format csv | grep -q "CPU,5,1"
    hyperve project info test-usage --format csv | grep -qE "DISK,10.00GiB,30[0-9]\.[0-9]+MiB"
    hyperve project info test-usage --format csv | grep -q "INSTANCES,UNLIMITED,1"
    hyperve project info test-usage --format csv | grep -q "MEMORY,1.00GiB,512.00MiB"
    hyperve project info test-usage --format csv | grep -q "NETWORKS,3,0"
    hyperve project info test-usage --format csv | grep -q "PROCESSES,40,20"
    hyperve project info test-usage --format csv | grep -q "VIRTUAL-MACHINES,UNLIMITED,0"

    hyperve delete c1 --project test-usage
    hyperve image delete testimage --project test-usage
    hyperve project delete test-usage
}
