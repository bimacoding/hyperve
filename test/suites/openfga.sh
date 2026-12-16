test_openfga() {
    if ! command -v openfga > /dev/null 2>&1 || ! command -v fga > /dev/null 2>&1; then
        echo "==> SKIP: Missing OpenFGA"
        return
    fi

    hyperve config set core.https_address "${HYPERVE_ADDR}"
    ensure_has_localhost_remote "${HYPERVE_ADDR}"
    ensure_import_testimage

    # Run OIDC server.
    spawn_oidc
    set_oidc user1

    hyperve config set "oidc.issuer=http://127.0.0.1:$(cat "${TEST_DIR}/oidc.port")/"
    hyperve config set "oidc.client.id=device"

    BROWSER=curl hyperve remote add --accept-certificate oidc-openfga "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info oidc-openfga: | grep ^auth_user_name | sed "s/.*: //g")" = "user1" ]

    # Run the openfga server.
    run_openfga

    # Create store and get store ID.
    OPENFGA_STORE_ID="$(fga store create --name "test" | jq -r '.store.id')"

    # Configure OpenFGA in HyperVE.
    hyperve config set "authorization.openfga.api.url=$(fga_address)"
    hyperve config set "authorization.openfga.api.token=$(fga_token)"
    hyperve config set "authorization.openfga.store.id=${OPENFGA_STORE_ID}"
    hyperve config set "authorization.client.oidc=openfga"

    # Wait for initial connection to OpenFGA.
    sleep 1s

    echo "==> Checking permissions for unknown user..."
    user_is_not_server_admin
    user_is_not_server_operator
    user_is_not_server_viewer
    user_is_not_project_admin
    user_is_not_project_operator

    # Give the user the `admin` entitlement on `server:hyperve`.
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 admin server:hyperve

    echo "==> Checking permissions for server admin..."
    user_is_server_admin
    user_is_server_operator
    user_is_project_admin
    user_is_project_operator

    # Give the user the `operator` entitlement on `server:hyperve`.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 admin server:hyperve
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator server:hyperve

    echo "==> Checking permissions for server operator..."
    user_is_not_server_admin
    user_is_server_operator
    user_is_not_project_admin
    user_is_project_operator

    # Give the user the `admin` entitlement on `project:default`.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator server:hyperve
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 admin project:default

    echo "==> Checking permissions for project admin..."
    user_is_not_server_admin
    user_is_not_server_operator
    user_is_project_admin
    user_is_project_operator

    # Give the user the `operator` entitlement on `project:default`.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 admin project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default

    echo "==> Checking permissions for project operator..."
    user_is_not_server_admin
    user_is_not_server_operator
    user_is_not_project_admin
    user_is_project_operator
    user_can_view_inherited_storage_volume
    user_cannot_read_bucket_keys

    # Shared networks need OVN for features.networks projects.
    if command -v ovn-nbctl > /dev/null 2>&1 && ovn-nbctl --timeout=10 show > /dev/null 2>&1; then
        user_can_view_shared_network
    else
        echo "==> SKIP: OVN not available, skipping shared network test"
    fi

    # Create an instance for testing the "instance -> user" relation.
    hyperve launch testimage user-foo

    # Change permission to "user" for instance "user-foo"
    # We need to do this after the instance is created, otherwise the instance tuple won't exist in OpenFGA.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 user instance:default/user-foo

    echo "==> Checking permissions for instance user..."
    user_is_instance_user user-foo # Pass instance name into test as we don't have permission to create one.
    hyperve delete user-foo --force  # Must clean this up now as subsequent tests assume a clean project.
    user_is_not_server_admin
    user_is_not_server_operator
    user_is_not_project_admin
    user_is_not_project_operator

    echo "==> Checking security tags..."
    fga_tuple_count() {
        fga tuple read --store-id "${OPENFGA_STORE_ID}" "${@}" | jq '.tuples | length'
    }

    # Invalid tags are rejected.
    ! hyperve init testimage tagged-foo -c security.tags="Bad Tag" || false
    ! hyperve init testimage tagged-foo -c security.tags="foo,foo" || false

    # Tags are exposed on creation.
    hyperve init testimage tagged-foo -c security.tags=foo,bar
    [ "$(fga_tuple_count --object instance:default/tagged-foo --relation tag)" = "2" ]
    [ "$(fga_tuple_count --user security_tag:foo --relation tag --object instance:default/tagged-foo)" = "1" ]
    [ "$(fga_tuple_count --user security_tag:bar --relation tag --object instance:default/tagged-foo)" = "1" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:foo)" = "1" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:bar)" = "1" ]

    # Tags are updated and unused ones pruned.
    hyperve config set tagged-foo security.tags=foo,baz
    [ "$(fga_tuple_count --object instance:default/tagged-foo --relation tag)" = "2" ]
    [ "$(fga_tuple_count --user security_tag:bar --relation tag --object instance:default/tagged-foo)" = "0" ]
    [ "$(fga_tuple_count --user security_tag:baz --relation tag --object instance:default/tagged-foo)" = "1" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:bar)" = "0" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:baz)" = "1" ]

    # Tags follow renames.
    hyperve rename tagged-foo tagged-bar
    [ "$(fga_tuple_count --object instance:default/tagged-foo --relation tag)" = "0" ]
    [ "$(fga_tuple_count --object instance:default/tagged-bar --relation tag)" = "2" ]

    # Tags are removed on unset.
    hyperve config unset tagged-bar security.tags
    [ "$(fga_tuple_count --object instance:default/tagged-bar --relation tag)" = "0" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:foo)" = "0" ]

    # Tags coming from profiles are included and follow profile updates.
    hyperve profile create tagged
    hyperve profile set tagged security.tags=prof
    hyperve profile add tagged-bar tagged
    [ "$(fga_tuple_count --user security_tag:prof --relation tag --object instance:default/tagged-bar)" = "1" ]
    hyperve profile set tagged security.tags=prof2
    [ "$(fga_tuple_count --user security_tag:prof --relation tag --object instance:default/tagged-bar)" = "0" ]
    [ "$(fga_tuple_count --user security_tag:prof2 --relation tag --object instance:default/tagged-bar)" = "1" ]
    hyperve profile remove tagged-bar tagged
    [ "$(fga_tuple_count --object instance:default/tagged-bar --relation tag)" = "0" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:prof2)" = "0" ]
    hyperve profile delete tagged

    # Tags are removed on deletion.
    hyperve config set tagged-bar security.tags=foo
    hyperve delete tagged-bar
    [ "$(fga_tuple_count --object instance:default/tagged-bar --relation tag)" = "0" ]
    [ "$(fga_tuple_count --user server:hyperve --relation server --object security_tag:foo)" = "0" ]

    # Unset config keys.
    kill_oidc
    hyperve config unset oidc.issuer
    hyperve config unset oidc.client.id
    hyperve config unset authorization.openfga.api.url
    hyperve config unset authorization.openfga.api.token
    hyperve config unset authorization.openfga.store.id
    hyperve remote remove oidc-openfga

    shutdown_openfga
}

user_is_not_server_viewer() {
    # Should still be able to list certificates.
    [ "$(hyperve config trust list oidc-openfga: -f csv -cf | wc -l)" = 0 ]

    # Cannot see any config.
    ! hyperve info oidc-openfga: | grep -Fq 'core.https_address' || false
}

user_is_not_server_admin() {
    # Can always see server info (type-bound public access https://openfga.dev/docs/modeling/public-access).
    hyperve info oidc-openfga: > /dev/null

    # Cannot set any config.
    ! hyperve config set oidc-openfga: core.proxy_https=https://example.com || false

    # Should still be able to list storage pools but not be able to see any storage pool config or delete.
    [ "$(hyperve storage list oidc-openfga: -f csv | wc -l)" = 1 ]
    hyperve storage create test-pool dir
    ! hyperve storage set oidc-openfga:test-pool rsync.compression=true || false
    ! hyperve storage show oidc-openfga:test-pool | grep -Fq 'source:' || false
    ! hyperve storage delete oidc-openfga:test-pool || false
    hyperve storage delete test-pool

    # Should not be able to create a storage pool.
    ! hyperve storage create oidc-openfga:test dir || false
}

user_is_not_server_operator() {
    # Should not be able to create a project.
    ! hyperve project create oidc-openfga:new-project || false
}

user_is_server_admin() {
    # Should be able to see server config.
    hyperve info oidc-openfga: | grep -Fq 'core.https_address'

    # Should be able to add/remove certificates.
    gen_cert openfga-test
    test_cert_fingerprint="$(cert_fingerprint "${HYPERVE_CONF}/openfga-test.crt")"
    certificate_add_token="$(hyperve config trust add oidc-openfga:test --quiet)"
    mv "${HYPERVE_CONF}/client.crt" "${HYPERVE_CONF}/client.crt.bak"
    mv "${HYPERVE_CONF}/client.key" "${HYPERVE_CONF}/client.key.bak"
    mv "${HYPERVE_CONF}/openfga-test.crt" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/openfga-test.key" "${HYPERVE_CONF}/client.key"
    hyperve remote add test-remote "${certificate_add_token}"
    mv "${HYPERVE_CONF}/client.crt.bak" "${HYPERVE_CONF}/client.crt"
    mv "${HYPERVE_CONF}/client.key.bak" "${HYPERVE_CONF}/client.key"
    hyperve config trust remove "oidc-openfga:${test_cert_fingerprint}"
    hyperve remote remove test-remote

    # Should be able to create/edit/delete a storage pool.
    hyperve storage create oidc-openfga:test-pool dir
    hyperve storage set oidc-openfga:test-pool rsync.compression=true
    hyperve storage show oidc-openfga:test-pool | grep -Fq 'rsync.compression:'
    hyperve storage delete oidc-openfga:test-pool
}

user_is_server_operator() {
    # Should be able to see projects.
    hyperve project list oidc-openfga: -f csv | grep -Fq 'default'

    # Should be able to create/edit/delete resources within a project.
    hyperve init --empty oidc-openfga:foo
    hyperve delete oidc-openfga:foo
}

user_is_project_admin() {
    hyperve project set oidc-openfga:default user.foo bar
    hyperve project unset oidc-openfga:default user.foo
}

user_is_not_project_admin() {
    ! hyperve project set oidc-openfga:default user.foo bar || false
    ! hyperve project unset oidc-openfga:default user.foo || false
}

user_is_project_operator() {
    # Should be able to create/edit/delete project level resources
    hyperve profile create oidc-openfga:test-profile
    hyperve profile device add oidc-openfga:test-profile eth0 none
    hyperve profile delete oidc-openfga:test-profile
    hyperve network create oidc-openfga:test-network
    hyperve network set oidc-openfga:test-network bridge.mtu=1500
    hyperve network delete oidc-openfga:test-network
    hyperve network acl create oidc-openfga:test-network-acl
    hyperve network acl delete oidc-openfga:test-network-acl
    hyperve network zone create oidc-openfga:test-network-zone
    hyperve network zone delete oidc-openfga:test-network-zone
    pool_name="$(hyperve storage list oidc-openfga: -f csv | cut -d, -f1)"
    hyperve storage volume create "oidc-openfga:${pool_name}" test-volume
    hyperve storage volume delete "oidc-openfga:${pool_name}" test-volume
    hyperve launch testimage oidc-openfga:operator-foo
    INC_LOCAL='' hyperve_remote exec oidc-openfga:operator-foo -- echo "bar"
    hyperve delete oidc-openfga:operator-foo --force
}

user_can_view_inherited_storage_volume() {
    project_name="openfga-inherited-volume"
    pool_name="$(hyperve storage list oidc-openfga: -f csv | cut -d, -f1)"
    volume_name="openfga-inherited-volume"

    hyperve project create "${project_name}" -c features.storage.volumes=false
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator "project:${project_name}"
    hyperve storage volume create "oidc-openfga:${pool_name}" "${volume_name}"

    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 viewer project:default
    hyperve storage volume show "oidc-openfga:${pool_name}" "${volume_name}" --project "${project_name}"
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 viewer project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default

    hyperve storage volume delete "oidc-openfga:${pool_name}" "${volume_name}"
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator "project:${project_name}"
    hyperve project delete "${project_name}"
}

# GHSA-x8gj-2q73-qr6j and GHSA-pf5w-m8m6-5265: a client that can view a bucket but
# not edit it must not learn the bucket's S3 keys, neither from the key endpoints
# nor embedded in a recursive bucket response. Needs a fine-grained authorizer, so
# it lives here rather than in the TLS-only security_regression suite.
user_cannot_read_bucket_keys() {
    bucket_pool="openfga-bucket-pool"
    bucket_name="openfga-bucket"
    bucket_key="openfga-key"
    bucket_secret="openfgabucketsecretkey00"

    # Buckets need a real filesystem, so back a dir pool with a loop device + ext4.
    loop_file_1=""
    loop_device_1=""
    configure_loop_device loop_file_1 loop_device_1
    mkfs.ext4 "${loop_device_1}"
    bucket_mnt="${TEST_DIR}/openfga-bucket-mnt"
    mkdir "${bucket_mnt}"
    mount "${loop_device_1}" "${bucket_mnt}"
    losetup -d "${loop_device_1}"
    mkdir "${bucket_mnt}/s3"
    hyperve storage create "${bucket_pool}" dir "source=${bucket_mnt}/s3"
    hyperve config set core.storage_buckets_address "127.0.0.1:$(local_tcp_port)"

    hyperve storage bucket create "${bucket_pool}" "${bucket_name}"
    hyperve storage bucket key create "${bucket_pool}" "${bucket_name}" "${bucket_key}" --secret-key="${bucket_secret}" > /dev/null

    # Make user1 a project viewer: can_view but not can_edit on the bucket.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 viewer project:default

    # The viewer can see the bucket itself...
    hyperve storage bucket show "oidc-openfga:${bucket_pool}" "${bucket_name}" > /dev/null

    # ...but GHSA-x8gj-2q73-qr6j: the key endpoints require can_edit and are refused.
    ! hyperve query "oidc-openfga:/1.0/storage-pools/${bucket_pool}/buckets/${bucket_name}/keys?recursion=1" > /dev/null 2>&1 || false
    ! hyperve query "oidc-openfga:/1.0/storage-pools/${bucket_pool}/buckets/${bucket_name}/keys/${bucket_key}" > /dev/null 2>&1 || false

    # ...and GHSA-pf5w-m8m6-5265: the recursive bucket view no longer embeds the S3
    # keys for a non-editor, so the secret key must be absent from it.
    ! hyperve query "oidc-openfga:/1.0/storage-pools/${bucket_pool}/buckets/${bucket_name}?recursion=1" | grep -qF "${bucket_secret}" || false

    # Sanity: an operator (can_edit) does receive the key through recursion, proving
    # the above is the credential being withheld and not an unrelated failure.
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 viewer project:default
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default
    hyperve query "oidc-openfga:/1.0/storage-pools/${bucket_pool}/buckets/${bucket_name}?recursion=1" | grep -qF "${bucket_secret}"

    hyperve storage bucket delete "${bucket_pool}" "${bucket_name}"
    hyperve config unset core.storage_buckets_address
    hyperve storage delete "${bucket_pool}"
    umount "${bucket_mnt}"
    deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
}

user_can_view_shared_network() {
    project_name="openfga-shared-network"
    network_name="openfga-net"

    # Create the network and a restricted project sharing it.
    hyperve network create "${network_name}"
    hyperve project create "${project_name}" -c features.networks=true -c restricted=true -c "restricted.networks.access=${network_name}"

    # Make the user an operator of the new project with no access to the default project.
    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator "project:${project_name}"
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default

    # Shared network is visible but read-only.
    [ "$(fga query check --store-id "${OPENFGA_STORE_ID}" user:user1 can_view "network:default/${network_name}" | jq -r '.allowed')" = "true" ]
    [ "$(fga query check --store-id "${OPENFGA_STORE_ID}" user:user1 can_edit "network:default/${network_name}" | jq -r '.allowed')" = "false" ]
    hyperve network list oidc-openfga: --project "${project_name}" -f csv | grep -F "${network_name}"
    hyperve network show "oidc-openfga:${network_name}" --project "${project_name}"
    ! hyperve network set "oidc-openfga:${network_name}" --project "${project_name}" user.foo=bar || false
    ! hyperve network delete "oidc-openfga:${network_name}" --project "${project_name}" || false

    # Removing the share also removes visibility.
    hyperve project unset "${project_name}" restricted.networks.access
    [ "$(fga query check --store-id "${OPENFGA_STORE_ID}" user:user1 can_view "network:default/${network_name}" | jq -r '.allowed')" = "false" ]
    ! hyperve network show "oidc-openfga:${network_name}" --project "${project_name}" || false

    fga tuple write --store-id "${OPENFGA_STORE_ID}" user:user1 operator project:default
    fga tuple delete --store-id "${OPENFGA_STORE_ID}" user:user1 operator "project:${project_name}"
    hyperve project delete "${project_name}"
    hyperve network delete "${network_name}"
}

user_is_not_project_operator() {
    # Project list will not fail but there will be no output.
    [ "$(hyperve project list oidc-openfga: -f csv | wc -l)" = 0 ]
    ! hyperve project show oidc-openfga:default || false

    # Should not be able to see or create any instances.
    hyperve init testimage c1
    [ "$(hyperve list oidc-openfga: -f csv | wc -l)" = 0 ]
    [ "$(hyperve list oidc-openfga: -f csv --all-projects | wc -l)" = 0 ]
    ! hyperve init testimage oidc-openfga:test-instance || false
    hyperve delete c1 -f

    # Should not be able to see network allocations.
    [ "$(hyperve network list-allocations oidc-openfga: -f csv | wc -l)" = 0 ]
    [ "$(hyperve network list-allocations oidc-openfga: --all-projects -f csv | wc -l)" = 0 ]

    # Should not be able to see or create managed networks.
    [ "$(hyperve network list oidc-openfga: -f csv managed=true | wc -l)" = 0 ]
    ! hyperve network create oidc-openfga:test-network || false

    # Should not be able to see or create network ACLs.
    hyperve network acl create acl1
    [ "$(hyperve network acl list oidc-openfga: -f csv | wc -l)" = 0 ]
    ! hyperve network acl create oidc-openfga:test-acl || false
    hyperve network acl delete acl1

    # Should not be able to see or create network zones.
    hyperve network zone create zone1
    [ "$(hyperve network zone list oidc-openfga: -f csv | wc -l)" = 0 ]
    ! hyperve network zone create oidc-openfga:test-zone || false
    hyperve network zone delete zone1

    # Should not be able to see or create profiles.
    [ "$(hyperve profile list oidc-openfga: -f csv | wc -l)" = 0 ]
    ! hyperve profile create oidc-openfga:test-profile || false

    # Should not be able to see or create image aliases
    test_image_fingerprint="$(hyperve image info testimage | awk '/^Fingerprint/ {print $2}')"
    [ "$(hyperve image alias list oidc-openfga: -f csv | wc -l)" = 0 ]
    ! hyperve image alias create oidc-openfga:testimage2 "${test_image_fingerprint}" || false

    # Should not be able to see or create storage pool volumes.
    pool_name="$(hyperve storage list oidc-openfga: -f csv | cut -d, -f1)"
    hyperve storage volume create "${pool_name}" vol1
    [ "$(hyperve storage volume list "oidc-openfga:${pool_name}" -f csv | wc -l)" = 0 ]
    [ "$(hyperve storage volume list "oidc-openfga:${pool_name}" --all-projects -f csv | wc -l)" = 0 ]
    ! hyperve storage volume create "oidc-openfga:${pool_name}" test-volume || false
    hyperve storage volume delete "${pool_name}" vol1

    # Should not be able to see any operations.
    [ "$(hyperve operation list oidc-openfga: -f csv | wc -l)" = 0 ]
    [ "$(hyperve operation list oidc-openfga: --all-projects -f csv | wc -l)" = 0 ]

    # Image list will still work but none will be shown because none are public.
    [ "$(hyperve image list oidc-openfga: -f csv | wc -l)" = 0 ]

    # Image edit will fail. Note that this fails with "not found" because we fail to resolve the alias (image is not public
    # so it is not returned from the DB).
    ! hyperve image set-property oidc-openfga:testimage requirements.secureboot true || false
    test_image_fingerprint_short="$(echo "${test_image_fingerprint}" | cut -c1-12)"
    ! hyperve image set-property "oidc-openfga:${test_image_fingerprint_short}" requirements.secureboot true || false

    # Should be able to list public images.
    hyperve image show testimage | sed -e "s/public: false/public: true/" | hyperve image edit testimage
    hyperve image list oidc-openfga: -f csv | grep -Fq "${test_image_fingerprint_short}"
    hyperve image show testimage | sed -e "s/public: true/public: false/" | hyperve image edit testimage
}

user_is_instance_user() {
    instance_name="${1}"

    # Check we can still interact with the instance.
    touch "${TEST_DIR}/tmp"
    hyperve file push "${TEST_DIR}/tmp" "oidc-openfga:${instance_name}/root/tmpfile.txt"
    INC_LOCAL='' hyperve_remote exec "oidc-openfga:${instance_name}" -- rm /root/tmpfile.txt
    rm "${TEST_DIR}/tmp"

    # We can't edit the instance though
    ! hyperve config set "oidc-openfga:${instance_name}" user.fizz=buzz || false
}
