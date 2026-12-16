# nearlive_mixed_storage_move moves the c6 container between two cluster members with a near-live migration.
nearlive_mixed_storage_move() {
    # shellcheck disable=2039,3043
    local hyperveDir sharedPool localPool src dst marker vol

    hyperveDir="${1}"
    sharedPool="${2}"
    localPool="${3}"
    src="${4}"
    dst="${5}"
    marker="moved-from-${src}"

    # Write to the instance and to every volume just before the move, so the content can only have
    # made it across in the transfer that follows the last pre-copy snapshot.
    HYPERVE_DIR="${hyperveDir}" hyperve exec c6 -- sh -c "echo ${marker} > /root/marker"
    for vol in deplocal depshared regshared; do
        HYPERVE_DIR="${hyperveDir}" hyperve exec c6 -- sh -c "echo ${marker} > /mnt/${vol}/marker"
    done

    HYPERVE_DIR="${hyperveDir}" hyperve move c6 --target "${dst}" --stateless --refresh
    HYPERVE_DIR="${hyperveDir}" hyperve info c6 | grep -q "Location: ${dst}"
    HYPERVE_DIR="${hyperveDir}" hyperve info c6 | grep -q "Status: RUNNING"

    # The instance and every volume carry the content written just before the move.
    HYPERVE_DIR="${hyperveDir}" hyperve exec c6 -- cat /root/marker | grep -Fx "${marker}"
    for vol in deplocal depshared regshared; do
        HYPERVE_DIR="${hyperveDir}" hyperve exec c6 -- cat "/mnt/${vol}/marker" | grep -Fx "${marker}"
    done

    # All three volumes are still attached to the instance.
    for vol in deplocal depshared regshared; do
        HYPERVE_DIR="${hyperveDir}" hyperve config device get c6 "${vol}" path | grep -Fx "/mnt/${vol}"
    done

    # The dependent volume on local storage followed the instance.
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume list "${localPool}" --format csv --columns nL | grep -c "^deplocal,${dst}$")" = "1" ]

    # The volumes on shared storage stayed where they were and weren't duplicated.
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume list "${sharedPool}" --format csv --columns n | grep -c '^depshared$')" = "1" ]
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume list "${sharedPool}" --format csv --columns n | grep -c '^regshared$')" = "1" ]

    # The pre-copy snapshots and the temporary copy are gone.
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve query /1.0/instances/c6/snapshots | jq 'length')" = "0" ]
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume snapshot list "${localPool}" deplocal --format json | jq 'length')" = "0" ]
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume snapshot list "${sharedPool}" depshared --format json | jq 'length')" = "0" ]
    ! HYPERVE_DIR="${hyperveDir}" hyperve list --format csv --columns n | grep -q '^move-of-' || false
}

# nearlive_mixed_storage runs a near-live migration of a container carrying a dependent volume on
# local storage, a dependent volume on shared storage and a regular volume on shared storage, with
# its root disk on the given pool.
nearlive_mixed_storage() {
    # shellcheck disable=2039,3043
    local hyperveDir rootPool sharedPool localPool

    hyperveDir="${1}"
    rootPool="${2}"
    sharedPool="${3}"
    localPool="${4}"

    HYPERVE_DIR="${hyperveDir}" hyperve storage volume create "${localPool}" deplocal --target node1
    HYPERVE_DIR="${hyperveDir}" hyperve storage volume create "${sharedPool}" depshared
    HYPERVE_DIR="${hyperveDir}" hyperve storage volume create "${sharedPool}" regshared

    HYPERVE_DIR="${hyperveDir}" hyperve launch testimage c6 --target node1 --storage "${rootPool}"
    HYPERVE_DIR="${hyperveDir}" hyperve config set c6 boot.host_shutdown_timeout=1

    HYPERVE_DIR="${hyperveDir}" hyperve storage volume attach "${localPool}" deplocal c6 deplocal /mnt/deplocal
    HYPERVE_DIR="${hyperveDir}" hyperve config device set c6 deplocal dependent=true
    HYPERVE_DIR="${hyperveDir}" hyperve storage volume attach "${sharedPool}" depshared c6 depshared /mnt/depshared
    HYPERVE_DIR="${hyperveDir}" hyperve config device set c6 depshared dependent=true
    HYPERVE_DIR="${hyperveDir}" hyperve storage volume attach "${sharedPool}" regshared c6 regshared /mnt/regshared

    nearlive_mixed_storage_move "${hyperveDir}" "${sharedPool}" "${localPool}" node1 node2
    nearlive_mixed_storage_move "${hyperveDir}" "${sharedPool}" "${localPool}" node2 node1

    # Cleanup. The dependent volumes go away with the instance, the regular one doesn't.
    HYPERVE_DIR="${hyperveDir}" hyperve delete -f c6
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume list "${localPool}" --format csv --columns n | grep -c '^deplocal$')" = "0" ]
    [ "$(HYPERVE_DIR="${hyperveDir}" hyperve storage volume list "${sharedPool}" --format csv --columns n | grep -c '^depshared$')" = "0" ]
    HYPERVE_DIR="${hyperveDir}" hyperve storage volume delete "${sharedPool}" regshared
}

test_clustering_move() {
    # shellcheck disable=2039,3043,SC2034
    local HYPERVE_DIR

    setup_clustering_bridge
    prefix="inc$$"
    bridge="${prefix}"

    # The random storage backend is not supported in clustering tests,
    # since we need to have the same storage driver on all nodes, so use the driver chosen for the standalone pool.
    poolDriver=$(hyperve storage show "$(hyperve profile device get default root pool)" | awk '/^driver:/ {print $2}')

    setup_clustering_netns 1
    HYPERVE_ONE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_ONE_DIR}"
    ns1="${prefix}1"
    spawn_hyperve_and_bootstrap_cluster "${ns1}" "${bridge}" "${HYPERVE_ONE_DIR}" "${poolDriver}"

    # Add a newline at the end of each line. YAML as weird rules..
    cert=$(sed ':a;N;$!ba;s/\n/\n\n/g' "${HYPERVE_ONE_DIR}/cluster.crt")

    # Spawn a second node
    setup_clustering_netns 2
    HYPERVE_TWO_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_TWO_DIR}"
    ns2="${prefix}2"
    spawn_hyperve_and_join_cluster "${ns2}" "${bridge}" "${cert}" 2 1 "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}" "${poolDriver}"

    # Spawn a third node
    setup_clustering_netns 3
    HYPERVE_THREE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_THREE_DIR}"
    ns3="${prefix}3"
    spawn_hyperve_and_join_cluster "${ns3}" "${bridge}" "${cert}" 3 1 "${HYPERVE_THREE_DIR}" "${HYPERVE_ONE_DIR}" "${poolDriver}"

    ensure_import_testimage

    # Preparation
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group create foobar1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group assign node1 foobar1 default

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group create foobar2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group assign node2 foobar2 default

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group create foobar3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster group assign node3 foobar3 default

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c1 --target node1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c2 --target node2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c3 --target node3

    # Perform default move tests falling back to the built in logic of choosing the node
    # with the least number of instances when targeting a cluster group.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target node2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c1 | grep -q "Location: node1"

    # c1 can be moved within the same cluster group if it has multiple members
    current_location="$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c1 | jq -r '.location')"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@default
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c1 | jq -re ".location != \"$current_location\""
    current_location="$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c1 | jq -r '.location')"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@default
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c1 | jq -re ".location != \"$current_location\""

    # c1 cannot be moved within the same cluster group if it has a single member
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@foobar3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c1 | grep -q "Location: node3"
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@foobar3 || false

    # Perform standard move tests using the `scheduler.instance` cluster member setting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster set node2 scheduler.instance=group
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster set node3 scheduler.instance=manual

    # At this stage we have:
    # - node1 in group foobar1,default accepting all instances
    # - node2 in group foobar2,default accepting group-only targeting
    # - node3 in group foobar3,default accepting manual targeting only
    # - c1 is deployed on node1
    # - c2 is deployed on node2
    # - c3 is deployed on node3

    # c1 can be moved to node2 by group targeting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@foobar2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c1 | grep -q "Location: node2"

    # c2 can be moved to node1 by manual targeting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target=node1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c2 | grep -q "Location: node1"

    # c1 cannot be moved to node3 by group targeting.
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target=@foobar3 || false

    # c2 can be moved to node2 by manual targeting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target=node2

    # c3 can be moved to node1 by manual targeting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c3 --target=node1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c3 | grep -q "Location: node1"

    # c3 can be moved back to node by by manual targeting.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c3 --target=node3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c3 | grep -q "Location: node3"

    # Clean up
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster unset node2 scheduler.instance
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve cluster unset node3 scheduler.instance
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target node1

    # Perform extended scheduler tests involving the `instance.placement.scriptlet` global setting.
    # Start by statically targeting node3 (index 0).
    cat << EOF | HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set instances.placement.scriptlet=-
def instance_placement(request, candidate_members):
        if request.reason != "relocation":
                return "Expecting reason relocation"

        # Set statically target to 1st member.
        candidate_names = sorted([candidate.server_name for candidate in candidate_members])
        set_target(candidate_names[0])

        return
EOF

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c1 | grep -q "Location: node3"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target @foobar3
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c2 | grep -q "Location: node3"

    # Ensure that setting an invalid target causes the error to be raised.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target node2

    cat << EOF | HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set instances.placement.scriptlet=-
def instance_placement(request, candidate_members):
        # Set invalid member target.
        result = set_target("foo")
        log_warn("Setting invalid member target result: ", result)

        return
EOF

    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar1 || false

    # If the scriptlet produces a runtime error, the move fails.
    cat << EOF | HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set instances.placement.scriptlet=-
def instance_placement(request, candidate_members):
        # Try to access an invalid index (non existing member)
        log_info("Accessing invalid field ", candidate_members[42])

        return
EOF

    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar2 || false

    # If the scriptlet intentionally runs into an error, the move fails.
    cat << EOF | HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set instances.placement.scriptlet=-
def instance_placement(request, candidate_members):
        log_error("instance placement not allowed") # Log placement error.

        fail("Instance not allowed") # Fail to prevent instance creation.
EOF

    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar2 || false

    # Cleanup
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config unset instances.placement.scriptlet

    # Perform cross-project move tests.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create proj1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c5 --target node1

    # A project change requested alongside a member change must apply both.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c5 --target node2 --target-project proj1
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c5 || false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve --project proj1 info c5 | grep -q "Location: node2"

    # The same in the other direction, targeting a cluster group.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve --project proj1 move c5 --target @foobar3 --target-project default
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve --project proj1 info c5 || false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c5 | grep -q "Location: node3"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config get c5 volatile.cluster.group | grep -Fx "foobar3"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c5
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete proj1

    # A live project change needs a target member and an unchanged device set.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create sameprofiles -c features.profiles=false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create ownprofiles
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve launch testimage c6 --target node1

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c6 --target-project sameprofiles 2>&1 | grep -q "Live project changes require the instance be moved to another cluster member"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c6 --target node2 --target-project ownprofiles 2>&1 | grep -q "which a live migration can't apply"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c6
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete ownprofiles
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete sameprofiles

    # A dependent volume follows the instance across members and projects.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create depproject
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume create data depvol --target node1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage c7 --target node1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config device add c7 dsk disk pool=data source=depvol path=/mnt dependent=true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c7 --target node2 --target-project depproject
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c7 --project depproject | grep -q "Location: node2"
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume show data depvol --project depproject > /dev/null # Verify the volume moved.
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume show data depvol > /dev/null 2>&1 || false      # Verify it left the source project.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c7 --project depproject
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete depproject

    # Perform near-live migration tests.
    if [ "${poolDriver}" = "zfs" ] || [ "${poolDriver}" = "btrfs" ]; then
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve launch testimage c4 --target node1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set c4 boot.host_shutdown_timeout=1

        # --refresh can be called only with --stateless.
        ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node2 --refresh || false

        # c4 can be moved to node2 while running.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- sh -c "echo to-node2 > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node2 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Location: node2"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Status: RUNNING"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- cat /root/marker | grep -Fx "to-node2"

        # The pre-copy snapshots and the temporary copy are gone.
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c4/snapshots | jq 'length')" = "0" ]
        ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve list --format csv --columns n | grep -q '^move-of-' || false

        # Existing snapshots are carried over.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve snapshot create c4 snap0
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- sh -c "echo to-node1 > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node1 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Location: node1"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Status: RUNNING"

        # The file written after the snapshot came across too.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- cat /root/marker | grep -Fx "to-node1"
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c4/snapshots | jq 'length')" = "1" ]
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c4/snapshots | jq -re '.[0] | endswith("/snap0")'

        # The snapshot, now a received one, keeps following the instance on later moves.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- sh -c "echo to-node2-again > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node2 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Location: node2"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- cat /root/marker | grep -Fx "to-node2-again"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- sh -c "echo to-node1-again > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node1 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Location: node1"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- cat /root/marker | grep -Fx "to-node1-again"
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve query /1.0/instances/c4/snapshots | jq 'length')" = "1" ]

        # A stopped container falls back to a regular migration.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c4 -- sh -c "echo stopped-move > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve stop -f c4
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c4 --target node2 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Location: node2"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c4 | grep -q "Status: STOPPED"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve file pull c4/root/marker - | grep -Fx "stopped-move"

        # Dependent volumes are moved along with the instance.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve launch testimage c5 --target node1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config set c5 boot.host_shutdown_timeout=1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume create data vol1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume attach data vol1 c5 vol1 /mnt/vol1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config device set c5 vol1 dependent=true

        # A dependent volume on local storage is transferred along with the instance.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- sh -c "echo to-node2 > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- sh -c "echo to-node2 > /mnt/vol1/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c5 --target node2 --stateless --refresh
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c5 | grep -q "Location: node2"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve info c5 | grep -q "Status: RUNNING"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- cat /root/marker | grep -Fx "to-node2"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- cat /mnt/vol1/marker | grep -Fx "to-node2"

        # The volume followed the instance, and is gone from node1.
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume list data --format csv --columns nL | grep -c '^vol1,node2$')" = "1" ]
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume snapshot list data vol1 --format json | jq 'length')" = "0" ]

        # And it moves back the same way.
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- sh -c "echo to-node1 > /root/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- sh -c "echo to-node1 > /mnt/vol1/marker"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c5 --target node1 --stateless --refresh
        [ "$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume list data --format csv --columns nL | grep -c '^vol1,node1$')" = "1" ]
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- cat /root/marker | grep -Fx "to-node1"
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve exec c5 -- cat /mnt/vol1/marker | grep -Fx "to-node1"

        # Cleanup
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c4
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config device remove c5 vol1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage volume delete data vol1
        HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c5
    fi

    # Perform near-live migration tests mixing local and shared storage.
    if [ "${poolDriver}" = "ceph" ] || [ "${poolDriver}" = "linstor" ]; then
        # The volumes on local storage need a driver that supports near-live migration, so dir and
        # lvm can't be used for them.
        localPoolDriver=""
        if storage_backend_available btrfs; then
            localPoolDriver="btrfs"
        elif storage_backend_available zfs; then
            localPoolDriver="zfs"
        fi

        if [ -z "${localPoolDriver}" ]; then
            echo "==> SKIP: mixed storage near-live migration tests require btrfs or zfs"
        else
            localPoolConfigOne="size=1GiB"
            localPoolConfigTwo="size=1GiB"
            localPoolConfigThree="size=1GiB"
            if [ "${localPoolDriver}" = "zfs" ]; then
                localPoolConfigOne="${localPoolConfigOne} zfs.pool_name=nearlive-$(basename "${TEST_DIR}")-${ns1}"
                localPoolConfigTwo="${localPoolConfigTwo} zfs.pool_name=nearlive-$(basename "${TEST_DIR}")-${ns2}"
                localPoolConfigThree="${localPoolConfigThree} zfs.pool_name=nearlive-$(basename "${TEST_DIR}")-${ns3}"
            fi

            # The pool has to be defined on every member before it can be created.
            # shellcheck disable=SC2086
            HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage create nearlive "${localPoolDriver}" ${localPoolConfigOne} --target node1
            # shellcheck disable=SC2086
            HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage create nearlive "${localPoolDriver}" ${localPoolConfigTwo} --target node2
            # shellcheck disable=SC2086
            HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage create nearlive "${localPoolDriver}" ${localPoolConfigThree} --target node3
            HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage create nearlive "${localPoolDriver}"

            # An instance on shared storage, with its dependent volumes split across both.
            nearlive_mixed_storage "${HYPERVE_ONE_DIR}" data data nearlive

            # The same instance on local storage.
            nearlive_mixed_storage "${HYPERVE_ONE_DIR}" nearlive data nearlive

            HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve storage delete nearlive
        fi
    fi

    # Perform project restriction tests.
    # At this stage we have:
    # - node1 in group foobar1,default
    # - node2 in group foobar2,default
    # - node3 in group foobar3,default
    # - c1 is deployed on node1
    # - c2 is deployed on node2
    # - c3 is deployed on node3
    # - default project restricted to cluster groups foobar1,foobar2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project set default restricted=true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project set default restricted.cluster.groups=foobar1,foobar2

    # Moving to a node that is not a member of foobar1 or foobar2 will fail.
    # The same applies for an unlisted group
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target @foobar3 || false
    ! HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target node3 || false

    # Moving instances in between the restricted groups
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c1 --target node2
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c2 --target @foobar1
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move c3 --target node1

    # Cleanup
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f c1 c2 c3

    HYPERVE_DIR="${HYPERVE_THREE_DIR}" hyperve admin shutdown
    HYPERVE_DIR="${HYPERVE_TWO_DIR}" hyperve admin shutdown
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve admin shutdown
    sleep 0.5
    rm -f "${HYPERVE_THREE_DIR}/unix.socket"
    rm -f "${HYPERVE_TWO_DIR}/unix.socket"
    rm -f "${HYPERVE_ONE_DIR}/unix.socket"

    teardown_clustering_netns
    teardown_clustering_bridge

    kill_hyperve "${HYPERVE_ONE_DIR}"
    kill_hyperve "${HYPERVE_TWO_DIR}"
    kill_hyperve "${HYPERVE_THREE_DIR}"
}
