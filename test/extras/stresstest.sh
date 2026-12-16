#!/bin/bash
export PATH="$GOPATH/bin:$PATH"

# /tmp isn't mounted exec on most systems, so we can't actually start
# containers that are created there.
SRC_DIR="$(pwd)"
HYPERVE_DIR="$(mktemp -d -p "$(pwd)")"
chmod 777 "${HYPERVE_DIR}"
HYPERVE_CONF="$(mktemp -d)"
export SRC_DIR HYPERVE_DIR HYPERVE_CONF
export HYPERVE_FUIDMAP_DIR="${HYPERVE_DIR}/fuidmap"
mkdir -p "${HYPERVE_FUIDMAP_DIR}"
BASEURL=https://127.0.0.1:18443
RESULT=failure

set -e
if [ -n "$HYPERVE_DEBUG" ]; then
    set -x
    debug=--debug
fi

echo "==> Running the HyperVE testsuite"

BASEURL=https://127.0.0.1:18443
my_curl() {
    curl -k -s --cert "${HYPERVE_CONF}/client.crt" --key "${HYPERVE_CONF}/client.key" "${@}"
}

wait_for() {
    op="$("${@}" | jq -r .operation)"
    my_curl "$BASEURL$op/wait"
}

hyperve() {
    INJECTED=0
    CMD="$(command -v hyperve)"
    for arg in "${@}"; do
        if [ "$arg" = "--" ]; then
            INJECTED=1
            CMD="$CMD $debug"
            CMD="$CMD --"
        else
            CMD="$CMD \"$arg\""
        fi
    done

    if [ "$INJECTED" = "0" ]; then
        CMD="$CMD $debug"
    fi

    eval "$CMD"
}

cleanup() {
    read -rp "Tests Completed ($RESULT): hit enter to continue" _
    echo "==> Cleaning up"

    # Try to stop all the containers
    my_curl "$BASEURL/1.0/instances" | jq -r .metadata[] 2> /dev/null | while read -r line; do
        wait_for my_curl -X PUT "$BASEURL$line/state" -d "{\"action\":\"stop\",\"force\":true}"
    done

    # kill the daemons which share our pgrp as parent
    mygrp="$(awk '{ print $5 }' /proc/self/stat)"
    for p in $(pidof hyperve); do
        pgrp="$(awk '{ print $5 }' "/proc/$p/stat")"
        if [ "$pgrp" = "$mygrp" ]; then
            do_kill_hyperve "$p"
        fi
    done

    # Apparently we need to wait a while for everything to die
    sleep 3
    rm -Rf "${HYPERVE_DIR}"
    rm -Rf "${HYPERVE_CONF}"

    echo ""
    echo ""
    echo "==> Test result: $RESULT"
}

trap cleanup EXIT HUP INT TERM

if ! command -v hyperve > /dev/null; then
    echo "==> Couldn't find hyperve" && false
fi

spawn_hyperve() {
    # HYPERVE_DIR is local here because since `inc` is actually a function, it
    # overwrites the environment and we would lose HYPERVE_DIR's value otherwise.
    local HYPERVE_DIR

    addr=$1
    hypervedir=$2
    shift
    shift
    echo "==> Spawning hyperved on $addr in $hypervedir"
    HYPERVE_DIR="$hypervedir" hyperved "${debug}" "${@}" > "$hypervedir/hyperve.log" 2>&1 &

    echo "==> Confirming hyperved on $addr is responsive"
    HYPERVE_DIR="$hypervedir" hyperve admin waitready

    echo "==> Binding to network"
    HYPERVE_DIR="$hypervedir" hyperve config set core.https_address "$addr"
}

spawn_hyperve 127.0.0.1:18443 "$HYPERVE_DIR"

## tests go here
if [ ! -e "$HYPERVE_TEST_IMAGE" ]; then
    echo "Please define HYPERVE_TEST_IMAGE"
    false
fi
hyperve image import "$HYPERVE_TEST_IMAGE" --alias busybox

hyperve image list
hyperve list

NUMCREATES=5
createthread() {
    echo "createthread: I am $$"
    for i in $(seq "$NUMCREATES"); do
        echo "createthread: starting loop $i out of $NUMCREATES"
        declare -a pids
        for j in $(seq 20); do
            hyperve launch busybox "b.$i.$j" &
            pids[j]=$!
        done
        for j in $(seq 20); do
            # ignore errors if the task has already exited
            wait "${pids[j]}" 2> /dev/null || true
        done
        echo "createthread: deleting..."
        for j in $(seq 20); do
            hyperve delete "b.$i.$j" &
            pids[j]=$!
        done
        for j in $(seq 20); do
            # ignore errors if the task has already exited
            wait "${pids[j]}" 2> /dev/null || true
        done
    done
    exit 0
}

listthread() {
    echo "listthread: I am $$"
    while true; do
        hyperve list
        sleep 2s
    done
    exit 0
}

configthread() {
    echo "configthread: I am $$"
    for i in $(seq 20); do
        hyperve profile create "p$i"
        hyperve profile set "p$i" limits.memory 100MiB
        hyperve profile delete "p$i"
    done
    exit 0
}

disturbthread() {
    echo "disturbthread: I am $$"
    while true; do
        hyperve profile create empty
        hyperve init busybox disturb1
        hyperve profile assign disturb1 empty
        hyperve start disturb1
        hyperve exec disturb1 -- ps -ef
        hyperve stop disturb1 --force
        hyperve delete disturb1
        hyperve profile delete empty
    done
    exit 0
}

echo "Starting create thread"
createthread 2>&1 | tee "$HYPERVE_DIR/createthread.out" &
p1=$!

echo "starting the disturb thread"
disturbthread 2>&1 | tee "$HYPERVE_DIR/disturbthread.out" &
pdisturb=$!

echo "Starting list thread"
listthread 2>&1 | tee "$HYPERVE_DIR/listthread.out" &
p2=$!
echo "Starting config thread"
configthread 2>&1 | tee "$HYPERVE_DIR/configthread.out" &
p3=$!

# wait for listthread to finish
wait "$p1"
# and configthread, it should be quick
wait "$p3"

echo "The creation loop is done, killing the list and disturb threads"

kill "$p2"
wait "$p2" || true

kill "$pdisturb"
wait "$pdisturb" || true

RESULT=success
