test_network_peers() {
    if ! hyperve network create inct$$-ovn1 -t ovn network=none; then
        echo "==> SKIP: Skipping OVN tests"
        return
    fi

    hyperve network create inct$$-ovn2 -t ovn network=none

    hyperve network peer create inct$$-ovn1 inct$$-peer-1-2 inct$$-ovn2
    hyperve network peer create inct$$-ovn2 inct$$-peer-2-1 inct$$-ovn1
    hyperve network peer list inct$$-ovn1 | grep inct$$-peer-1-2 | grep -q CREATED

    hyperve network peer delete inct$$-ovn1 inct$$-peer-1-2
    hyperve network peer delete inct$$-ovn2 inct$$-peer-2-1
    hyperve network delete inct$$-ovn1
    hyperve network delete inct$$-ovn2
}
