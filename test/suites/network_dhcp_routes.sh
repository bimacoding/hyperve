test_network_dhcp_routes() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # bridge network
    hyperve network create inct$$
    hyperve network set inct$$ ipv4.address 10.13.37.1/24
    hyperve network set inct$$ ipv4.dhcp.routes 1.2.0.0/16,10.13.37.5,2.3.0.0/16,10.13.37.7

    hyperve launch testimage nettest -n inct$$

    cat > "${TEST_DIR}"/udhcpc.sh << EOL
#!/bin/sh
[ "\$1" = "bound" ] && echo "STATICROUTES: \$staticroutes"
EOL

    hyperve file push "${TEST_DIR}/udhcpc.sh" nettest/udhcpc.sh
    hyperve exec nettest -- chmod a+rx /udhcpc.sh

    staticroutes_output=$(hyperve exec nettest -- udhcpc -s /udhcpc.sh 2> /dev/null | grep STATICROUTES)

    echo "$staticroutes_output" | grep -q "1.2.0.0/16 10.13.37.5"
    echo "$staticroutes_output" | grep -q "2.3.0.0/16 10.13.37.7"

    hyperve delete nettest -f

    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: Skipping OCI tests as running offline"
    else
        ensure_has_localhost_remote "${HYPERVE_ADDR}"

        hyperve remote add docker https://docker.io --protocol=oci
        hyperve launch docker:alpine nettest --network=inct$$

        hyperve exec nettest -- ip route list | grep -q "1.2.0.0/16 via 10.13.37.5"
        hyperve exec nettest -- ip route list | grep -q "2.3.0.0/16 via 10.13.37.7"

        hyperve delete -f nettest
        hyperve remote remove docker
    fi

    hyperve network delete inct$$

    # ovn network
    if hyperve network create inct$$ -t ovn network=none; then
        hyperve network set inct$$ ipv4.address 10.13.37.1/24
        hyperve network set inct$$ ipv4.dhcp.routes 1.2.0.0/16,10.13.37.5,2.3.0.0/16,10.13.37.7

        hyperve launch testimage nettest -n inct$$

        hyperve file push "${TEST_DIR}/udhcpc.sh" nettest/udhcpc.sh
        hyperve exec nettest -- chmod a+rx /udhcpc.sh

        staticroutes_output=$(hyperve exec nettest -- udhcpc -s /udhcpc.sh 2> /dev/null | grep STATICROUTES)

        echo "$staticroutes_output" | grep -q "1.2.0.0/16 10.13.37.5"
        echo "$staticroutes_output" | grep -q "2.3.0.0/16 10.13.37.7"

        hyperve delete nettest -f
        hyperve network delete inct$$
    else
        echo "==> SKIP: Skipping OVN tests"
    fi
}
