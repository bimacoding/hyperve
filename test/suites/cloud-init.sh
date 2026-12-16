test_cloud_init() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve init testimage c1
    ID1=$(hyperve config get c1 volatile.cloud-init.instance-id)
    [ -n "${ID1}" ]

    hyperve rename c1 c2
    ID2=$(hyperve config get c2 volatile.cloud-init.instance-id)
    [ -n "${ID2}" ] && [ "${ID2}" != "${ID1}" ]

    hyperve copy c2 c1
    ID3=$(hyperve config get c1 volatile.cloud-init.instance-id)
    [ -n "${ID3}" ] && [ "${ID3}" != "${ID2}" ]

    hyperve config set c1 cloud-init.user-data blah
    ID4=$(hyperve config get c1 volatile.cloud-init.instance-id)
    [ -n "${ID4}" ] && [ "${ID4}" != "${ID3}" ]

    hyperve config device override c1 eth0 user.foo=bar
    ID5=$(hyperve config get c1 volatile.cloud-init.instance-id)
    [ "${ID5}" = "${ID4}" ]

    hyperve config device set c1 eth0 name=foo
    ID6=$(hyperve config get c1 volatile.cloud-init.instance-id)
    [ -n "${ID6}" ] && [ "${ID6}" != "${ID5}" ]

    hyperve delete -f c1 c2
}
