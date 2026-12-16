test_container_move() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    pool=$(hyperve profile device get default root pool)
    pool2="test-pool"
    image="testimage"
    project="test-project"
    profile="test-profile"

    # Setup.
    hyperve project create "${project}"
    if [ "${hyperve_backend}" = "linstor" ]; then
        hyperve storage create "${pool2}" "${hyperve_backend}" linstor.resource_group.place_count=1
    elif [ "$hyperve_backend" = "truenas" ]; then
        hyperve storage create "${pool2}" "${hyperve_backend}" "$(truenas_source)/$(uuidgen)" "$(truenas_config)" "$(truenas_allow_insecure)" "$(truenas_api_key)"
    else
        hyperve storage create "${pool2}" "${hyperve_backend}"
    fi

    hyperve profile create "${profile}" --project "${project}"
    hyperve profile device add "${profile}" root disk pool="${pool2}" path=/ --project "${project}"

    # Move to different project with same profile (root disk device and profile are retained).
    hyperve init "${image}" c1
    hyperve move c1 --target-project "${project}"
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c1" ]                          # Verify new project.
    [ "$(hyperve config device get c1 root pool --project ${project})" = "${pool}" ]                  # Verify same pool (new local device).
    [ "$(hyperve ls --project "${project}" -c nP -f csv | awk -F, '/c1/ { print $2 }')" = "default" ] # Verify profile is retained.
    hyperve delete -f c1 --project "${project}"

    # Move to different project with no profiles (root disk device is retained).
    hyperve init "${image}" c2
    hyperve move c2 --target-project "${project}" --no-profiles
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c2" ]                   # Verify new project.
    [ "$(hyperve config device get c2 root pool --project ${project})" = "${pool}" ]           # Verify same pool (new local device).
    [ "$(hyperve ls --project "${project}" -c nP -f csv | awk -F, '/c2/ { print $2 }')" = "" ] # Verify no profiles are applied.
    hyperve delete -f c2 --project "${project}"

    # Move to different project with new profiles (root disk device is retained).
    hyperve init "${image}" c3
    hyperve move c3 --target-project "${project}" --profile "${profile}"
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c3" ]         # Verify new project.
    [ "$(hyperve config device get c3 root pool --project ${project})" = "${pool}" ] # Verify same pool (new local device).
    hyperve config show c3 -e --project "${project}" | grep -- "- ${profile}"        # Verify new profile.
    hyperve delete -f c3 --project "${project}"

    # Move to different project with non-existing profile.
    hyperve init "${image}" c4
    ! hyperve move c4 --target-project "${project}" --profile invalid # Err: Profile not found in target project
    hyperve delete -f c4

    # Move to different storage pool.
    hyperve init "${image}" c5
    hyperve move c5 --storage "${pool2}"
    [ "$(hyperve ls --format csv --columns n)" = "c5" ]          # Verify same project.
    [ "$(hyperve config device get c5 root pool)" = "${pool2}" ] # Verify new pool.
    hyperve delete -f c5

    # Move to different project and storage pool.
    hyperve init "${image}" c6
    hyperve move c6 --target-project "${project}" --storage "${pool2}"
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c6" ]          # Verify new project.
    [ "$(hyperve config device get c6 root pool --project ${project})" = "${pool2}" ] # Verify new pool.
    hyperve delete -f c6 --project "${project}"

    # Move to different project and overwrite storage pool using device entry.
    hyperve init "${image}" c7 --storage "${pool}" --no-profiles
    hyperve move c7 --target-project "${project}" --device "root,pool=${pool2}"
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c7" ]          # Verify new project.
    [ "$(hyperve config device get c7 root pool --project ${project})" = "${pool2}" ] # Verify new pool.
    hyperve delete -f c7 --project "${project}"

    # Move to different project and apply config entry.
    hyperve init "${image}" c8
    hyperve move c8 --target-project "${project}" --config user.test=success
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c8" ]  # Verify new project.
    [ "$(hyperve config get c8 user.test --project ${project})" = "success" ] # Verify new local config entry.
    hyperve delete -f c8 --project "${project}"

    # An attached custom volume can't follow the instance into another volume project.
    hyperve storage volume create "${pool}" vol1
    hyperve init "${image}" c20
    hyperve config device add c20 d1 disk pool="${pool}" source=vol1 path=/mnt
    ! hyperve move c20 --target-project "${project}" || false # Err: volume isn't available in the target project
    hyperve config device remove c20 d1
    hyperve move c20 --target-project "${project}"
    [ "$(hyperve ls --project ${project} --format csv --columns n)" = "c20" ] # Verify new project.
    hyperve delete -f c20 --project "${project}"

    # It can when both projects share the default volume project.
    hyperve project create novolproject -c features.storage.volumes=false
    hyperve init "${image}" c21
    hyperve config device add c21 d1 disk pool="${pool}" source=vol1 path=/mnt
    hyperve move c21 --target-project novolproject
    hyperve storage volume show "${pool}" vol1 --project novolproject > /dev/null # Verify same volume.
    hyperve start c21 --project novolproject
    hyperve delete -f c21 --project novolproject
    hyperve project delete novolproject
    hyperve storage volume delete "${pool}" vol1

    # An instance with backups can't change project.
    hyperve init "${image}" c22
    hyperve query -X POST --wait -d '{\"name\":\"bak0\"}' /1.0/instances/c22/backups
    ! hyperve move c22 --target-project "${project}" || false # Err: Instances with backups cannot be moved
    hyperve delete -f c22

    # A dependent volume follows the instance into a project with its own volumes.
    hyperve storage volume create "${pool}" dvol
    hyperve init "${image}" c24
    hyperve config device add c24 dsk disk pool="${pool}" source=dvol path=/mnt dependent=true
    hyperve move c24 --target-project "${project}"
    hyperve storage volume show "${pool}" dvol --project "${project}" > /dev/null # Verify the volume moved.
    ! hyperve storage volume show "${pool}" dvol > /dev/null 2>&1 || false        # Verify it left the source project.
    hyperve start c24 --project "${project}"
    hyperve stop -f c24 --project "${project}"
    hyperve delete -f c24 --project "${project}"

    # It can't when both projects share their storage volumes.
    hyperve project create sharedvolumes -c features.storage.volumes=false
    hyperve storage volume create "${pool}" dvol2
    hyperve init "${image}" c25
    hyperve config device add c25 dsk disk pool="${pool}" source=dvol2 path=/mnt dependent=true
    hyperve move c25 --target-project sharedvolumes 2>&1 | grep -q "as both projects share their storage volumes"
    hyperve delete -f c25
    hyperve project delete sharedvolumes

    # A live project change needs a cluster and a target member.
    hyperve launch "${image}" c23
    hyperve move c23 --target-project "${project}" 2>&1 | grep -q "Live project changes aren't supported on standalone systems"
    hyperve move c23 --target-project "${project}" --stateless 2>&1 | grep -q "Instance must be stopped for a stateless move across projects"
    hyperve delete -f c23

    # Near-live migration.
    hyperve launch "${image}" c9
    hyperve config set c9 boot.host_shutdown_timeout=1

    # --refresh can be called only with --stateless.
    ! hyperve move c9 --target-project "${project}" --refresh || false
    hyperve query -X POST -d '{\"migration\": true, \"live\": true, \"refresh\": true}' /1.0/instances/c9 2>&1 | grep -q "Refresh migration can't be used with a stateful migration"

    # A local rename can't be performed as near-live migration.
    ! hyperve move c9 c10 --stateless --refresh || false

    # A running container can't change project, name or storage pool.
    ! hyperve move c9 --target-project "${project}" --stateless --refresh || false
    ! hyperve move c9 --storage "${pool2}" --stateless --refresh || false

    # The evacuation mode is a valid instance configuration value.
    hyperve config set c9 cluster.evacuate=refresh-migrate

    hyperve delete -f c9

    hyperve profile delete "${profile}" --project "${project}"
    hyperve storage delete "${pool2}"
    hyperve project delete "${project}"
}
