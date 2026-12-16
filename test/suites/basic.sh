test_basic_usage() {
    # shellcheck disable=2039,3043
    local hyperve_backend
    hyperve_backend=$(storage_backend "$HYPERVE_DIR")

    ensure_import_testimage

    # shellcheck disable=2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Test the client with a read-only home directory
    ro_home=$(mktemp -d -p "${TEST_DIR}" XXX)
    mount --bind "${ro_home}" "${ro_home}"
    mount -o remount,bind,ro "${ro_home}" "${ro_home}"
    (
        unset HYPERVE_CONF XDG_CONFIG_HOME XDG_CACHE_HOME
        HOME="${ro_home}" hyperve_remote list
    )
    umount "${ro_home}"
    rmdir "${ro_home}"

    # Test image export
    sum="$(hyperve image info testimage | awk '/^Fingerprint/ {print $2}')"
    hyperve image export testimage "${HYPERVE_DIR}/"
    [ "${sum}" = "$(sha256sum "${HYPERVE_DIR}/${sum}.tar.xz" | cut -d' ' -f1)" ]

    # Test an alias with slashes
    hyperve image show "${sum}"
    hyperve image alias create a/b "${sum}"
    hyperve image alias delete a/b

    # Test alias list filtering
    hyperve image alias create foo "${sum}"
    hyperve image alias create bar "${sum}"
    hyperve image alias list local: | grep -q foo
    hyperve image alias list local: | grep -q bar
    hyperve image alias list local: foo | grep -q -v bar
    hyperve image alias list local: "${sum}" | grep -q foo
    hyperve image alias list local: non-existent | grep -q -v non-existent
    hyperve image alias delete foo
    hyperve image alias delete bar

    hyperve image alias create foo "${sum}"
    hyperve image alias rename foo bar
    hyperve image alias list | grep -qv foo # the old name is gone
    hyperve image alias delete bar

    # Test an alias with description
    hyperve image alias create baz "${sum}" --description "Test description"
    hyperve image alias list | grep -q 'Test description'
    hyperve image alias delete baz

    # Test image list output formats (table & json)
    hyperve image list --format table | grep -q testimage
    hyperve image list --format json |
        jq '.[]|select(.alias[0].name="testimage")' |
        grep -q '"name": "testimage"'

    # Test image delete
    hyperve image delete testimage

    # test GET /1.0, since the client always puts to /1.0/
    my_curl -f -X GET "https://${HYPERVE_ADDR}/1.0"
    my_curl -f -X GET "https://${HYPERVE_ADDR}/1.0/instances"

    # Re-import the image
    mv "${HYPERVE_DIR}/${sum}.tar.xz" "${HYPERVE_DIR}/testimage.tar.xz"
    hyperve image import "${HYPERVE_DIR}/testimage.tar.xz" --alias testimage user.foo=bar --public
    hyperve image show testimage | grep -qF "user.foo: bar"
    hyperve image show testimage | grep -qF "public: true"
    hyperve image delete testimage
    hyperve image import "${HYPERVE_DIR}/testimage.tar.xz" --alias testimage
    rm "${HYPERVE_DIR}/testimage.tar.xz"

    # Test filename for image export
    hyperve image export testimage "${HYPERVE_DIR}/"
    [ "${sum}" = "$(sha256sum "${HYPERVE_DIR}/${sum}.tar.xz" | cut -d' ' -f1)" ]
    rm "${HYPERVE_DIR}/${sum}.tar.xz"

    # Test custom filename for image export
    hyperve image export testimage "${HYPERVE_DIR}/foo"
    [ "${sum}" = "$(sha256sum "${HYPERVE_DIR}/foo.tar.xz" | cut -d' ' -f1)" ]
    rm "${HYPERVE_DIR}/foo.tar.xz"

    # Test image export with a split image.
    deps/import-busybox --split --alias splitimage

    sum="$(hyperve image info splitimage | awk '/^Fingerprint/ {print $2}')"

    hyperve image export splitimage "${HYPERVE_DIR}"
    [ "${sum}" = "$(cat "${HYPERVE_DIR}/meta-${sum}.tar.xz" "${HYPERVE_DIR}/${sum}.tar.xz" | sha256sum | cut -d' ' -f1)" ]

    # Delete the split image and exported files
    rm "${HYPERVE_DIR}/${sum}.tar.xz"
    rm "${HYPERVE_DIR}/meta-${sum}.tar.xz"
    hyperve image delete splitimage

    # Redo the split image export test, this time with the --filename flag
    # to tell import-busybox to set the 'busybox' filename in the upload.
    # The sum should remain the same as its the same image.
    deps/import-busybox --split --filename --alias splitimage

    hyperve image export splitimage "${HYPERVE_DIR}"
    [ "${sum}" = "$(cat "${HYPERVE_DIR}/meta-${sum}.tar.xz" "${HYPERVE_DIR}/${sum}.tar.xz" | sha256sum | cut -d' ' -f1)" ]

    # Delete the split image and exported files
    rm "${HYPERVE_DIR}/${sum}.tar.xz"
    rm "${HYPERVE_DIR}/meta-${sum}.tar.xz"
    hyperve image delete splitimage

    # Test --no-profiles flag
    poolName=$(hyperve profile device get default root pool)
    ! hyperve init testimage foo --no-profiles || false
    hyperve init testimage foo --no-profiles -s "${poolName}"
    hyperve delete -f foo

    # Test container creation
    hyperve init testimage foo
    hyperve list | grep foo | grep STOPPED
    hyperve list fo | grep foo | grep STOPPED # codespell:ignore fo

    # Test list json format
    hyperve list --format json | jq '.[]|select(.name="foo")' | grep '"name": "foo"'

    # Test list with --columns and --fast
    ! hyperve list --columns=nsp --fast || false

    # Check volatile.apply_template is correct.
    hyperve config get foo volatile.apply_template | grep create

    # Start the instance to clear apply_template.
    hyperve start foo
    hyperve stop foo -f

    # Test container rename
    hyperve move foo bar

    # Check volatile.apply_template is altered during rename.
    hyperve config get bar volatile.apply_template | grep rename

    hyperve list | grep -v foo
    hyperve list | grep bar

    hyperve rename bar foo
    hyperve list | grep -v bar
    hyperve list | grep foo
    hyperve rename foo bar

    # Test container copy
    hyperve copy bar foo
    hyperve delete foo

    # gen untrusted cert
    gen_cert client3

    # don't allow requests without a cert to get trusted data
    curl -k -s -X GET "https://${HYPERVE_ADDR}/1.0/instances/foo" | grep 403

    # Test unprivileged container publish
    hyperve publish bar --alias=foo-image prop1=val1
    hyperve image show foo-image | grep val1
    curl -k -s --cert "${HYPERVE_CONF}/client3.crt" --key "${HYPERVE_CONF}/client3.key" -X GET "https://${HYPERVE_ADDR}/1.0/images" | grep -F "/1.0/images/" && false
    hyperve image delete foo-image

    # Test container publish with existing alias
    hyperve publish bar --alias=foo-image --alias=foo-image2
    hyperve launch testimage baz
    # change the container filesystem so the resulting image is different
    hyperve exec baz -- touch /somefile
    hyperve stop baz --force
    # publishing another image with same alias should fail
    ! hyperve publish baz --alias=foo-image || false
    # publishing another image with same alias and '--reuse' flag should success
    hyperve publish baz --alias=foo-image --reuse
    fooImage=$(hyperve image list -cF -fcsv foo-image)
    fooImage2=$(hyperve image list -cF -fcsv foo-image2)
    hyperve delete baz
    hyperve image delete foo-image foo-image2

    # the first image should have foo-image2 alias and the second imgae foo-image alias
    if [ "$fooImage" = "$fooImage2" ]; then
        echo "foo-image and foo-image2 aliases should be assigned to two different images"
        false
    fi

    # Test container publish with existing alias
    hyperve publish bar --alias=foo-image --alias=foo-image2
    hyperve launch testimage baz
    # change the container filesystem so the resulting image is different
    hyperve exec baz -- touch /somefile
    hyperve stop baz --force
    # publishing another image with same aliases
    hyperve publish baz --alias=foo-image --alias=foo-image2 --reuse
    fooImage=$(hyperve image list -cF -fcsv foo-image)
    fooImage2=$(hyperve image list -cF -fcsv foo-image2)
    hyperve delete baz
    hyperve image delete foo-image

    # the second image should have foo-image and foo-image2 aliases and the first one should be removed
    if [ "$fooImage" != "$fooImage2" ]; then
        echo "foo-image and foo-image2 aliases should be assigned to the same image"
        false
    fi

    # Test image compression on publish
    hyperve publish bar --alias=foo-image-compressed --compression=bzip2 prop=val1
    hyperve image show foo-image-compressed | grep val1
    curl -k -s --cert "${HYPERVE_CONF}/client3.crt" --key "${HYPERVE_CONF}/client3.key" -X GET "https://${HYPERVE_ADDR}/1.0/images" | grep -F "/1.0/images/" && false
    hyperve image delete foo-image-compressed

    # Test compression options
    hyperve publish bar --alias=foo-image-compressed --compression="gzip --rsyncable" prop=val1
    hyperve image delete foo-image-compressed

    # Test pzstd compressed images can be used and exported
    if command -v pzstd >/dev/null; then
        hyperve publish bar --alias=foo-image-compressed --compression=pzstd
        hyperve init foo-image-compressed bar-pzstd
        hyperve delete bar-pzstd
        hyperve image export foo-image-compressed "${HYPERVE_DIR}/foo-image-pzstd"
        [ -f "${HYPERVE_DIR}/foo-image-pzstd.tar.zst" ]
        rm "${HYPERVE_DIR}/foo-image-pzstd.tar.zst"
        hyperve image delete foo-image-compressed
    fi

    ! hyperve publish bar --compression="ps" || false
    ! hyperve export bar --compression="ps" || false

    # Test privileged container publish
    hyperve profile create priv
    hyperve profile set priv security.privileged true
    hyperve init testimage barpriv -p default -p priv
    hyperve publish barpriv --alias=foo-image prop1=val1
    hyperve image show foo-image | grep val1
    curl -k -s --cert "${HYPERVE_CONF}/client3.crt" --key "${HYPERVE_CONF}/client3.key" -X GET "https://${HYPERVE_ADDR}/1.0/images" | grep -F "/1.0/images/" && false
    hyperve image delete foo-image
    hyperve delete barpriv
    hyperve profile delete priv

    # Test that containers without metadata.yaml are published successfully.
    # Note that this quick hack won't work for LVM, since it doesn't always mount
    # the container's filesystem. That's ok though: the logic we're trying to
    # test here is independent of storage backend, so running it for just one
    # backend (or all non-lvm backends) is enough.
    if [ "$hyperve_backend" = "lvm" ]; then
        hyperve init testimage nometadata
        rm -f "${HYPERVE_DIR}/containers/nometadata/metadata.yaml"
        hyperve publish nometadata --alias=nometadata-image
        hyperve image delete nometadata-image
        hyperve delete nometadata
    fi

    # Test public images
    hyperve publish --public bar --alias=foo-image2
    curl -k -s --cert "${HYPERVE_CONF}/client3.crt" --key "${HYPERVE_CONF}/client3.key" -X GET "https://${HYPERVE_ADDR}/1.0/images" | grep -F "/1.0/images/"
    hyperve image delete foo-image2

    # Test invalid instance names
    ! hyperve init testimage -abc || false
    ! hyperve init testimage abc- || false
    ! hyperve init testimage 1234 || false
    ! hyperve init testimage foo.bar || false
    ! hyperve init testimage a_b_c || false
    ! hyperve init testimage aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa || false

    # Test snapshot publish
    hyperve snapshot create bar
    hyperve publish bar/snap0 --alias foo
    hyperve init foo bar2
    hyperve list | grep bar2
    hyperve delete bar2
    hyperve image delete foo

    # Test alias support
    cp "${HYPERVE_CONF}/config.yml" "${HYPERVE_CONF}/config.yml.bak"

    #   1. Basic built-in alias functionality
    [ "$(hyperve ls)" = "$(hyperve list)" ]

    #   2. Basic user-defined alias functionality
    hyperve alias add l list
    [ "$(hyperve l)" = "$(hyperve list)" ]

    #   3. Built-in aliases and user-defined aliases can coexist
    [ "$(hyperve ls)" = "$(hyperve l)" ]

    #   4. Multi-argument alias keys and values
    hyperve alias add "i ls" "image list"
    [ "$(hyperve i ls)" = "$(hyperve image list)" ]

    #   5. Aliases where len(keys) != len(values) (expansion/contraction of number of arguments)
    hyperve alias add ils "image list"
    hyperve alias add "container ls" "list"
    [ "$(hyperve ils)" = "$(hyperve image list)" ]
    [ "$(hyperve container ls)" = "$(hyperve list)" ]

    #   6. User-defined aliases override built-in aliases
    hyperve alias add cp list

    [ "$(hyperve ls)" = "$(hyperve cp)" ]

    #   7. User-defined aliases override commands and don't recurse
    hyperve init testimage foo
    INC_CONFIG_SHOW=$(hyperve config show foo --expanded)

    hyperve alias add "config show" "config show --expanded"
    [ "$(hyperve config show foo)" = "$INC_CONFIG_SHOW" ]

    hyperve delete foo

    # Restore the config to remove the aliases
    mv "${HYPERVE_CONF}/config.yml.bak" "${HYPERVE_CONF}/config.yml"

    # Delete the bar container we've used for several tests
    hyperve delete bar

    # hyperve delete should also delete all snapshots of bar
    [ ! -d "${HYPERVE_DIR}/containers-snapshots/bar" ]

    # Test randomly named container creation
    hyperve launch testimage
    RDNAME=$(hyperve list --format csv --columns n)
    hyperve delete -f "${RDNAME}"

    # Test "nonetype" container creation
    wait_for "${HYPERVE_ADDR}" my_curl -X POST "https://${HYPERVE_ADDR}/1.0/instances" \
        -d "{\"name\":\"nonetype\",\"source\":{\"type\":\"none\"}}"
    hyperve delete nonetype

    # Test "nonetype" container creation with an LXC config
    wait_for "${HYPERVE_ADDR}" my_curl -X POST "https://${HYPERVE_ADDR}/1.0/instances" \
        -d "{\"name\":\"configtest\",\"config\":{\"raw.lxc\":\"lxc.hook.clone=/bin/true\"},\"source\":{\"type\":\"none\"}}"
    # shellcheck disable=SC2102
    [ "$(my_curl "https://${HYPERVE_ADDR}/1.0/instances/configtest" | jq -r .metadata.config[\"raw.lxc\"])" = "lxc.hook.clone=/bin/true" ]
    hyperve delete configtest

    # Test activateifneeded/shutdown
    HYPERVE_ACTIVATION_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_ACTIVATION_DIR}"
    LINSTOR_PREFIX_OVERRIDE=hyperve2-volume- spawn_hyperve "${HYPERVE_ACTIVATION_DIR}" true
    (
        set -e
        # shellcheck disable=SC2030
        HYPERVE_DIR=${HYPERVE_ACTIVATION_DIR}
        ensure_import_testimage
        hyperved activateifneeded --debug 2>&1 | grep -qF "Daemon has core.https_address set, activating..."
        hyperve config unset core.https_address --force-local
        hyperved activateifneeded --debug 2>&1 | grep -qF -v "activating..."
        hyperve init testimage autostart --force-local
        hyperved activateifneeded --debug 2>&1 | grep -qF -v "activating..."
        hyperve config set autostart boot.autostart true --force-local

        # Restart the daemon, this forces the global database to be dumped to disk.
        shutdown_hyperve "${HYPERVE_DIR}"
        respawn_hyperve "${HYPERVE_DIR}" true
        hyperve stop --force autostart --force-local

        hyperved activateifneeded --debug 2>&1 | grep -qF "Daemon has auto-started instances, activating..."

        hyperve config unset autostart boot.autostart --force-local
        hyperved activateifneeded --debug 2>&1 | grep -qF -v "activating..."

        hyperve start autostart --force-local
        PID=$(hyperve info autostart --force-local | awk '/^PID:/ {print $2}')
        shutdown_hyperve "${HYPERVE_DIR}"
        [ -d "/proc/${PID}" ] && false

        hyperved activateifneeded --debug 2>&1 | grep -qF "Daemon has auto-started instances, activating..."

        # shellcheck disable=SC2031
        respawn_hyperve "${HYPERVE_DIR}" true

        hyperve list --force-local autostart | grep -q RUNNING

        # Check for scheduled instance snapshots
        hyperve stop --force autostart --force-local
        hyperve config set autostart snapshots.schedule "* * * * *" --force-local
        shutdown_hyperve "${HYPERVE_DIR}"
        hyperved activateifneeded --debug 2>&1 | grep -qF "Daemon has scheduled instance snapshots, activating..."

        # shellcheck disable=SC2031
        respawn_hyperve "${HYPERVE_DIR}" true

        hyperve config unset autostart snapshots.schedule --force-local

        # Check for scheduled volume snapshots
        storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"

        hyperve storage volume create "${storage_pool}" vol --force-local

        shutdown_hyperve "${HYPERVE_DIR}"
        hyperved activateifneeded --debug 2>&1 | grep -qF -v "activating..."

        # shellcheck disable=SC2031
        respawn_hyperve "${HYPERVE_DIR}" true

        hyperve storage volume set "${storage_pool}" vol snapshots.schedule="* * * * *" --force-local

        shutdown_hyperve "${HYPERVE_DIR}"
        hyperved activateifneeded --debug 2>&1 | grep -qF "Daemon has scheduled volume snapshots, activating..."

        # shellcheck disable=SC2031
        respawn_hyperve "${HYPERVE_DIR}" true

        hyperve delete autostart --force --force-local
        hyperve storage volume delete "${storage_pool}" vol --force-local
    )
    # shellcheck disable=SC2031,2269
    HYPERVE_DIR=${HYPERVE_DIR}
    kill_hyperve "${HYPERVE_ACTIVATION_DIR}"

    # Create and start a container
    hyperve launch testimage foo --description "Test container"
    hyperve list | grep foo | grep RUNNING
    hyperve stop foo --force

    # cycle it a few times
    hyperve start foo
    mac1=$(hyperve exec foo -- cat /sys/class/net/eth0/address)
    hyperve stop foo --force
    hyperve start foo
    mac2=$(hyperve exec foo -- cat /sys/class/net/eth0/address)

    if [ -n "${mac1}" ] && [ -n "${mac2}" ] && [ "${mac1}" != "${mac2}" ]; then
        echo "==> MAC addresses didn't match across restarts (${mac1} vs ${mac2})"
        false
    fi

    # Test instance types
    hyperve launch testimage test-limits -t c0.5-m0.2
    [ "$(hyperve config get test-limits limits.cpu)" = "1" ]
    [ "$(hyperve config get test-limits limits.cpu.allowance)" = "50%" ]
    [ "$(hyperve config get test-limits limits.memory)" = "204MiB" ]

    # Test CPU allocation information
    [ "$(hyperve query /1.0/instances/test-limits/state | jq -r '.cpu.allocated_time')" = "1000000000" ]
    hyperve config set test-limits limits.cpu.allowance 100ms/200ms
    [ "$(hyperve query /1.0/instances/test-limits/state | jq -r '.cpu.allocated_time')" = "500000000" ]
    hyperve config set test-limits limits.cpu 2
    [ "$(hyperve query /1.0/instances/test-limits/state | jq -r '.cpu.allocated_time')" = "500000000" ]
    hyperve config unset test-limits limits.cpu.allowance
    [ "$(hyperve query /1.0/instances/test-limits/state | jq -r '.cpu.allocated_time')" = "2000000000" ]
    hyperve config unset test-limits limits.cpu
    [ "$(hyperve query /1.0/instances/test-limits/state | jq -r '.cpu.allocated_time')" = "$(nproc)000000000" ]

    hyperve delete -f test-limits

    # Test last_used_at field is working properly
    hyperve init testimage last-used-at-test
    hyperve list last-used-at-test --format json | jq -r '.[].last_used_at' | grep '1970-01-01T00:00:00Z'
    hyperve start last-used-at-test
    hyperve list last-used-at-test --format json | jq -r '.[].last_used_at' | grep -v '1970-01-01T00:00:00Z'
    hyperve delete last-used-at-test --force

    # Test user, group and cwd
    hyperve exec foo -- mkdir /blah
    [ "$(hyperve exec foo --user 1000 -- id -u)" = "1000" ] || false
    [ "$(hyperve exec foo --group 1000 -- id -g)" = "1000" ] || false
    [ "$(hyperve exec foo --cwd /blah -- pwd)" = "/blah" ] || false

    [ "$(hyperve exec foo --user 1234 --group 5678 --cwd /blah -- id -u)" = "1234" ] || false
    [ "$(hyperve exec foo --user 1234 --group 5678 --cwd /blah -- id -g)" = "5678" ] || false
    [ "$(hyperve exec foo --user 1234 --group 5678 --cwd /blah -- pwd)" = "/blah" ] || false

    # check that we can set the environment
    hyperve exec foo -- pwd | grep /root
    hyperve exec --env BEST_BAND=meshuggah foo -- env | grep meshuggah
    hyperve exec foo -- ip link show | grep eth0

    # check that we can get the return code for a non- wait-for-websocket exec
    op=$(my_curl -X POST "https://${HYPERVE_ADDR}/1.0/instances/foo/exec" -d '{"command": ["echo", "test"], "environment": {}, "wait-for-websocket": false, "interactive": false}' | jq -r .operation)
    [ "$(my_curl "https://${HYPERVE_ADDR}${op}/wait" | jq -r .metadata.metadata.return)" != "null" ]

    # test file transfer
    echo abc > "${HYPERVE_DIR}/in"

    hyperve file push "${HYPERVE_DIR}/in" foo/root/
    hyperve exec foo -- /bin/cat /root/in | grep -xF abc
    hyperve exec foo -- /bin/rm -f root/in

    hyperve file push "${HYPERVE_DIR}/in" foo/root/in1
    hyperve exec foo -- /bin/cat /root/in1 | grep -xF abc
    hyperve exec foo -- /bin/rm -f root/in1

    # test hyperve file edit doesn't change target file's owner and permissions
    echo "content" | hyperve file push - foo/tmp/edit_test
    hyperve exec foo -- chown 55:55 /tmp/edit_test
    hyperve exec foo -- chmod 555 /tmp/edit_test
    echo "new content" | hyperve file edit foo/tmp/edit_test
    [ "$(hyperve exec foo -- cat /tmp/edit_test)" = "new content" ]
    [ "$(hyperve exec foo -- stat -c \"%u %g %a\" /tmp/edit_test)" = "55 55 555" ]

    # make sure stdin is chowned to our container root uid (Issue #590)
    [ -t 0 ] && [ -t 1 ] && hyperve exec foo -- chown 1000:1000 /proc/self/fd/0

    echo foo | hyperve exec foo -- tee /tmp/foo

    # test exec with/without "--" separator
    hyperve exec foo -- true
    hyperve exec foo true

    # Detect regressions/hangs in exec
    sum=$(ps aux | tee "${HYPERVE_DIR}/out" | hyperve exec foo -- md5sum | cut -d' ' -f1)
    [ "${sum}" = "$(md5sum "${HYPERVE_DIR}/out" | cut -d' ' -f1)" ]
    rm "${HYPERVE_DIR}/out"

    # FIXME: make this backend agnostic
    if [ "$hyperve_backend" = "dir" ]; then
        content=$(cat "${HYPERVE_DIR}/containers/foo/rootfs/tmp/foo")
        [ "${content}" = "foo" ]
    fi

    hyperve launch testimage deleterunning
    my_curl -X DELETE "https://${HYPERVE_ADDR}/1.0/instances/deleterunning" | grep "Instance is running"
    hyperve delete deleterunning -f

    # cleanup
    hyperve delete foo -f

    if [ -e /sys/module/apparmor/ ]; then
        # check that an apparmor profile is created for this container, that it is
        # unloaded on stop, and that it is deleted when the container is deleted
        hyperve launch testimage inc-apparmor-test

        MAJOR=0
        MINOR=0
        if [ -f /sys/kernel/security/apparmor/features/domain/version ]; then
            MAJOR=$(awk -F. '{print $1}' < /sys/kernel/security/apparmor/features/domain/version)
            MINOR=$(awk -F. '{print $2}' < /sys/kernel/security/apparmor/features/domain/version)
        fi

        if [ "${MAJOR}" -gt "1" ] || { [ "${MAJOR}" = "1" ] && [ "${MINOR}" -ge "2" ]; }; then
            aa_namespace="hyperve-inc-apparmor-test_<$(echo "${HYPERVE_DIR}" | sed -e 's/\//-/g' -e 's/^.//')>"
            aa-status | grep -q ":${aa_namespace}:unconfined" || aa-status | grep -qF ":${aa_namespace}://unconfined"
            hyperve stop inc-apparmor-test --force
            ! aa-status | grep -qF ":${aa_namespace}:" || false
        else
            aa-status | grep "hyperve-inc-apparmor-test_<${HYPERVE_DIR}>"
            hyperve stop inc-apparmor-test --force
            ! aa-status | grep -qF "hyperve-inc-apparmor-test_<${HYPERVE_DIR}>" || false
        fi
        hyperve delete inc-apparmor-test
        [ ! -f "${HYPERVE_DIR}/security/apparmor/profiles/hyperve-inc-apparmor-test" ]
    else
        echo "==> SKIP: apparmor tests (missing kernel support)"
    fi

    if [ "$(awk '/^Seccomp:/ {print $2}' "/proc/self/status")" -eq "0" ]; then
        hyperve launch testimage inc-seccomp-test
        init=$(hyperve info inc-seccomp-test | awk '/^PID:/ {print $2}')
        [ "$(awk '/^Seccomp:/ {print $2}' "/proc/${init}/status")" -eq "2" ]
        hyperve stop --force inc-seccomp-test
        hyperve config set inc-seccomp-test security.syscalls.deny_default false
        hyperve start inc-seccomp-test
        init=$(hyperve info inc-seccomp-test | awk '/^PID:/ {print $2}')
        [ "$(awk '/^Seccomp:/ {print $2}' "/proc/${init}/status")" -eq "0" ]
        hyperve delete --force inc-seccomp-test
    else
        echo "==> SKIP: seccomp tests (seccomp filtering is externally enabled)"
    fi

    # make sure that privileged containers are not world-readable
    hyperve profile create unconfined
    hyperve profile set unconfined security.privileged true
    hyperve init testimage foo2 -p unconfined -s "hypervetest-$(basename "${HYPERVE_DIR}")"
    [ "$(stat -L -c "%a" "${HYPERVE_DIR}/containers/foo2")" = "100" ]
    hyperve delete foo2
    hyperve profile delete unconfined

    # Test boot.host_shutdown_timeout config setting
    hyperve init testimage configtest --config boot.host_shutdown_timeout=45
    [ "$(hyperve config get configtest boot.host_shutdown_timeout)" -eq 45 ]
    hyperve config set configtest boot.host_shutdown_timeout 15
    [ "$(hyperve config get configtest boot.host_shutdown_timeout)" -eq 15 ]
    hyperve delete configtest

    # Test deleting multiple images
    # Start 3 containers to create 3 different images
    hyperve launch testimage c1
    hyperve launch testimage c2
    hyperve launch testimage c3
    hyperve exec c1 -- touch /tmp/c1
    hyperve exec c2 -- touch /tmp/c2
    hyperve exec c3 -- touch /tmp/c3
    hyperve publish --force c1 --alias=image1
    hyperve publish --force c2 --alias=image2
    hyperve publish --force c3 --alias=image3
    # Delete multiple images with hyperve delete and confirm they're deleted
    hyperve image delete local:image1 local:image2 local:image3
    ! hyperve image list | grep -q image1 || false
    ! hyperve image list | grep -q image2 || false
    ! hyperve image list | grep -q image3 || false
    # Cleanup the containers
    hyperve delete --force c1 c2 c3

    # Test --all flag
    hyperve init testimage c1
    hyperve init testimage c2
    hyperve start --all
    hyperve list | grep c1 | grep RUNNING
    hyperve list | grep c2 | grep RUNNING
    ! hyperve stop --all c1 || false
    hyperve stop --all -f
    hyperve list | grep c1 | grep STOPPED
    hyperve list | grep c2 | grep STOPPED
    # Cleanup the containers
    hyperve delete --force c1 c2

    # Ephemeral
    hyperve launch testimage foo -e
    OLD_INIT=$(hyperve info foo | awk '/^PID:/ {print $2}')

    REBOOTED="false"

    for _ in $(seq 60); do
        NEW_INIT=$(hyperve info foo | awk '/^PID:/ {print $2}' || true)

        # If init process is running, check if is old or new process.
        if [ -n "${NEW_INIT}" ]; then
            if [ "${OLD_INIT}" != "${NEW_INIT}" ]; then
                REBOOTED="true"
                break
            else
                hyperve exec foo -- reboot || true # Signal to running old init process to reboot if not rebooted yet.
            fi
        fi

        sleep 0.5
    done

    [ "${REBOOTED}" = "true" ]

    hyperve publish foo --alias foo --force
    hyperve image delete foo

    hyperve restart -f foo
    hyperve stop foo --force
    ! hyperve list | grep -q foo || false

    # Test renaming/deletion of the default profile
    ! hyperve profile rename default foobar || false
    ! hyperve profile delete default || false

    hyperve init testimage c1
    result="$(! hyperve config device override c1 root pool=bla 2>&1)"
    if ! echo "${result}" | grep "Error: Cannot update root disk device pool name"; then
        echo "Should fail device override because root disk device storage pool cannot be changed."
        false
    fi

    hyperve rm -f c1

    # Should fail to override root device storage pool when the new pool does not exist.
    ! hyperve init testimage c1 -d root,pool=bla || false

    # Should succeed in overriding root device storage pool when the pool does exist and the override occurs at create time.
    hyperve storage create bla dir
    hyperve init testimage c1 -d root,pool=bla
    hyperve config show c1 --expanded | grep -Pz '  root:\n    path: /\n    pool: bla\n    type: disk\n'

    hyperve storage volume create bla vol1
    hyperve storage volume create bla vol2
    hyperve config device add c1 dev disk source=vol1 pool=bla path=/vol

    # Should not be able to override a device that is not part of a profile (i.e. has been specifically added).
    result="$(! hyperve config device override c1 dev source=vol2 2>&1)"
    if ! echo "${result}" | grep "Error: The device already exists"; then
        echo "Should fail because device is defined against the instance not the profile."
        false
    fi

    hyperve rm -f c1
    hyperve storage volume delete bla vol1
    hyperve storage volume delete bla vol2
    hyperve storage delete bla

    # Test rebuilding an instance with its original image.
    hyperve init testimage c1
    hyperve start c1
    hyperve exec c1 -- touch /data.txt
    hyperve stop c1
    hyperve rebuild testimage c1
    hyperve start c1
    ! hyperve exec c1 -- stat /data.txt || false
    hyperve delete c1 -f

    # Test a forced rebuild
    hyperve launch testimage c1
    ! hyperve rebuild testimage c1 || false
    hyperve rebuild testimage c1 --force
    hyperve delete c1 -f

    # Test rebuilding an instance with a new image.
    hyperve init c1 --empty
    hyperve rebuild testimage c1
    hyperve start c1
    hyperve delete c1 -f

    # Test rebuilding an instance with an empty file system.
    hyperve init testimage c1
    hyperve rebuild c1 --empty
    ! hyperve config show c1 | grep -q 'image.*' || false
    hyperve delete c1 -f

    # Test assigning an empty profile (with no root disk device) to an instance.
    hyperve init testimage c1
    hyperve profile create foo
    ! hyperve profile assign c1 foo || false
    hyperve profile delete foo
    hyperve delete -f c1

    # Multiple ephemeral instances delete
    hyperve launch testimage c1
    hyperve launch testimage c2
    hyperve launch testimage c3

    hyperve delete -f c1 c2 c3
    remaining_instances="$(hyperve list --format csv)"
    [ -z "${remaining_instances}" ]

    # Test autorestart mechanism
    hyperve launch testimage c1 -c boot.autorestart=true

    # 10 restarts in 1 minute should disable auto-restart.
    # We minimize the sleep time to ensure that we manage the restarts inside the deadline
    for _ in $(seq 10); do
        retries=0
        PID=""
        while [ -z "$PID" ] && [ "$retries" -lt 5 ]; do
            PID=$(hyperve info c1 | awk '/^PID/ {print $2}')
            if [ -z "$PID" ]; then
                sleep 1
                retries=$((retries + 1))
            fi
            echo "PID = $PID, retries = $retries"
        done

        if [ -n "$PID" ]; then
            kill -9 "$PID"
        else
            echo "Failed to get PID after 5 retries"
            break
        fi
        sleep 1
    done

    # The 10th restart should've occurred. Wait for state to be reflected, and verified as running
    sleep 2
    [ "$(hyperve list -cs -fcsv c1)" = "RUNNING" ] || false

    PID=$(hyperve info c1 | awk '/^PID/ {print $2}')
    kill -9 "${PID}"
    sleep 3

    [ "$(hyperve list -cs -fcsv c1)" = "STOPPED" ] || false
    hyperve delete -f c1
}
