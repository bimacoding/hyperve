test_storage_volume_import() {
    head -c 25M /dev/urandom > foo.iso
    truncate -s 25MiB foo.img

    ensure_import_testimage

    # import ISO as storage volume
    hyperve storage volume import "hypervetest-$(basename "${HYPERVE_DIR}")" ./foo.iso foo
    hyperve storage volume import "hypervetest-$(basename "${HYPERVE_DIR}")" ./foo.img --type=iso foobar
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foo | grep -q 'content_type: iso'
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foobar | grep -q 'content_type: iso'

    # delete an ISO storage volume and re-import it
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" foo
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" foobar

    hyperve storage volume import "hypervetest-$(basename "${HYPERVE_DIR}")" ./foo.iso foo
    hyperve storage volume import "hypervetest-$(basename "${HYPERVE_DIR}")" ./foo.img --type=iso foobar
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foo | grep -q 'content_type: iso'
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foobar | grep -q 'content_type: iso'

    # snapshots are disabled for ISO storage volumes
    ! hyperve storage volume snapshot create "hypervetest-$(basename "${HYPERVE_DIR}")" foo || false

    # exporting an ISO storage volume returns the ISO file unchanged
    hyperve storage volume export "hypervetest-$(basename "${HYPERVE_DIR}")" foo foo.new.iso
    cmp -s foo.iso foo.new.iso || false

    # cannot attach ISO storage volumes to containers
    hyperve init testimage c1
    ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" foo c1 || false

    # cannot change storage volume config
    ! hyperve storage volume set "hypervetest-$(basename "${HYPERVE_DIR}")" foo size=1GiB || false

    # copy volume
    hyperve storage volume copy "hypervetest-$(basename "${HYPERVE_DIR}")"/foo "hypervetest-$(basename "${HYPERVE_DIR}")"/bar
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" bar | grep -q 'content_type: iso'

    # the copy holds the same data
    hyperve storage volume export "hypervetest-$(basename "${HYPERVE_DIR}")" bar bar.new.iso
    cmp -s foo.iso bar.new.iso || false

    # cannot refresh copy
    ! hyperve storage volume copy "hypervetest-$(basename "${HYPERVE_DIR}")"/foo "hypervetest-$(basename "${HYPERVE_DIR}")"/bar --refresh || false

    # can change description
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foo | sed 's/^description:.*/description: foo/' | hyperve storage volume edit "hypervetest-$(basename "${HYPERVE_DIR}")" foo
    hyperve storage volume show "hypervetest-$(basename "${HYPERVE_DIR}")" foo | grep -q 'description: foo'

    # cleanup
    hyperve delete -f c1
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" foo
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" bar
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" foobar

    rm -f foo.iso foo.img foo.new.iso bar.new.iso
}
