# Test API filtering.
test_filtering() {
    # shellcheck disable=2039,3043
    local HYPERVE_DIR

    HYPERVE_FILTERING_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)

    spawn_hyperve "${HYPERVE_FILTERING_DIR}" true

    (
        set -e
        # shellcheck disable=SC2034,SC2030
        HYPERVE_DIR="${HYPERVE_FILTERING_DIR}"

        ensure_import_testimage

        hyperve init testimage c1
        hyperve init testimage c2
        hyperve project create foo
        hyperve profile create foo
        hyperve network zone create foo
        hyperve network zone record create foo foo
        hyperve network zone record create foo bar
        hyperve network zone create bar
        hyperve network integration create foo ovn
        hyperve network integration create bar ovn

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/instances" --data-urlencode "recursion=0" --data-urlencode "filter=name eq c1" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/instances" --data-urlencode "recursion=1" --data-urlencode "filter=name eq c1" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/instances" --data-urlencode "recursion=2" --data-urlencode "filter=name eq c1" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/images" --data-urlencode "recursion=0" --data-urlencode "filter=properties.os eq BusyBox" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/images" --data-urlencode "recursion=1" --data-urlencode "filter=properties.os eq Ubuntu" | jq ".metadata | length")
        [ "${count}" = "0" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/images" --data-urlencode "recursion=0" --data-urlencode "filter=properties.os eq BusyBox" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/projects" --data-urlencode "recursion=0" --data-urlencode "filter=name eq foo" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/profiles" --data-urlencode "recursion=0" --data-urlencode "filter=name eq foo" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/network-zones" --data-urlencode "recursion=0" --data-urlencode "filter=name eq foo" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/network-zones/foo/records" --data-urlencode "recursion=0" --data-urlencode "filter=name eq foo" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        count=$(curl -G --unix-socket "$HYPERVE_DIR/unix.socket" "hyperve/1.0/network-integrations" --data-urlencode "recursion=0" --data-urlencode "filter=name eq foo" | jq ".metadata | length")
        [ "${count}" = "1" ] || false

        hyperve delete c1
        hyperve delete c2
        hyperve project delete foo
        hyperve profile delete foo
        hyperve network zone delete foo
        hyperve network zone delete bar
        hyperve network integration delete foo
        hyperve network integration delete bar
    )

    kill_hyperve "${HYPERVE_FILTERING_DIR}"
}
