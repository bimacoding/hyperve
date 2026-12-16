test_storage_volume_attach() {
    # Check that we have a big enough range for this test
    if [ ! -e /etc/subuid ] && [ ! -e /etc/subgid ]; then
        UIDs=1000000000
        GIDs=1000000000
        UID_BASE=1000000
        GID_BASE=1000000
    else
        UIDs=0
        GIDs=0
        UID_BASE=0
        GID_BASE=0
        LARGEST_UIDs=0
        LARGEST_GIDs=0

        # shellcheck disable=SC2013
        for entry in $(grep ^root: /etc/subuid); do
            COUNT=$(echo "${entry}" | cut -d: -f3)
            UIDs=$((UIDs + COUNT))

            if [ "${COUNT}" -gt "${LARGEST_UIDs}" ]; then
                LARGEST_UIDs=${COUNT}
                UID_BASE=$(echo "${entry}" | cut -d: -f2)
            fi
        done

        # shellcheck disable=SC2013
        for entry in $(grep ^root: /etc/subgid); do
            COUNT=$(echo "${entry}" | cut -d: -f3)
            GIDs=$((GIDs + COUNT))

            if [ "${COUNT}" -gt "${LARGEST_GIDs}" ]; then
                LARGEST_GIDs=${COUNT}
                GID_BASE=$(echo "${entry}" | cut -d: -f2)
            fi
        done
    fi

    ensure_import_testimage

    # create storage volume
    hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume

    # create containers
    hyperve launch testimage c1 -c security.privileged=true
    hyperve launch testimage c2

    # Attach to a single privileged container
    hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume c1 testvolume testvolume
    PATH_TO_CHECK="${HYPERVE_DIR}/storage-pools/hypervetest-$(basename "${HYPERVE_DIR}")/custom/default_testvolume"
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "0:0" ]

    # make container unprivileged
    hyperve config set c1 security.privileged false
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "0:0" ]

    if [ "${UIDs}" -lt 500000 ] || [ "${GIDs}" -lt 500000 ]; then
        echo "==> SKIP: The storage volume attach test requires at least 500000 uids and gids"
        hyperve rm -f c1 c2
        hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume
        return
    fi

    # restart
    hyperve restart --force c1
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "${UID_BASE}:${GID_BASE}" ]

    # give container isolated id mapping
    hyperve config set c1 security.idmap.isolated true
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "${UID_BASE}:${GID_BASE}" ]

    # restart
    hyperve restart --force c1

    # get new isolated base ids
    ISOLATED_UID_BASE="$(hyperve exec c1 -- cat /proc/self/uid_map | awk '{print $2}')"
    ISOLATED_GID_BASE="$(hyperve exec c1 -- cat /proc/self/gid_map | awk '{print $2}')"
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "${ISOLATED_UID_BASE}:${ISOLATED_GID_BASE}" ]

    ! hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume c2 testvolume testvolume || false

    # give container standard mapping
    hyperve config set c1 security.idmap.isolated false
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "${ISOLATED_UID_BASE}:${ISOLATED_GID_BASE}" ]

    # restart
    hyperve restart --force c1
    [ "$(stat -c %u:%g "${PATH_TO_CHECK}")" = "${UID_BASE}:${GID_BASE}" ]

    # attach second container
    hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume c2 testvolume testvolume

    # check that setting perms on the root of the custom volume persists after a reboot.
    hyperve exec c2 -- stat -c '%a' /testvolume | grep 711
    hyperve exec c2 -- chmod 0700 /testvolume
    hyperve exec c2 -- stat -c '%a' /testvolume | grep 700
    hyperve restart --force c2
    hyperve exec c2 -- stat -c '%a' /testvolume | grep 700

    # delete containers
    hyperve delete -f c1
    hyperve delete -f c2
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume

    # Starting a container must not trip over another one sharing the volume that is still being created.
    hyperve storage volume create "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-creating
    hyperve init testimage c3
    hyperve init testimage c4
    hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-creating c3 testvolume /testvolume
    hyperve storage volume attach "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-creating c4 testvolume /testvolume

    # Drop c4's idmap the way it looks before its creation sets one.
    hyperve admin sql global "DELETE FROM instances_config WHERE key IN ('volatile.idmap.next', 'volatile.idmap.current', 'volatile.last_state.idmap') AND instance_id = (SELECT id FROM instances WHERE name = 'c4' AND project_id = (SELECT id FROM projects WHERE name = 'default'))"
    hyperve start c3
    hyperve exec c3 -- stat /testvolume

    hyperve delete -f c3
    hyperve delete -f c4
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-creating

    # Test attaching with --create to an existing container.
    hyperve launch testimage c1
    hyperve storage volume attach --create "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-create c1 testvolume-create /testvolume-create
    hyperve exec c1 -- stat /testvolume-create
    hyperve delete -f c1
    hyperve storage volume delete "hypervetest-$(basename "${HYPERVE_DIR}")" testvolume-create
}
