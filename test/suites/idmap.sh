test_idmap() {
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

    if [ "${UIDs}" -lt 500000 ] || [ "${GIDs}" -lt 500000 ]; then
        echo "==> SKIP: The idmap test requires at least 500000 uids and gids"
        return
    fi

    # Setup daemon
    ensure_import_testimage

    # Check a normal, non-isolated container (full HyperVE id range)
    hyperve launch testimage idmap

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    if [ "$hyperve_backend" = "btrfs" ]; then
        hyperve exec idmap -- btrfs subvolume create -r /aaa || true
    fi

    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" = "${UID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" = "${GID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "${UIDs}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "${GIDs}" ]

    # Confirm that we don't allow double mappings
    ! echo "uid $((UID_BASE + 1)) 1000" | hyperve config set idmap raw.idmap - || false
    ! echo "gid $((GID_BASE + 1)) 1000" | hyperve config set idmap raw.idmap - || false

    # Convert container to isolated and confirm it's not using the first range
    hyperve config set idmap security.idmap.isolated true
    hyperve restart idmap --force
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" = "$((UID_BASE + 65536))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" = "$((GID_BASE + 65536))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "65536" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "65536" ]

    # Bump allocation size
    hyperve config set idmap security.idmap.size 100000
    hyperve restart idmap --force
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" != "${UID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" != "${GID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "100000" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "100000" ]

    # A fixed base isn't compatible with isolation.
    ! hyperve config set idmap security.idmap.base $((UID_BASE + 12345)) || false

    # Test using a custom base
    hyperve config unset idmap security.idmap.isolated
    hyperve config set idmap security.idmap.base $((UID_BASE + 12345))
    hyperve config set idmap security.idmap.size 110000
    hyperve restart idmap --force
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" = "$((UID_BASE + 12345))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" = "$((GID_BASE + 12345))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "110000" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "110000" ]

    # A fixed range can be shared and is avoided by isolated containers.
    hyperve launch testimage idmap-shared -c security.idmap.base=$((UID_BASE + 12345)) -c security.idmap.size=110000
    [ "$(hyperve exec idmap-shared -- cat /proc/self/uid_map | awk '{print $2}')" = "$((UID_BASE + 12345))" ]
    [ "$(hyperve exec idmap-shared -- cat /proc/self/uid_map | awk '{print $3}')" = "110000" ]
    hyperve init testimage idmap-iso -c security.idmap.isolated=true
    [ "$(hyperve config get idmap-iso volatile.idmap.base)" -ge "$((UID_BASE + 12345 + 110000))" ]
    hyperve delete -f idmap-shared idmap-iso

    # Switch back to full HyperVE range
    hyperve config unset idmap security.idmap.base
    hyperve config unset idmap security.idmap.size
    hyperve restart idmap --force
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" = "${UID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" = "${GID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "${UIDs}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "${GIDs}" ]
    hyperve delete idmap --force

    # Confirm id recycling
    hyperve launch testimage idmap -c security.idmap.isolated=true
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" = "$((UID_BASE + 65536))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" = "$((GID_BASE + 65536))" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "65536" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "65536" ]

    # Copy and check that the base differs
    hyperve copy idmap idmap1
    hyperve start idmap1
    [ "$(hyperve exec idmap1 -- cat /proc/self/uid_map | awk '{print $2}')" = "$((UID_BASE + 131072))" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/gid_map | awk '{print $2}')" = "$((GID_BASE + 131072))" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/uid_map | awk '{print $3}')" = "65536" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/gid_map | awk '{print $3}')" = "65536" ]

    # Reuse an exact-sized gap between two isolated containers.
    hyperve init testimage idmap-gap -c security.idmap.isolated=true
    GAP_BASE=$(hyperve config get idmap-gap volatile.idmap.base)
    hyperve init testimage idmap-after-gap -c security.idmap.isolated=true
    hyperve delete idmap-gap
    hyperve init testimage idmap-gap -c security.idmap.isolated=true
    [ "$(hyperve config get idmap-gap volatile.idmap.base)" = "${GAP_BASE}" ]
    hyperve delete idmap-gap idmap-after-gap

    # Check that concurrent creations get distinct isolated ranges.
    pids=""
    for i in 1 2 3 4 5 6 7 8; do
        hyperve init testimage "idmap-parallel-${i}" -c security.idmap.isolated=true &
        pids="${pids} $!"
    done

    for pid in ${pids}; do
        wait "${pid}"
    done

    bases=""
    for i in 1 2 3 4 5 6 7 8; do
        bases="${bases} $(hyperve config get "idmap-parallel-${i}" volatile.idmap.base)"
        hyperve delete "idmap-parallel-${i}"
    done

    [ "$(echo "${bases}" | tr ' ' '\n' | sed '/^$/d' | sort -u | wc -l)" = "8" ]

    # Validate non-overlapping maps
    hyperve exec idmap -- touch /a
    ! hyperve exec idmap -- chown 65536 /a || false
    hyperve exec idmap -- chown 65535 /a
    PID_1=$(hyperve info idmap | awk '/^PID/ {print $2}')
    UID_1=$(stat -c '%u' "/proc/${PID_1}/root/a")

    hyperve exec idmap1 -- touch /a
    PID_2=$(hyperve info idmap1 | awk '/^PID/ {print $2}')
    UID_2=$(stat -c '%u' "/proc/${PID_2}/root/a")

    [ "${UID_1}" != "${UID_2}" ]
    [ "${UID_2}" = "$((UID_1 + 1))" ]

    # Check profile inheritance
    hyperve profile create idmap
    hyperve profile set idmap security.idmap.isolated true
    hyperve profile set idmap security.idmap.size 100000

    hyperve launch testimage idmap2
    [ "$(hyperve exec idmap2 -- cat /proc/self/uid_map | awk '{print $2}')" = "${UID_BASE}" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/gid_map | awk '{print $2}')" = "${GID_BASE}" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/uid_map | awk '{print $3}')" = "${UIDs}" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/gid_map | awk '{print $3}')" = "${GIDs}" ]

    hyperve profile add idmap idmap
    hyperve profile add idmap1 idmap
    hyperve profile add idmap2 idmap
    hyperve restart idmap idmap1 idmap2 --force
    hyperve launch testimage idmap3 -p default -p idmap

    UID_1=$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')
    GID_1=$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $2}')" != "${UID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $2}')" != "${GID_BASE}" ]
    [ "$(hyperve exec idmap -- cat /proc/self/uid_map | awk '{print $3}')" = "100000" ]
    [ "$(hyperve exec idmap -- cat /proc/self/gid_map | awk '{print $3}')" = "100000" ]

    UID_2=$(hyperve exec idmap1 -- cat /proc/self/uid_map | awk '{print $2}')
    GID_2=$(hyperve exec idmap1 -- cat /proc/self/gid_map | awk '{print $2}')
    [ "$(hyperve exec idmap1 -- cat /proc/self/uid_map | awk '{print $2}')" != "${UID_BASE}" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/gid_map | awk '{print $2}')" != "${GID_BASE}" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/uid_map | awk '{print $3}')" = "100000" ]
    [ "$(hyperve exec idmap1 -- cat /proc/self/gid_map | awk '{print $3}')" = "100000" ]

    UID_3=$(hyperve exec idmap2 -- cat /proc/self/uid_map | awk '{print $2}')
    GID_3=$(hyperve exec idmap2 -- cat /proc/self/gid_map | awk '{print $2}')
    [ "$(hyperve exec idmap2 -- cat /proc/self/uid_map | awk '{print $2}')" != "${UID_BASE}" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/gid_map | awk '{print $2}')" != "${GID_BASE}" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/uid_map | awk '{print $3}')" = "100000" ]
    [ "$(hyperve exec idmap2 -- cat /proc/self/gid_map | awk '{print $3}')" = "100000" ]

    UID_4=$(hyperve exec idmap3 -- cat /proc/self/uid_map | awk '{print $2}')
    GID_4=$(hyperve exec idmap3 -- cat /proc/self/gid_map | awk '{print $2}')
    [ "$(hyperve exec idmap3 -- cat /proc/self/uid_map | awk '{print $2}')" != "${UID_BASE}" ]
    [ "$(hyperve exec idmap3 -- cat /proc/self/gid_map | awk '{print $2}')" != "${GID_BASE}" ]
    [ "$(hyperve exec idmap3 -- cat /proc/self/uid_map | awk '{print $3}')" = "100000" ]
    [ "$(hyperve exec idmap3 -- cat /proc/self/gid_map | awk '{print $3}')" = "100000" ]

    [ "${UID_1}" != "${UID_2}" ]
    [ "${UID_1}" != "${UID_3}" ]
    [ "${UID_1}" != "${UID_4}" ]
    [ "${UID_2}" != "${UID_3}" ]
    [ "${UID_2}" != "${UID_4}" ]
    [ "${UID_3}" != "${UID_4}" ]

    [ "${GID_1}" != "${GID_2}" ]
    [ "${GID_1}" != "${GID_3}" ]
    [ "${GID_1}" != "${GID_4}" ]
    [ "${GID_2}" != "${GID_3}" ]
    [ "${GID_2}" != "${GID_4}" ]
    [ "${UID_3}" != "${UID_4}" ]

    hyperve delete idmap1 idmap2 idmap3 --force

    # Test running out of ids
    ! hyperve launch testimage idmap1 -c security.idmap.isolated=true -c security.idmap.size=$((UIDs + 1)) || false

    # Test raw id maps
    (
        cat << EOF
uid ${UID_BASE} 1000000
gid $((GID_BASE + 1)) 1000000
both $((UID_BASE + 2)) 2000000
EOF
    ) | hyperve config set idmap raw.idmap -
    hyperve restart idmap --force
    PID=$(hyperve info idmap | awk '/^PID/ {print $2}')

    hyperve exec idmap -- touch /a
    hyperve exec idmap -- chown 1000000:1000000 /a
    [ "$(stat -c '%u:%g' "/proc/${PID}/root/a")" = "${UID_BASE}:$((GID_BASE + 1))" ]

    hyperve exec idmap -- touch /b
    hyperve exec idmap -- chown 2000000:2000000 /b
    [ "$(stat -c '%u:%g' "/proc/${PID}/root/b")" = "$((UID_BASE + 2)):$((GID_BASE + 2))" ]

    # Test id ranges
    (
        cat << EOF
uid $((UID_BASE + 10))-$((UID_BASE + 19)) 3000000-3000009
gid $((GID_BASE + 10))-$((GID_BASE + 19)) 3000000-3000009
both $((GID_BASE + 20))-$((GID_BASE + 29)) 4000000-4000009
EOF
    ) | hyperve config set idmap raw.idmap -
    hyperve restart idmap --force
    PID=$(hyperve info idmap | awk '/^PID/ {print $2}')

    hyperve exec idmap -- touch /c
    hyperve exec idmap -- chown 3000009:3000009 /c
    [ "$(stat -c '%u:%g' "/proc/${PID}/root/c")" = "$((UID_BASE + 19)):$((GID_BASE + 19))" ]

    hyperve exec idmap -- touch /d
    hyperve exec idmap -- chown 4000009:4000009 /d
    [ "$(stat -c '%u:%g' "/proc/${PID}/root/d")" = "$((UID_BASE + 29)):$((GID_BASE + 29))" ]

    # Test mapping host uid 0 into the container
    hyperve config set idmap raw.idmap="both 0 1000"
    hyperve restart idmap --force
    ROOT_UID=$(hyperve exec idmap -- cat /proc/self/uid_map | awk '$1 == 0 {print $2}')
    [ "$(stat -L -c '%u' "${HYPERVE_DIR}/containers/idmap")" = "${ROOT_UID}" ]
    hyperve exec idmap -- stat /dev/.hyperve-systemd-credentials

    hyperve delete idmap --force
}
