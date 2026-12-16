file_check_pull_noderef() {
    hyperve file pull "$1" "filemanip$2" "${TEST_DIR}/tmpfile" --project=test
    [ -h "${TEST_DIR}/tmpfile" ]
    [ "$(readlink "${TEST_DIR}/tmpfile")" = "$3" ]
    rm "${TEST_DIR}/tmpfile"
}

file_check_push_noderef() {
    hyperve file push "$1" "${TEST_DIR}$2" filemanip/tmpfile --project=test
    hyperve exec filemanip --project=test -- [ -h /tmpfile ]
    [ "$(hyperve exec filemanip readlink /tmpfile --project=test)" = "${TEST_DIR}$3" ]
    hyperve file delete filemanip/tmpfile --project=test
}

file_check_pull_deref() {
    hyperve file pull "$1" "filemanip$2" "${TEST_DIR}/tmpfile" --project=test
    [ ! -h "${TEST_DIR}/tmpfile" ]
    [ "$(cat "${TEST_DIR}/tmpfile")" = "$3" ]
    rm "${TEST_DIR}/tmpfile"
}

file_check_push_deref() {
    hyperve file push "$1" "${TEST_DIR}$2" filemanip/tmpfile --project=test
    hyperve exec filemanip --project=test -- [ ! -h /tmpfile ]
    [ "$(hyperve file pull filemanip/tmpfile - --project=test)" = "$3" ]
    hyperve file delete filemanip/tmpfile --project=test
}

file_check_pull_noderef_dir() {
    hyperve file pull "$1" "filemanip$2" "${TEST_DIR}/tmpdir" --project=test
    [ -h "${TEST_DIR}/tmpdir/$3" ]
    [ "$(readlink "${TEST_DIR}/tmpdir/$3")" = "$4" ]
    rm -rf "${TEST_DIR}/tmpdir"
}

file_check_push_noderef_dir() {
    hyperve file push "$1" "${TEST_DIR}$2" filemanip/tmpdir --project=test
    hyperve exec filemanip --project=test -- [ -h "/tmpdir/$3" ]
    [ "$(hyperve exec filemanip readlink "/tmpdir/$3" --project=test)" = "${TEST_DIR}$4" ]
    hyperve file delete -f filemanip/tmpdir --project=test
}

file_check_pull_deref_dir() {
    hyperve file pull "$1" "filemanip$2" "${TEST_DIR}/tmpdir" --project=test
    [ ! -h "${TEST_DIR}/tmpdir/$3" ]
    [ "$(cat "${TEST_DIR}/tmpdir/$3")" = "$4" ]
    rm -rf "${TEST_DIR}/tmpdir"
}

file_check_push_deref_dir() {
    hyperve file push "$1" "${TEST_DIR}$2" filemanip/tmpdir --project=test
    hyperve exec filemanip --project=test -- [ ! -h "/tmpdir/$3" ]
    [ "$(hyperve file pull "filemanip/tmpdir/$3" - --project=test)" = "$4" ]
    hyperve file delete -f filemanip/tmpdir --project=test
}

test_filemanip() {
    # Workaround for shellcheck getting confused by "cd"
    set -e
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    echo "test" > "${TEST_DIR}"/filemanip

    hyperve project create test -c features.profiles=false -c features.images=false -c features.storage.volumes=false
    hyperve project switch test
    hyperve launch testimage filemanip
    hyperve exec filemanip --project=test -- ln -s /tmp/ /tmp/outside
    hyperve file push "${TEST_DIR}"/filemanip filemanip/tmp/outside/

    [ ! -f /tmp/filemanip ]
    hyperve exec filemanip --project=test -- ls /tmp/filemanip

    # missing files should return 404
    err=$(my_curl -o /dev/null -w "%{http_code}" -X GET "https://${HYPERVE_ADDR}/1.0/instances/filemanip/files?path=/tmp/foo")
    [ "${err}" -eq "404" ]

    # hyperve {push|pull} -r
    mkdir "${TEST_DIR}"/source
    mkdir "${TEST_DIR}"/source/another_level
    chown 1000:1000 "${TEST_DIR}"/source/another_level
    echo "foo" > "${TEST_DIR}"/source/foo
    echo "bar" > "${TEST_DIR}"/source/bar
    ln -s bar "${TEST_DIR}"/source/baz

    # Without --archive, ownership isn't preserved but permissions are.
    chmod 4750 "${TEST_DIR}"/source/foo
    hyperve file push -p -r "${TEST_DIR}"/source filemanip/tmp/ptest/source

    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/another_level)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/another_level)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "750" ]
    [ "$(hyperve exec filemanip --project=test -- readlink /tmp/ptest/source/baz)" = "bar" ]

    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    # With --archive, ownership, timestamps and special mode bits are preserved.
    touch -d @1000000000 "${TEST_DIR}"/source/foo
    hyperve file push -p -a "${TEST_DIR}"/source filemanip/tmp/ptest/source

    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "$(id -u)" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "$(id -g)" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/another_level)" = "1000" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/another_level)" = "1000" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "4750" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%Y" /tmp/ptest/source/foo)" = "1000000000" ]
    [ "$(hyperve exec filemanip --project=test -- readlink /tmp/ptest/source/baz)" = "bar" ]

    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source
    chmod 644 "${TEST_DIR}"/source/foo

    # Test pushing/pulling a file with spaces
    echo "foo" > "${TEST_DIR}/source/file with spaces"

    hyperve file push -p -r "${TEST_DIR}"/source filemanip/tmp/ptest
    hyperve exec filemanip --project=test -- find /tmp/ptest/source | grep -q "file with spaces"
    rm -rf "${TEST_DIR}/source/file with spaces"

    hyperve file pull -p -r filemanip/tmp/ptest "${TEST_DIR}/dest"
    find "${TEST_DIR}/dest/" | grep "file with spaces"
    rm -rf "${TEST_DIR}/dest"

    # Check that file permissions are not applied to intermediate directories
    hyperve file push -p --mode=400 "${TEST_DIR}"/source/foo \
        filemanip/tmp/ptest/d1/d2/foo

    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/d1)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/d1/d2)" = "755" ]

    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/d1

    # Special case where we are in the same directory as the one we are currently
    # created.
    oldcwd=$(pwd)
    cd "${TEST_DIR}"

    hyperve file push -r source filemanip/tmp/ptest

    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]

    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    # Special case where we are overriding combinations of UID/GID and mode, for both recursive and
    # non-recursive operations. Without --archive, ownership defaults to the volume's writer (root).

    hyperve file push -r --uid=1234 --gid=5678 source filemanip/tmp/ptest
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "5678" ]
    # The mode is NOT applied recursively.
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "644" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    hyperve file push -r --mode=751 source filemanip/tmp/ptest
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "751" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "0" ]
    # The mode is NOT applied recursively.
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "644" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    hyperve file push -r --uid=1234 --gid=5678 --mode=751 source filemanip/tmp/ptest
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "751" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "5678" ]
    # The mode is NOT applied recursively.
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "644" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    hyperve file push -pr --uid=1234 --gid=5678 source/foo filemanip/tmp/ptest/source/
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "644" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    hyperve file push -pr --mode=751 source/foo filemanip/tmp/ptest/source/
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "751" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    hyperve file push -pr --uid=1234 --gid=5678 --mode=751 source/foo filemanip/tmp/ptest/source/
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source/foo)" = "1234" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source/foo)" = "5678" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source/foo)" = "751" ]
    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/source

    # Special case where we are in the same directory as the one we are currently
    # created.
    cd source

    hyperve file push -a ./ filemanip/tmp/ptest

    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/another_level)" = "1000" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/another_level)" = "1000" ]

    hyperve exec filemanip --project=test -- rm -rf /tmp/ptest/*

    hyperve file push -r ../source filemanip/tmp/ptest

    [ "$(hyperve exec filemanip --project=test -- stat -c "%u" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%g" /tmp/ptest/source)" = "0" ]
    [ "$(hyperve exec filemanip --project=test -- stat -c "%a" /tmp/ptest/source)" = "755" ]

    # Switch back to old working directory.
    cd "${oldcwd}"

    mkdir "${TEST_DIR}"/dest
    hyperve exec filemanip --project=test -- chown 1000:1000 /tmp/ptest/source/foo
    hyperve exec filemanip --project=test -- chmod 4750 /tmp/ptest/source/foo
    hyperve exec filemanip --project=test -- touch -d @1000000000 /tmp/ptest/source/foo
    hyperve file pull -r filemanip/tmp/ptest/source "${TEST_DIR}"/dest

    [ "$(cat "${TEST_DIR}"/dest/source/foo)" = "foo" ]
    [ "$(cat "${TEST_DIR}"/dest/source/bar)" = "bar" ]

    # Without --archive, ownership isn't preserved but permissions are.
    [ "$(stat -c "%u" "${TEST_DIR}"/dest/source)" = "$(id -u)" ]
    [ "$(stat -c "%g" "${TEST_DIR}"/dest/source)" = "$(id -g)" ]
    [ "$(stat -c "%a" "${TEST_DIR}"/dest/source)" = "755" ]
    [ "$(stat -c "%u" "${TEST_DIR}"/dest/source/foo)" = "$(id -u)" ]
    [ "$(stat -c "%a" "${TEST_DIR}"/dest/source/foo)" = "750" ]
    rm -rf "${TEST_DIR}"/dest

    # With --archive, ownership, timestamps and special mode bits are preserved.
    mkdir "${TEST_DIR}"/dest
    hyperve file pull -a filemanip/tmp/ptest/source "${TEST_DIR}"/dest

    [ "$(stat -c "%u" "${TEST_DIR}"/dest/source)" = "0" ]
    [ "$(stat -c "%g" "${TEST_DIR}"/dest/source)" = "0" ]
    [ "$(stat -c "%a" "${TEST_DIR}"/dest/source)" = "755" ]
    [ "$(stat -c "%u" "${TEST_DIR}"/dest/source/foo)" = "1000" ]
    [ "$(stat -c "%g" "${TEST_DIR}"/dest/source/foo)" = "1000" ]
    [ "$(stat -c "%a" "${TEST_DIR}"/dest/source/foo)" = "4750" ]
    [ "$(stat -c "%Y" "${TEST_DIR}"/dest/source/foo)" = "1000000000" ]

    hyperve file push -p "${TEST_DIR}"/source/foo local:filemanip/tmp/this/is/a/nonexistent/directory/
    hyperve file pull local:filemanip/tmp/this/is/a/nonexistent/directory/foo "${TEST_DIR}"
    [ "$(cat "${TEST_DIR}"/foo)" = "foo" ]

    hyperve file push -p "${TEST_DIR}"/source/foo filemanip/.
    [ "$(hyperve exec filemanip --project=test -- cat /foo)" = "foo" ]

    hyperve file push -p "${TEST_DIR}"/source/foo filemanip/A/B/C/D/
    [ "$(hyperve exec filemanip --project=test -- cat /A/B/C/D/foo)" = "foo" ]

    if [ "$(storage_backend "$HYPERVE_DIR")" != "lvm" ]; then
        hyperve launch testimage idmap -c "raw.idmap=both 0 0"
        [ "$(stat -c %u "${HYPERVE_DIR}/containers/test_idmap/rootfs")" = "0" ]
        hyperve delete idmap --force
    fi


    # Test hyperve file create.

    # Create a new empty file.
    hyperve file create filemanip/tmp/create-test
    [ -z "$(hyperve exec filemanip --project=test -- cat /tmp/create-test)" ]

    # This fails because the parent directory doesn't exist.
    ! hyperve file create filemanip/tmp/create-test-dir/foo || false

    # Create foo along with the parent directory.
    hyperve file create --create-dirs filemanip/tmp/create-test-dir/foo
    [ -z "$(hyperve exec filemanip --project=test -- cat /tmp/create-test-dir/foo)" ]

    # Create directory using --type flag.
    hyperve file create --type=directory filemanip/tmp/create-test-dir/sub-dir
    hyperve exec filemanip --project=test -- test -d /tmp/create-test-dir/sub-dir

    # Create directory using trailing "/".
    hyperve file create filemanip/tmp/create-test-dir/sub-dir-1/
    hyperve exec filemanip --project=test -- test -d /tmp/create-test-dir/sub-dir-1

    # Create symlink.
    hyperve file create --type=symlink filemanip/tmp/create-symlink foo
    [ "$(hyperve exec filemanip --project=test -- readlink /tmp/create-symlink)" = "foo" ]


    # Test all sorts of option combinations for `hyperve file pull`.

    echo barqux | hyperve file push - filemanip/tmp/foo --project=test
    [ "$(hyperve file pull filemanip/tmp/foo - --project=test)" = "barqux" ]

    # Create a directory and play with our options.
    hyperve file create --type=directory filemanip/tmp/bar --project=test
    hyperve file create --type=symlink filemanip/tmp/bar/baz /tmp/foo --project=test
    # -r doesn’t dereference.
    file_check_pull_noderef_dir -r /tmp/bar baz /tmp/foo
    # -rP doesn’t dereference.
    file_check_pull_noderef_dir -rP /tmp/bar baz /tmp/foo
    # -rH doesn’t dereference.
    file_check_pull_noderef_dir -rH /tmp/bar baz /tmp/foo
    # -rL does dereference.
    file_check_pull_deref_dir -rL /tmp/bar baz barqux
    hyperve file delete -f filemanip/tmp/bar --project=test

    # Create a symlink and play with our options.
    hyperve file create --type=symlink filemanip/tmp/bar /tmp/foo --project=test
    # Pulling to stdout must dereference the symlink...
    [ "$(hyperve file pull filemanip/tmp/bar - --project=test)" = "barqux" ]
    # ... even if we passed -r.
    [ "$(hyperve file pull -r filemanip/tmp/bar - --project=test)" = "barqux" ]
    # -r doesn’t dereference.
    file_check_pull_noderef -r /tmp/bar /tmp/foo
    # -P doesn’t dereference.
    file_check_pull_noderef -P /tmp/bar /tmp/foo
    # -H does dereference.
    file_check_pull_deref -H /tmp/bar barqux
    # -L does dereference.
    file_check_pull_deref -L /tmp/bar barqux
    hyperve file delete filemanip/tmp/bar --project=test

    # Create a symlink to a directory and play with our options.
    hyperve file create --type=directory filemanip/tmp/bar --project=test
    hyperve file create --type=symlink filemanip/tmp/bar/baz /tmp/foo --project=test
    hyperve file create --type=symlink filemanip/tmp/qux /tmp/bar --project=test
    # -r doesn’t dereference...
    file_check_pull_noderef -r /tmp/qux /tmp/bar
    # ... except if we add a trailing `/`, in which case the first level is followed.
    file_check_pull_noderef_dir -r /tmp/qux/ baz /tmp/foo
    # -P doesn’t dereference.
    file_check_pull_noderef -P /tmp/qux /tmp/bar
    # -rP doesn’t dereference...
    file_check_pull_noderef -rP /tmp/qux /tmp/bar
    # ... except if we add a trailing `/`, in which case the first level is followed.
    file_check_pull_noderef_dir -rP /tmp/qux/ baz /tmp/foo
    # -rH does dereference the first level...
    file_check_pull_noderef_dir -rH /tmp/qux baz /tmp/foo
    # ... and so does adding a trailing `/`.
    file_check_pull_noderef_dir -rH /tmp/qux/ baz /tmp/foo
    # -rL does dereference all levels...
    file_check_pull_deref_dir -rL /tmp/qux baz barqux
    # ... and so does adding a trailing `/`.
    file_check_pull_deref_dir -rL /tmp/qux/ baz barqux

    # Asking to pull something ending with `/` which it not a directory leads to an error.
    ! hyperve file pull filemanip/tmp/foo/ - --project=test || false


    # Test all sorts of option combinations for `hyperve file push`.

    mkdir "${TEST_DIR}/tmp"
    echo barqux > "${TEST_DIR}/tmp/foo"

    # Create a directory and play with our options.
    mkdir "${TEST_DIR}/tmp/bar"
    ln -s "${TEST_DIR}/tmp/foo" "${TEST_DIR}/tmp/bar/baz"
    # -r doesn’t dereference.
    file_check_push_noderef_dir -r /tmp/bar baz /tmp/foo
    # -rP doesn’t dereference.
    file_check_push_noderef_dir -rP /tmp/bar baz /tmp/foo
    # -rH doesn’t dereference.
    file_check_push_noderef_dir -rH /tmp/bar baz /tmp/foo
    # -rL does dereference.
    file_check_push_deref_dir -rL /tmp/bar baz barqux
    rm -rf "${TEST_DIR}/tmp/bar"

    # Create a symlink and play with our options.
    ln -s "${TEST_DIR}/tmp/foo" "${TEST_DIR}/tmp/bar"
    # -r doesn’t dereference.
    file_check_push_noderef -r /tmp/bar /tmp/foo
    # -P doesn’t dereference.
    file_check_push_noderef -P /tmp/bar /tmp/foo
    # -H does dereference.
    file_check_push_deref -H /tmp/bar barqux
    # -L does dereference.
    file_check_push_deref -L /tmp/bar barqux
    rm -rf "${TEST_DIR}/tmp/bar"

    # Create a symlink to a directory and play with our options.
    mkdir "${TEST_DIR}/tmp/bar"
    ln -s "${TEST_DIR}/tmp/foo" "${TEST_DIR}/tmp/bar/baz"
    ln -s "${TEST_DIR}/tmp/bar" "${TEST_DIR}/tmp/qux"
    # -r doesn’t dereference...
    file_check_push_noderef -r /tmp/qux /tmp/bar
    # ... except if we add a trailing `/`, in which case the first level is followed.
    file_check_push_noderef_dir -r /tmp/qux/ baz /tmp/foo
    # -P doesn’t dereference.
    file_check_push_noderef -P /tmp/qux /tmp/bar
    # -rP doesn’t dereference...
    file_check_push_noderef -rP /tmp/qux /tmp/bar
    # ... except if we add a trailing `/`, in which case the first level is followed.
    file_check_push_noderef_dir -rP /tmp/qux/ baz /tmp/foo
    # -rH does dereference the first level...
    file_check_push_noderef_dir -rH /tmp/qux baz /tmp/foo
    # ... and so does adding a trailing `/`.
    file_check_push_noderef_dir -rH /tmp/qux/ baz /tmp/foo
    # -rL does dereference all levels...
    file_check_push_deref_dir -rL /tmp/qux baz barqux
    # ... and so does adding a trailing `/`.
    file_check_push_deref_dir -rL /tmp/qux/ baz barqux


    # Test consecutive pulls.

    rm -rf "${TEST_DIR}/tmp/foo"
    mkdir "${TEST_DIR}/tmp/foo"
    hyperve file delete -f filemanip/tmp/bar --project=test
    hyperve file create --type=directory filemanip/tmp/bar --project=test
    hyperve file create --type=directory filemanip/tmp/baz --project=test
    hyperve file create filemanip/tmp/bar/one --project=test
    hyperve file create filemanip/tmp/bar/two --project=test
    echo xxx | hyperve file push - filemanip/tmp/baz/one --project=test

    # One dotted, one non-dotted, no overlap.
    hyperve file pull -r filemanip/tmp/bar/. filemanip/tmp/baz/ "${TEST_DIR}/tmp/foo" --project=test
    [ -f "${TEST_DIR}/tmp/foo/one" ]
    [ -f "${TEST_DIR}/tmp/foo/two" ]
    [ -f "${TEST_DIR}/tmp/foo/baz/one" ]

    # Two dotted, overlapping.
    rm -rf "${TEST_DIR}/tmp/foo"
    mkdir "${TEST_DIR}/tmp/foo"
    hyperve file pull -r filemanip/tmp/bar/. filemanip/tmp/baz/. "${TEST_DIR}/tmp/foo" --project=test
    [ -f "${TEST_DIR}/tmp/foo/one" ]
    [ -f "${TEST_DIR}/tmp/foo/two" ]
    [ "$(cat "${TEST_DIR}/tmp/foo/one")" = xxx ]

    # File/directory overlap.
    rm -rf "${TEST_DIR}/tmp/foo"
    mkdir "${TEST_DIR}/tmp/foo"
    hyperve file delete -f filemanip/tmp/bar --project=test
    hyperve file create -p --type=directory filemanip/tmp/bar/one --project=test
    ! hyperve file pull -r filemanip/tmp/baz/. filemanip/tmp/bar/. "${TEST_DIR}/tmp/foo" --project=test || false
    # To mimic cp, the operation must have a leftover file.
    [ -f "${TEST_DIR}/tmp/foo/one" ]

    # Directory merging.
    rm -rf "${TEST_DIR}/tmp/foo"
    mkdir "${TEST_DIR}/tmp/foo"
    hyperve file delete -f filemanip/tmp/baz --project=test
    hyperve file create -p --type=directory filemanip/tmp/baz/one --project=test
    hyperve file create filemanip/tmp/bar/one/foo --project=test
    hyperve file create filemanip/tmp/bar/one/bar --project=test
    echo xxx | hyperve file push - filemanip/tmp/baz/one/foo --project=test
    hyperve file pull -r filemanip/tmp/bar/. filemanip/tmp/baz/. "${TEST_DIR}/tmp/foo" --project=test
    [ -f "${TEST_DIR}/tmp/foo/one/foo" ]
    [ -f "${TEST_DIR}/tmp/foo/one/bar" ]
    [ "$(cat "${TEST_DIR}/tmp/foo/one/foo")" = xxx ]

    # Directory stacking.
    rm -rf "${TEST_DIR}/tmp/foo"
    mkdir "${TEST_DIR}/tmp/foo"
    hyperve file delete -f filemanip/tmp/baz --project=test
    hyperve file pull -r filemanip/tmp/bar/one "${TEST_DIR}/tmp/foo/one" --project=test
    hyperve file pull -r filemanip/tmp/bar/one "${TEST_DIR}/tmp/foo/one" --project=test
    [ -f "${TEST_DIR}/tmp/foo/one/foo" ]
    [ -f "${TEST_DIR}/tmp/foo/one/bar" ]
    [ -f "${TEST_DIR}/tmp/foo/one/one/foo" ]
    [ -f "${TEST_DIR}/tmp/foo/one/one/bar" ]


    # Test consecutive pushes.

    hyperve file delete filemanip/tmp/foo --project=test
    rm -rf "${TEST_DIR}/tmp/bar"
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    mkdir "${TEST_DIR}/tmp/bar" "${TEST_DIR}/tmp/baz"
    touch "${TEST_DIR}/tmp/bar/one" "${TEST_DIR}/tmp/bar/two"
    echo xxx > "${TEST_DIR}/tmp/baz/one"

    # One dotted, one non-dotted, no overlap.
    hyperve file push -r "${TEST_DIR}/tmp/bar/." "${TEST_DIR}/tmp/baz/" filemanip/tmp/foo --project=test
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/two ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/baz/one ]

    # Two dotted, overlapping.
    hyperve file delete -f filemanip/tmp/foo --project=test
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    hyperve file push -r "${TEST_DIR}/tmp/bar/." "${TEST_DIR}/tmp/baz/." filemanip/tmp/foo --project=test
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/two ]
    [ "$(hyperve file pull filemanip/tmp/foo/one - --project=test)" = xxx ]

    # File/directory overlap.
    hyperve file delete -f filemanip/tmp/foo --project=test
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    rm -rf "${TEST_DIR}/tmp/bar"
    mkdir -p "${TEST_DIR}/tmp/bar/one"
    ! hyperve file push -r "${TEST_DIR}/tmp/baz/." "${TEST_DIR}/tmp/bar/." filemanip/tmp/foo --project=test || false
    # To mimic cp, the operation must have a leftover file.
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one ]

    # Directory merging.
    hyperve file delete -f filemanip/tmp/foo --project=test
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    rm -rf "${TEST_DIR}/tmp/baz"
    mkdir -p "${TEST_DIR}/tmp/baz/one"
    touch "${TEST_DIR}/tmp/bar/one/foo" "${TEST_DIR}/tmp/bar/one/bar"
    echo xxx > "${TEST_DIR}/tmp/baz/one/foo"
    hyperve file push -r "${TEST_DIR}/tmp/bar/." "${TEST_DIR}/tmp/baz/." filemanip/tmp/foo --project=test
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/foo ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/bar ]
    [ "$(hyperve file pull filemanip/tmp/foo/one/foo - --project=test)" = xxx ]

    # Directory stacking.
    hyperve file delete -f filemanip/tmp/foo --project=test
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    rm -rf "${TEST_DIR}/tmp/baz"
    hyperve file push -r "${TEST_DIR}/tmp/bar/one" filemanip/tmp/foo/one --project=test
    hyperve file push -r "${TEST_DIR}/tmp/bar/one" filemanip/tmp/foo/one --project=test
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/foo ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/bar ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/one/foo ]
    hyperve exec filemanip --project=test -- [ -f /tmp/foo/one/one/bar ]

    # Test hyperve file list.
    hyperve file delete -f filemanip/tmp/foo --project=test
    hyperve file create --type=directory filemanip/tmp/foo --project=test
    hyperve file create filemanip/tmp/foo/file --project=test
    hyperve file create --type=directory filemanip/tmp/foo/dir --project=test
    hyperve file create --type=symlink filemanip/tmp/foo/link file --project=test
    [ "$(hyperve file list filemanip/tmp/foo --format csv -c nt --project=test)" = "$(printf 'dir,directory\nfile,file\nlink,symlink')" ]
    [ "$(hyperve file ls filemanip/tmp/foo/link --format csv -c ntug --project=test)" = "link,symlink,0,0" ]
    [ "$(hyperve file list filemanip/tmp/foo/dir --format json --project=test | jq length)" = "0" ]
    [ "$(hyperve file list filemanip/tmp/foo --format json --project=test | jq -r '.[1].mode')" = "0644" ]
    ! hyperve file list filemanip/tmp/missing --project=test || false

    # Test SFTP functionality.
    cmd=$(
        unset -f hyperve
        command -v hyperve
    )

    ! hyperve file mount doesnotexist || false

    $cmd file mount filemanip --listen=127.0.0.1:2022 --no-auth &
    mountPID=$!
    sleep 1

    output=$(curl -s -S --insecure sftp://127.0.0.1:2022/foo || true)
    kill -9 ${mountPID}
    hyperve delete filemanip -f
    [ "$output" = "foo" ]

    rm -rf "${TEST_DIR}/source"
    rm -rf "${TEST_DIR}/dest"
    rm -rf "${TEST_DIR}/tmp"
    hyperve project switch default
    hyperve project delete test
}
