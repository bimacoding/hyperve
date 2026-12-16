ensure_removed() {
    bad=0
    hyperve exec foo -- stat /dev/ttyS0 && bad=1
    if [ "${bad}" -eq 1 ]; then
        echo "device should have been removed; $*"
        false
    fi
}

dounixdevtest() {
    hyperve start foo
    hyperve config device add foo tty unix-char "$@"
    hyperve exec foo -- stat /dev/ttyS0
    hyperve restart foo --force
    hyperve exec foo -- stat /dev/ttyS0
    hyperve config device remove foo tty
    ensure_removed "was not hot-removed"
    hyperve restart foo --force
    ensure_removed "removed device re-appeared after container reboot"
    hyperve stop foo --force
}

testunixdevs() {
    if [ ! -e /dev/ttyS0 ] || [ ! -e /dev/ttyS1 ]; then
        echo "==> SKIP: /dev/ttyS0 or /dev/ttyS1 are missing"
        return
    fi

    echo "Testing passing char device /dev/ttyS0"
    dounixdevtest path=/dev/ttyS0

    echo "Testing passing char device 4 64"
    dounixdevtest path=/dev/ttyS0 major=4 minor=64

    echo "Testing passing char device source=/dev/ttyS0"
    dounixdevtest source=/dev/ttyS0

    echo "Testing passing char device path=/dev/ttyS0 source=/dev/ttyS0"
    dounixdevtest path=/dev/ttyS0 source=/dev/ttyS0

    echo "Testing passing char device path=/dev/ttyS0 source=/dev/ttyS1"
    dounixdevtest path=/dev/ttyS0 source=/dev/ttyS1
}

ensure_fs_unmounted() {
    bad=0
    hyperve exec foo -- mountpoint /mnt/hello && bad=1
    if [ "${bad}" -eq 1 ]; then
        echo "device should have been removed; $*"
        false
    fi
}

testloopmounts() {
    loopfile=$(mktemp -p "${TEST_DIR}" loop_XXX)
    dd if=/dev/zero of="${loopfile}" bs=1M seek=200 count=1
    mkfs.ext4 -F "${loopfile}"

    lpath=$(losetup --show -f "${loopfile}")
    if [ ! -e "${lpath}" ]; then
        echo "failed to setup loop"
        false
    fi
    echo "${lpath}" >> "${TEST_DIR}/loops"

    mkdir -p "${TEST_DIR}/mnt"
    mount "${lpath}" "${TEST_DIR}/mnt" || {
        echo "loop mount failed"
        return
    }
    touch "${TEST_DIR}/mnt/hello"
    umount -l "${TEST_DIR}/mnt"
    hyperve start foo
    hyperve config device add foo mnt disk source="${lpath}" path=/mnt
    hyperve exec foo -- stat /mnt/hello
    # Note - we need to add a set_running_config_item to lxc
    # or work around its absence somehow.  Once that's done, we
    # can run the following two lines:
    #hyperve exec foo -- reboot
    #hyperve exec foo -- stat /mnt/hello
    hyperve restart foo --force
    hyperve exec foo -- stat /mnt/hello
    hyperve config device remove foo mnt
    ensure_fs_unmounted "fs should have been hot-unmounted"
    hyperve restart foo --force
    ensure_fs_unmounted "removed fs re-appeared after restart"
    hyperve stop foo --force
    losetup -d "${lpath}"
    sed -i "\\|^${lpath}|d" "${TEST_DIR}/loops"
}

test_mount_order() {
    mkdir -p "${TEST_DIR}/order/empty"
    mkdir -p "${TEST_DIR}/order/full"
    touch "${TEST_DIR}/order/full/filler"

    # The idea here is that sometimes (depending on how golang randomizes the
    # config) the empty dir will have the contents of full in it, but sometimes
    # it won't depending on whether the devices below are processed in order or
    # not. This should not be racy, and they should *always* be processed in path
    # order, so the filler file should always be there.
    hyperve config device add foo order disk source="${TEST_DIR}/order" path=/mnt
    hyperve config device add foo orderFull disk source="${TEST_DIR}/order/full" path=/mnt/empty

    hyperve start foo
    hyperve exec foo -- cat /mnt/empty/filler
    hyperve stop foo --force
}

test_config_profiles() {
    # Unset HYPERVE_DEVMONITOR_DIR as this test uses devices in /dev instead of TEST_DIR.
    unset HYPERVE_DEVMONITOR_DIR
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    ensure_import_testimage

    hyperve init testimage foo -s "hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile list | grep default

    # let's check that 'hyperve config profile' still works while it's deprecated
    hyperve config profile list | grep default

    # setting an invalid config item should error out when setting it, not get
    # into the database and never let the user edit the container again.
    ! hyperve config set foo raw.lxc lxc.notaconfigkey=invalid || false

    # validate unsets
    hyperve profile set default user.foo bar
    hyperve profile show default | grep -q user.foo
    hyperve profile unset default user.foo
    ! hyperve profile show default | grep -q user.foo || false

    hyperve profile device set default eth0 limits.egress 100Mbit
    hyperve profile show default | grep -q limits.egress
    hyperve profile device unset default eth0 limits.egress
    ! hyperve profile show default | grep -q limits.egress || false

    # check that various profile application mechanisms work
    hyperve profile create one
    hyperve profile create two
    hyperve profile assign foo one two
    [ "$(hyperve list -f json foo | jq -r '.[0].profiles | join(" ")')" = "one two" ]
    hyperve profile assign foo --no-profiles
    [ "$(hyperve list -f json foo | jq -r '.[0].profiles | join(" ")')" = "" ]
    hyperve profile apply foo one # backwards compat check with `hyperve profile apply`
    [ "$(hyperve list -f json foo | jq -r '.[0].profiles | join(" ")')" = "one" ]
    hyperve profile assign foo --no-profiles
    hyperve profile add foo one
    [ "$(hyperve list -f json foo | jq -r '.[0].profiles | join(" ")')" = "one" ]
    hyperve profile remove foo one
    [ "$(hyperve list -f json foo | jq -r '.[0].profiles | join(" ")')" = "" ]

    # check that we can create a profile with a description
    hyperve profile create foo --description bar
    hyperve profile ls | grep -q bar
    hyperve profile delete foo

    hyperve profile create stdintest
    echo "BADCONF" | hyperve profile set stdintest user.user_data -
    hyperve profile show stdintest | grep BADCONF
    hyperve profile delete stdintest

    echo "BADCONF" | hyperve config set foo user.user_data -
    hyperve config show foo | grep BADCONF
    hyperve config unset foo user.user_data

    mkdir -p "${TEST_DIR}/mnt1"
    hyperve config device add foo mnt1 disk source="${TEST_DIR}/mnt1" path=/mnt1 readonly=true
    hyperve profile create onenic
    hyperve profile device add onenic eth0 nic nictype=p2p
    hyperve profile assign foo onenic
    hyperve profile create unconfined

    hyperve profile set unconfined raw.lxc "lxc.apparmor.profile=unconfined"

    hyperve profile assign foo onenic unconfined

    # test profile rename
    hyperve profile create foo
    hyperve profile rename foo bar
    hyperve profile list | grep -qv foo # the old name is gone
    hyperve profile delete bar

    hyperve config device list foo | grep mnt1
    hyperve config device show foo | grep "/mnt1"
    hyperve config show foo | grep "onenic" -A1 | grep "unconfined"
    hyperve profile list | grep onenic
    hyperve profile device list onenic | grep eth0
    hyperve profile device show onenic | grep p2p

    # test live-adding a nic
    veth_host_name="veth$$"
    hyperve start foo
    hyperve exec foo -- cat /proc/self/mountinfo | grep -q "/mnt1.*ro,"
    ! hyperve config show foo | grep -q "raw.lxc" || false
    hyperve config show foo --expanded | grep -q "raw.lxc"
    ! hyperve config show foo | grep -v "volatile.eth0" | grep -q "eth0" || false
    hyperve config show foo --expanded | grep -v "volatile.eth0" | grep -q "eth0"
    hyperve config device add foo eth2 nic nictype=p2p name=eth10 host_name="${veth_host_name}"
    hyperve exec foo -- /sbin/ifconfig -a | grep eth0
    hyperve exec foo -- /sbin/ifconfig -a | grep eth10
    hyperve config device list foo | grep eth2
    hyperve config device remove foo eth2

    # test live-adding a disk
    mkdir "${TEST_DIR}/mnt2"
    touch "${TEST_DIR}/mnt2/hosts"
    hyperve config device add foo mnt2 disk source="${TEST_DIR}/mnt2" path=/mnt2 readonly=true
    hyperve exec foo -- cat /proc/self/mountinfo | grep -q "/mnt2.*ro,"
    hyperve exec foo -- ls /mnt2/hosts
    hyperve stop foo --force
    hyperve start foo
    hyperve exec foo -- ls /mnt2/hosts
    hyperve config device remove foo mnt2
    ! hyperve exec foo -- ls /mnt2/hosts || false
    hyperve stop foo --force
    hyperve start foo
    ! hyperve exec foo -- ls /mnt2/hosts || false
    hyperve stop foo --force

    hyperve config set foo user.prop value
    hyperve list user.prop=value | grep foo
    hyperve config unset foo user.prop

    # Test for invalid raw.lxc
    ! hyperve config set foo raw.lxc a || false
    ! hyperve profile set default raw.lxc a || false

    bad=0
    hyperve list user.prop=value | grep foo && bad=1
    if [ "${bad}" -eq 1 ]; then
        echo "property unset failed"
        false
    fi

    bad=0
    hyperve config set foo user.prop 2> /dev/null && bad=1
    if [ "${bad}" -eq 1 ]; then
        echo "property set succeeded when it shouldn't have"
        false
    fi

    # Test unsetting config keys
    hyperve config set core.metrics_authentication false
    [ "$(hyperve config get core.metrics_authentication)" = "false" ]

    hyperve config unset core.metrics_authentication
    [ -z "$(hyperve config get core.metrics_authentication)" ]

    # Validate user.* keys
    ! hyperve config set user.⍾ foo || false
    hyperve config set user.foo bar
    hyperve config unset user.foo

    testunixdevs

    testloopmounts

    test_mount_order

    hyperve delete foo

    hyperve init testimage foo -s "hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve profile assign foo onenic unconfined
    hyperve start foo

    if [ -e /sys/module/apparmor ]; then
        hyperve exec foo -- grep -xF unconfined /proc/self/attr/current
    fi
    hyperve exec foo -- ls /sys/class/net | grep eth0

    hyperve stop foo --force
    hyperve delete foo
}

test_config_device_names() {
    hyperve init --empty c1

    # Device names are limited to QEMU identifier characters on all instance types and in profiles.
    hyperve config device add c1 "a.b-c_d" none
    ! hyperve config device add c1 "a:b" none || false
    ! hyperve config device add c1 "a,b" none || false
    hyperve profile create p1
    ! hyperve profile device add p1 "a:b" none || false
    hyperve profile delete p1

    # Volatile keys of a device cover neither the instance itself nor a device extending its name.
    hyperve config device add c1 foo none
    hyperve config device add c1 foo.bar none
    hyperve config device add c1 last_state none

    # A device can't take over the volatile keys of another device though.
    ! hyperve config device add c1 foo.last_state none || false
    ! hyperve config device add c1 foo.last_state.vf none || false
    ! hyperve config device add c1 foo.io none || false
    hyperve config device add c1 x.last_state none
    ! hyperve config device add c1 x none || false
    hyperve config device remove c1 x.last_state
    hyperve config set c1 volatile.foo.hwaddr=00:16:3e:11:22:33 volatile.foo.bar.hwaddr=00:16:3e:44:55:66 volatile.last_state.power=STOPPED
    hyperve config device remove c1 foo last_state
    [ "$(hyperve config get c1 volatile.foo.hwaddr)" = "" ]
    [ "$(hyperve config get c1 volatile.foo.bar.hwaddr)" = "00:16:3e:44:55:66" ]
    [ "$(hyperve config get c1 volatile.last_state.power)" = "STOPPED" ]

    hyperve delete -f c1
}

test_config_edit() {
    if ! tty -s; then
        echo "==> SKIP: test_config_edit requires a terminal"
        return
    fi

    ensure_import_testimage

    hyperve init testimage foo -s "hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve config show foo | sed 's/^description:.*/description: bar/' | hyperve config edit foo
    hyperve config show foo | grep -q 'description: bar'

    # Check instance name is included in edit screen.
    cmd=$(
        unset -f hyperve
        command -v hyperve
    )
    output=$(EDITOR="cat" timeout --foreground 120 "${cmd}" config edit foo)
    echo "${output}" | grep "name: foo"

    # Check expanded config isn't included in edit screen.
    ! echo "${output}" | grep "expanded" || false

    hyperve delete foo
}

test_property() {
    ensure_import_testimage

    hyperve init testimage foo -s "hypervetest-$(basename "${HYPERVE_DIR}")"

    # Set a property of an instance
    hyperve config set foo description="a new description" --property
    # Check that the property is set
    hyperve config show foo | grep -q "description: a new description"

    # Unset a property of an instance
    hyperve config unset foo description --property
    # Check that the property is unset
    ! hyperve config show foo | grep -q "description: a new description" || false

    # Set a property of an instance (bool)
    hyperve config set foo ephemeral=true --property
    # Check that the property is set
    hyperve config show foo | grep -q "ephemeral: true"

    # Unset a property of an instance (bool)
    hyperve config unset foo ephemeral --property
    # Check that the property is unset (i.e false)
    hyperve config show foo | grep -q "ephemeral: false"

    # Create a snap of the instance to set its expiration timestamp
    hyperve snapshot create foo s1
    hyperve config set foo/s1 expires_at="2050-01-01T10:10:10.753398689-04:00" --property
    hyperve config get foo/s1 expires_at --property | grep -q "2050-01-01 10:10:10.753398689 -0400 -0400"
    hyperve config show foo/s1 | grep -q "expires_at: 2050-01-01T10:10:10.753398689-04:00"
    hyperve config unset foo/s1 expires_at --property
    hyperve config show foo/s1 | grep -q "expires_at: 0001-01-01T00:00:00Z"

    # Create a storage volume, create a volume snapshot and set its expiration timestamp
    # shellcheck disable=2039,3043
    local storage_pool
    storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"
    storage_volume="${storage_pool}-vol"

    hyperve storage volume create "${storage_pool}" "${storage_volume}"
    hyperve launch testimage c1 -s "${storage_pool}"

    # This will create a snapshot named 'snap0'
    hyperve storage volume snapshot create "${storage_pool}" "${storage_volume}"

    hyperve storage volume set "${storage_pool}" "${storage_volume}"/snap0 expires_at="2052-03-23T17:38:37.753398689-04:00" --property
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep 'expires_at: 2052-03-23T17:38:37.753398689-04:00'
    hyperve storage volume unset "${storage_pool}" "${storage_volume}"/snap0 expires_at --property
    hyperve storage volume snapshot show "${storage_pool}" "${storage_volume}" snap0 | grep 'expires_at: 0001-01-01T00:00:00Z'

    hyperve delete -f c1
    hyperve storage volume delete "${storage_pool}" "${storage_volume}"
    hyperve delete -f foo
}

test_config_edit_container_snapshot_pool_config() {
    # shellcheck disable=2034,2039,2155,3043
    local storage_pool="hypervetest-$(basename "${HYPERVE_DIR}")"

    ensure_import_testimage

    hyperve init testimage c1 -s "$storage_pool"
    hyperve snapshot create c1 s1
    # edit the container volume name
    hyperve storage volume show "$storage_pool" container/c1 |
        sed 's/^description:.*/description: bar/' |
        hyperve storage volume edit "$storage_pool" container/c1
    hyperve storage volume show "$storage_pool" container/c1 | grep -q 'description: bar'
    # edit the container snapshot volume name
    hyperve storage volume snapshot show "$storage_pool" container/c1 s1 |
        sed 's/^description:.*/description: baz/' |
        hyperve storage volume edit "$storage_pool" container/c1/s1
    hyperve storage volume snapshot show "$storage_pool" container/c1 s1 | grep -q 'description: baz'
    hyperve delete c1
}

test_container_metadata() {
    ensure_import_testimage
    hyperve init testimage c

    # metadata for the container are printed
    hyperve config metadata show c | grep -q BusyBox

    # metadata can be edited
    hyperve config metadata show c | sed 's/BusyBox/BB/' | hyperve config metadata edit c
    hyperve config metadata show c | grep -q BB

    # templates can be listed
    hyperve config template list c | grep -q template.tpl

    # template content can be returned
    hyperve config template show c template.tpl | grep -q "name:"

    # templates can be added
    hyperve config template create c my.tpl
    hyperve config template list c | grep -q my.tpl

    # template content can be updated
    echo "some content" | hyperve config template edit c my.tpl
    hyperve config template show c my.tpl | grep -q "some content"

    # templates can be removed
    hyperve config template delete c my.tpl
    ! hyperve config template list c | grep -q my.tpl || false

    hyperve delete c
}

test_container_snapshot_config() {
    if ! tty -s; then
        echo "==> SKIP: test_container_snapshot_config requires a terminal"
        return
    fi

    ensure_import_testimage

    hyperve init testimage foo -s "hypervetest-$(basename "${HYPERVE_DIR}")"
    hyperve snapshot create foo
    hyperve config show foo/snap0 | grep -q 'expires_at: 0001-01-01T00:00:00Z'

    echo 'expires_at: 2100-01-01T00:00:00Z' | hyperve config edit foo/snap0
    hyperve config show foo/snap0 | grep -q 'expires_at: 2100-01-01T00:00:00Z'

    # Remove expiry date using zero time
    echo 'expires_at: 0001-01-01T00:00:00Z' | hyperve config edit foo/snap0
    hyperve config show foo/snap0 | grep -q 'expires_at: 0001-01-01T00:00:00Z'

    echo 'expires_at: 2100-01-01T00:00:00Z' | hyperve config edit foo/snap0
    hyperve config show foo/snap0 | grep -q 'expires_at: 2100-01-01T00:00:00Z'

    # Remove expiry date using empty value
    echo 'expires_at:' | hyperve config edit foo/snap0
    hyperve config show foo/snap0 | grep -q 'expires_at: 0001-01-01T00:00:00Z'

    # Check instance name is included in edit screen.
    cmd=$(
        unset -f hyperve
        command -v hyperve
    )
    output=$(EDITOR="cat" timeout --foreground 120 "${cmd}" config edit foo/snap0)
    echo "${output}" | grep "name: snap0"

    # Check expanded config isn't included in edit screen.
    ! echo "${output}" | grep "expanded" || false

    hyperve delete -f foo
}
