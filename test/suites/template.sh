test_template() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    # Import a template which only triggers on create
    deps/import-busybox --alias template-test --template create
    hyperve init template-test template

    # Confirm that template application is delayed to first start
    ! hyperve file pull template/template - || false

    # Validate that the template is applied
    hyperve start template
    hyperve file pull template/template - | grep "^name: template$"

    if [ "$hyperve_backend" = "lvm" ] || [ "$hyperve_backend" = "ceph" ]; then
        hyperve stop template --force
    fi

    # Confirm it's not applied on copies
    hyperve copy template template1
    hyperve file pull template1/template - | grep "^name: template$"

    # Cleanup
    hyperve image delete template-test
    hyperve delete template template1 --force

    # Import a template which only triggers on copy
    deps/import-busybox --alias template-test --template copy
    hyperve launch template-test template

    # Confirm that the template doesn't trigger on create
    ! hyperve file pull template/template - || false
    if [ "$hyperve_backend" = "lvm" ] || [ "$hyperve_backend" = "ceph" ]; then
        hyperve stop template --force
    fi

    # Copy the container
    hyperve copy template template1

    # Confirm that template application is delayed to first start
    ! hyperve file pull template1/template - || false

    # Validate that the template is applied
    hyperve start template1
    hyperve file pull template1/template - | grep "^name: template1$"

    # Cleanup
    hyperve image delete template-test
    hyperve delete template template1 --force

    # Import a template which only triggers on start
    deps/import-busybox --alias template-test --template start
    hyperve launch template-test template

    # Validate that the template is applied
    hyperve file pull template/template - | grep "^name: template$"
    hyperve file pull template/template - | grep "^user.foo: _unset_$"

    # Confirm it's re-run at every start
    hyperve config set template user.foo bar
    hyperve restart template --force
    hyperve file pull template/template - | grep "^user.foo: bar$"

    # Cleanup
    hyperve image delete template-test
    hyperve delete template --force

    # Import a template which triggers on both create and copy
    deps/import-busybox --alias template-test --template create,copy
    hyperve init template-test template

    # Confirm that template application is delayed to first start
    ! hyperve file pull template/template - || false

    # Validate that the template is applied
    hyperve start template
    hyperve file pull template/template - | grep "^name: template$"

    # Confirm it's also applied on copies
    hyperve copy template template1
    hyperve start template1
    hyperve file pull template1/template - | grep "^name: template1$"
    hyperve file pull template1/template - | grep "^user.foo: _unset_$"

    # But doesn't change on restart
    hyperve config set template1 user.foo bar
    hyperve restart template1 --force
    hyperve file pull template1/template - | grep "^user.foo: _unset_$"

    # Cleanup
    hyperve image delete template-test
    hyperve delete template template1 --force
}
