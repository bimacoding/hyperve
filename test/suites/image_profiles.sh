test_image_nil_profile_list() {
    # Launch container with default profile list and check its profiles
    ensure_import_testimage
    hyperve launch testimage c1
    hyperve list -f json c1 | jq -r '.[0].profiles | join(" ")' | grep -q "default" || false

    # Cleanup
    hyperve delete c1 -f
    hyperve image delete testimage
}

test_image_empty_profile_list() {
    # Set the profiles to be an empty list
    ensure_import_testimage
    hyperve image show testimage | sed "s/profiles.*/profiles: []/; s/- default//" | hyperve image edit testimage

    # Check that the profile list is correct
    hyperve image show testimage | grep -q 'profiles: \[\]' || false
    ! hyperve image show testimage | grep -q -- '- default' || false

    # Launch the container and check its profiles
    storage="$(hyperve storage list --format=csv --columns=n | tail -n1)"
    hyperve launch testimage c1 -s "$storage"
    hyperve list -f json c1 | jq -r '.[0].profiles | join(" ")' | grep -q "^$" || false

    # Cleanup
    hyperve delete c1 -f
    hyperve image delete testimage
}

test_image_alternate_profile_list() {
    # Add three new profiles to the profile list
    ensure_import_testimage
    hyperve profile create p1
    hyperve profile create p2
    hyperve profile create p3
    hyperve image show testimage | sed "s/profiles.*/profiles: ['p1','p2','p3']/; s/- default//" | hyperve image edit testimage

    # Check that the profile list is correct
    hyperve image show testimage | grep -q -- '- p1' || false
    hyperve image show testimage | grep -q -- '- p2' || false
    hyperve image show testimage | grep -q -- '- p3' || false
    ! hyperve image show testimage | grep -q -- '- default' || false

    # Launch the container and check its profiles
    storage="$(hyperve storage list --format=csv --columns=n | tail -n1)"
    hyperve profile device add p1 root disk path=/ pool="$storage"
    hyperve launch testimage c1
    hyperve list -f json c1 | jq -r '.[0].profiles | join(" ")' | grep -q "p1 p2 p3" || false

    # Cleanup
    hyperve delete c1 -f
    hyperve profile delete p1
    hyperve profile delete p2
    hyperve profile delete p3
    hyperve image delete testimage
}

test_profiles_project_default() {
    hyperve project switch default
    test_image_nil_profile_list
    test_image_empty_profile_list
    test_image_alternate_profile_list
}

test_profiles_project_images_profiles() {
    hyperve project create project1
    hyperve project switch project1
    storage="$(hyperve storage list --format=csv --columns=n | tail -n1)"
    hyperve profile device add default root disk path=/ pool="$storage"

    test_image_nil_profile_list
    test_image_empty_profile_list
    test_image_alternate_profile_list

    hyperve project switch default
    hyperve project delete project1
}

# Run the tests with a project that only has the features.images enabled
test_profiles_project_images() {
    hyperve project create project1 -c features.profiles=false
    hyperve project switch project1

    test_image_nil_profile_list
    test_image_empty_profile_list
    test_image_alternate_profile_list

    hyperve project switch default
    hyperve project delete project1
}

test_profiles_project_profiles() {
    hyperve project create project1 -c features.images=false
    hyperve project switch project1
    storage="$(hyperve storage list --format=csv --columns=n | tail -n1)"
    hyperve profile device add default root disk path=/ pool="$storage"

    test_image_nil_profile_list
    test_image_empty_profile_list
    test_image_alternate_profile_list

    hyperve project switch default
    hyperve project delete project1
}
