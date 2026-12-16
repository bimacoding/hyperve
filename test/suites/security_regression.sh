# shellcheck disable=SC2153,SC2031 # HYPERVE_DIR/HYPERVE_UI are distinct harness env vars; a per-command HYPERVE_DIR prefix is not a lost assignment.
# Regression tests for fixed, publicly disclosed HyperVE security advisories.
#
# Each block is tagged with its GHSA and CVE and reproduces the original attack
# through the public API or client, then asserts the fixed behavior. A block
# must fail (the test aborts) if the vulnerability is reintroduced.
#
# VM, OVN, bridge-firewall and clustering advisories are covered here too. The
# suite runs in CI on a dedicated self-hosted runner that provides KVM, Open
# vSwitch and nftables, where every test is required, so a missing prerequisite
# fails the run there instead of being skipped.
#
# Three advisories need a custom malicious counterpart (a crafted migration peer
# or a hostile in-guest agent) that cannot be driven through the stock client or
# public API, so they are covered by Go unit tests instead:
#   - GHSA-q9fc-p923-6vp7 (dependent volumes via migration): the offer and response
#     header validation in internal/server/storage.
#   - GHSA-579w-c4rw-c8q3 (symlink traversal on migration receive): the nosymfollow
#     receive mount in internal/linux.
#   - GHSA-wfvq-qh87-gm4j (client file write via a malicious hyperve-agent): the
#     recursive pull symlink handling in cmd/hyperve.

# secreg_expect_fail MESSAGE CMD...
# Runs CMD, aborting the test if it succeeds, or if it fails without MESSAGE in
# its combined output.
secreg_expect_fail() {
    # shellcheck disable=SC2039,3043
    local msg out
    msg="${1}"
    shift

    if out="$("$@" 2>&1)"; then
        echo "FAIL: '$*' was expected to be rejected but succeeded" >&2
        return 1
    fi

    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: '$*' was rejected but without the expected message" >&2
        echo "  expected: ${msg}" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_hyperve ARGS...
# Invokes the hyperve binary directly, bypassing the eval-based test wrapper, so
# arguments containing quotes and spaces (JSON request bodies) survive verbatim.
# --data (not --data-file) is used by callers so the body is sent as JSON and
# the client still waits on any resulting operation.
secreg_hyperve() {
    # shellcheck disable=SC2039,3043
    local bin
    bin="$(unset -f hyperve hyperve_remote 2>/dev/null; command -v hyperve)"
    "${bin}" --force-local "$@"
}

# secreg_query_reject MESSAGE METHOD PATH JSON
# Sends JSON as an application/json request body and aborts unless the request
# is rejected with MESSAGE.
secreg_query_reject() {
    # shellcheck disable=SC2039,3043
    local msg method path json out
    msg="${1}"
    method="${2}"
    path="${3}"
    json="${4}"

    if out="$(secreg_hyperve query -X "${method}" --data "${json}" "${path}" 2>&1)"; then
        echo "FAIL: ${method} ${path} was expected to be rejected but succeeded" >&2
        return 1
    fi

    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: ${method} ${path} was rejected but without the expected message" >&2
        echo "  expected: ${msg}" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

test_security_regression_config_injection() {
    ensure_import_testimage

    hyperve init testimage c-secreg

    # The values carry a literal line break (JSON \n), sent straight to the API
    # so the server-side validator is exercised (the CLI would mangle newlines).

    # GHSA-x6jc-phwx-hp32 / CVE-2026-23953: newline injection in environment.*
    # values could add arbitrary lines (e.g. lxc.hook.pre-start) to the LXC config.
    secreg_query_reject "Environment variables cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"environment.FOO":"abc\nlxc.hook.pre-start=touch /root/secreg-pwned"}}'

    # GHSA-m3j6-p3v3-qmjv / CVE-2026-81498: same class through
    # nvidia.driver.capabilities (bypass of the environment.* fix).
    secreg_query_reject "NVIDIA configuration values cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"nvidia.driver.capabilities":"all\nlxc.hook.pre-start=touch /root/secreg-pwned"}}'

    # GHSA-7fj9-65v4-rp7h / CVE-2026-81494 (oci.dns.* half): newline injection
    # through oci.dns.* values.
    secreg_query_reject "Value cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"oci.dns.search":"example.com\nmalicious"}}'

    # GHSA-3wxw-5gh2-j2x2: OCI image config and oci.* keys (here oci.entrypoint)
    # were written into the line-based LXC config without validation, so a line
    # break could inject arbitrary directives such as a root pre-start hook.
    secreg_query_reject "OCI configuration values cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"oci.entrypoint":"/bin/sh\nlxc.hook.pre-start=touch /root/secreg-pwned"}}'

    # GHSA-58vc-fxv9-grp7: the same class through the keys that have no
    # validator of their own (linux.sysctl.* and limits.kernel.*), caught by the
    # LXC config setter.
    secreg_query_reject "Key and value cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"linux.sysctl.net.ipv4.ip_forward":"1\nlxc.hook.pre-start=touch /root/secreg-pwned"}}'
    secreg_query_reject "Key and value cannot contain line breaks" PATCH /1.0/instances/c-secreg \
        '{"config":{"limits.kernel.nofile":"1024\nlxc.hook.pre-start=touch /root/secreg-pwned"}}'

    # GHSA-v6mj-8pf4-hhw4 / CVE-2026-48755: argument injection in the backup
    # compression algorithm (only -1..-9 and --rsyncable are allowed arguments).
    secreg_query_reject "isn't allowed" POST /1.0/instances/c-secreg/backups \
        '{"name":"secreg-b","compression_algorithm":"zstd -d -f -o /root/secreg-pwned"}'

    [ ! -e /root/secreg-pwned ] || { echo "FAIL: a config/compression injection wrote /root/secreg-pwned" >&2; false; }

    hyperve delete -f c-secreg
}

test_security_regression_restricted_project() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local pool
    pool="$(hyperve storage list --format csv --columns n | head -n1)"

    hyperve project create secreg-proj \
        -c restricted=true \
        -c features.images=false

    # GHSA-q7xw-r4w2-2wcm / CVE-2026-62867: a restricted project could set the
    # root-run block.create_options filesystem option on a new volume.
    secreg_query_reject '"block.create_options" cannot be set in a restricted project' POST "/1.0/storage-pools/${pool}/volumes/custom?project=secreg-proj" \
        '{"name":"secreg-vol","type":"custom","content_type":"block","config":{"block.create_options":"-p /root/secreg-pwned"}}'

    # GHSA-4cph-ccqv-hm3c / CVE-2026-115372: the same restriction must also hold
    # when the option is introduced through a volume update (incomplete fix of 62867).
    secreg_hyperve query -X POST --data '{"name":"secreg-vol","type":"custom","content_type":"block"}' "/1.0/storage-pools/${pool}/volumes/custom?project=secreg-proj"
    secreg_query_reject '"block.create_options" cannot be set in a restricted project' PUT "/1.0/storage-pools/${pool}/volumes/custom/secreg-vol?project=secreg-proj" \
        '{"config":{"block.create_options":"-p /root/secreg-pwned"}}'
    hyperve storage volume delete "${pool}" secreg-vol --project secreg-proj

    # GHSA-53cg-qvg7-m8vg / CVE-2026-62313: a project restricted to isolated
    # containers must reject an instance that omits security.idmap.isolated.
    hyperve project set secreg-proj restricted.containers.privilege=isolated
    secreg_expect_fail 'security.idmap.isolated' \
        hyperve init testimage secreg-iso --project secreg-proj

    hyperve project delete secreg-proj

    [ ! -e /root/secreg-pwned ] || { echo "FAIL: a restricted-project bypass wrote /root/secreg-pwned" >&2; false; }
}

# secreg_import_reject MESSAGE TARFILE [IMPORT ARGS...]
# Imports an instance backup that must be rejected with MESSAGE.
secreg_import_reject() {
    # shellcheck disable=SC2039,3043
    local msg tarf out
    msg="${1}"
    tarf="${2}"
    shift 2

    if out="$(secreg_hyperve import "${tarf}" "$@" 2>&1)"; then
        echo "FAIL: import of ${tarf} was expected to be rejected but succeeded" >&2
        return 1
    fi

    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: import of ${tarf} was rejected but without the expected message" >&2
        echo "  expected: ${msg}" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_assert_alive
# Confirms the daemon is still responsive (i.e. a crafted input did not crash it).
secreg_assert_alive() {
    if ! secreg_hyperve info >/dev/null 2>&1; then
        echo "FAIL: the daemon became unresponsive" >&2
        return 1
    fi
}

# secreg_import_fails_safely TARFILE [IMPORT ARGS...]
# Imports a malformed backup that must be rejected gracefully, without a panic.
secreg_import_fails_safely() {
    # shellcheck disable=SC2039,3043
    local tarf out
    tarf="${1}"
    shift

    if out="$(secreg_hyperve import "${tarf}" "$@" 2>&1)"; then
        echo "FAIL: import of ${tarf} was expected to be rejected but succeeded" >&2
        return 1
    fi

    if printf '%s\n' "${out}" | grep -qiE 'panic|runtime error|invalid memory address|segmentation'; then
        echo "FAIL: import of ${tarf} triggered a panic" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

test_security_regression_backup_import() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local pool work d out
    pool="$(hyperve storage list --format csv --columns n | head -n1)"
    work="${HYPERVE_DIR}/secreg-backup"
    rm -rf "${work}"
    mkdir -p "${work}"

    # A clean, uncompressed instance backup used as the base to tamper with.
    hyperve init testimage secreg-src
    hyperve export secreg-src "${work}/base.tar" --instance-only --compression none
    hyperve delete -f secreg-src

    # GHSA-26gp-p5fw-3r2h / CVE-2026-81496: a path-traversal instance name in
    # backup/index.yaml escaped the storage pool on import.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/base.tar" -C "${d}"
    sed -i 's|^name: secreg-src$|name: ../../../../../../root/secreg-pwned|' "${d}/backup/index.yaml"
    tar cf "${work}/evil-name.tar" -C "${d}" backup
    rm -rf "${d}"
    # instance.ValidName now rejects the traversal name (the "/" makes it an
    # invalid, non-snapshot instance name) before any pool directory is created.
    secreg_import_reject "reserved for snapshots" "${work}/evil-name.tar"
    secreg_assert_alive

    # GHSA-67qw-68v3-36h6 / CVE-2026-81495: a path-traversal volume name in the
    # X-HyperVE-name header of a custom volume import escaped the storage pool.
    # The octet-stream import path keys on Content-Type, so send it raw.
    hyperve storage volume create "${pool}" secreg-volsrc
    hyperve storage volume export "${pool}" secreg-volsrc "${work}/base-vol.tar" --compression none
    hyperve storage volume delete "${pool}" secreg-volsrc
    out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X POST \
        -H 'X-HyperVE-name: ../../../../../../root/secreg-pwned' \
        -H 'Content-Type: application/octet-stream' \
        --data-binary "@${work}/base-vol.tar" \
        "http://localhost/1.0/storage-pools/${pool}/volumes/custom")"
    if ! printf '%s\n' "${out}" | grep -qF 'Name contains invalid character'; then
        echo "FAIL: custom volume import accepted a path-traversal X-HyperVE-name" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-67wx-r9xr-x75x / CVE-2026-41648: the backup index metadata was decoded
    # without a size limit, allowing a memory-exhaustion DoS. The decode is now
    # bounded (1 MiB), so an oversized index.yaml is rejected rather than consumed.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/base.tar" -C "${d}"
    {
        printf '\n# '
        head -c 1500000 /dev/zero | tr '\0' 'a'
        printf '\n'
    } >> "${d}/backup/index.yaml"
    tar cf "${work}/evil-huge.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_fails_safely "${work}/evil-huge.tar"
    secreg_assert_alive

    rm -rf "${work}"
    [ ! -e /root/secreg-pwned ] || { echo "FAIL: a backup import wrote /root/secreg-pwned" >&2; false; }
}

# secreg_trust_restricted NAME PROJECTS
# Generates a client certificate and trusts it, restricted to PROJECTS.
secreg_trust_restricted() {
    gen_cert_and_key "${HYPERVE_CONF}/${1}.key" "${HYPERVE_CONF}/${1}.crt" "${1}.local"
    hyperve config trust add-certificate "${HYPERVE_CONF}/${1}.crt" --restricted --projects "${2}"
}

# secreg_cert_forbidden NAME PATH [CURL ARGS...]
# Issues an authenticated request with the NAME certificate and aborts unless
# the daemon denies it (HTTP 403).
secreg_cert_forbidden() {
    # shellcheck disable=SC2039,3043
    local cert path out
    cert="${1}"
    path="${2}"
    shift 2

    out="$(curl -k -s --cert "${HYPERVE_CONF}/${cert}.crt" --key "${HYPERVE_CONF}/${cert}.key" "$@" "https://${HYPERVE_ADDR}${path}")"
    if ! printf '%s\n' "${out}" | grep -q '"error_code":403'; then
        echo "FAIL: ${path} was expected to be forbidden for a restricted certificate" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_cert_allowed NAME PATH [CURL ARGS...]
# Issues an authenticated request with the NAME certificate and aborts if the
# daemon denies it (used to prove a restricted cert does hold the weaker access,
# so a sibling denial is the specific fix and not a blanket refusal).
secreg_cert_allowed() {
    # shellcheck disable=SC2039,3043
    local cert path out
    cert="${1}"
    path="${2}"
    shift 2

    out="$(curl -k -s --cert "${HYPERVE_CONF}/${cert}.crt" --key "${HYPERVE_CONF}/${cert}.key" "$@" "https://${HYPERVE_ADDR}${path}")"
    if printf '%s\n' "${out}" | grep -q '"error_code":403'; then
        echo "FAIL: ${path} was expected to be allowed for the restricted certificate" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

test_security_regression_project_isolation() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local pool opid opcreate
    pool="$(hyperve storage list --format csv --columns n | head -n1)"

    # An empty project the "outsider" certificate is confined to, and a secret
    # project (sharing default's images/profiles for a usable root disk) holding
    # resources it must not be able to reach.
    hyperve project create secreg-cp -c features.profiles=false
    hyperve project create secreg-secret -c features.images=false -c features.profiles=false
    hyperve network address-set create secreg-aset --project default
    hyperve storage volume create "${pool}" secreg-secretvol --project secreg-secret
    hyperve launch testimage secreg-secretinst --project secreg-secret

    # Outsider certificate: can only see the empty secreg-cp project.
    secreg_trust_restricted secreg-out secreg-cp
    # Default-scoped certificate: used for cross-project copies into default.
    secreg_trust_restricted secreg-def default

    # GHSA-6v6x-387m-rj4w / CVE-2026-81499: the network address-set API was
    # missing from the authorizer's project-expansion switch, so a restricted
    # client could reach another project's address sets.
    secreg_cert_forbidden secreg-out "/1.0/network-address-sets/secreg-aset?project=default"

    # GHSA-64f3-v33m-w89f / CVE-2026-55621: copying a custom volume from a
    # project the client cannot view skipped the source permission check.
    secreg_cert_forbidden secreg-def "/1.0/storage-pools/${pool}/volumes/custom?project=default" \
        -X POST -d "{\"name\":\"secreg-stolenvol\",\"type\":\"custom\",\"source\":{\"type\":\"copy\",\"pool\":\"${pool}\",\"name\":\"secreg-secretvol\",\"project\":\"secreg-secret\"}}"

    # GHSA-jh4v-j34r-2mgh / CVE-2026-115376: same copy bypass when source.type is
    # omitted (the official client always sets it, so the empty-type arm was
    # skipping the check).
    secreg_cert_forbidden secreg-def "/1.0/storage-pools/${pool}/volumes/custom?project=default" \
        -X POST -d "{\"name\":\"secreg-stolenvol\",\"type\":\"custom\",\"source\":{\"pool\":\"${pool}\",\"name\":\"secreg-secretvol\",\"project\":\"secreg-secret\"}}"

    # GHSA-c9f5-j9c3-mhrg / CVE-2026-55622: copying an instance from a project
    # the client cannot view skipped the source permission check.
    secreg_cert_forbidden secreg-def "/1.0/instances?project=default" \
        -X POST -d '{"name":"secreg-stoleninst","source":{"type":"copy","source":"secreg-secretinst","project":"secreg-secret"}}'

    # GHSA-mfwv-x733-9446 / CVE-2026-115373: GET on an operation did not check
    # project access, so a restricted client could read another project's
    # operation (command line, environment, secrets).
    # A wait-for-websocket exec operation stays Running with no client attached,
    # so the operation id is stable without a flaky background exec channel.
    opcreate="$(curl -k -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X POST \
        -d '{"command":["/bin/sleep","300"],"wait-for-websocket":true,"interactive":false,"environment":{}}' \
        "hyperve/1.0/instances/secreg-secretinst/exec?project=secreg-secret")"
    opid="$(printf '%s\n' "${opcreate}" | jq -r '.metadata.id // empty')"
    if [ -z "${opid}" ]; then
        echo "FAIL: could not create a running operation for the GHSA-mfwv test" >&2
        printf '  got: %s\n' "${opcreate}" >&2
        false
        return
    fi
    secreg_cert_forbidden secreg-out "/1.0/operations/${opid}"

    # GHSA-5c64-j5m6-8433, GHSA-jcw9-v2ff-8m79: creation entitlements were checked
    # against the requested project while the resource was created in the project it
    # is inherited from, so a client restricted to a feature-disabled project could
    # create resources in the default project. secreg-cp disables the profiles
    # feature, so a profile it "creates" is inherited into the default project and
    # must be refused rather than authorized against secreg-cp.
    secreg_cert_forbidden secreg-out "/1.0/profiles?project=secreg-cp" \
        -X POST -d '{"name":"secreg-evilprof"}'

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-out.crt")"
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-def.crt")"
    hyperve delete -f secreg-secretinst --project secreg-secret
    hyperve storage volume delete "${pool}" secreg-secretvol --project secreg-secret
    hyperve network address-set delete secreg-aset --project default
    hyperve project delete secreg-secret
    hyperve project delete secreg-cp
    rm -f "${HYPERVE_CONF}/secreg-out.crt" "${HYPERVE_CONF}/secreg-out.key" "${HYPERVE_CONF}/secreg-def.crt" "${HYPERVE_CONF}/secreg-def.key"
}

test_security_regression_storage_pool_perms() {
    # GHSA-56mx-8g9f-5crf / CVE-2025-64507: storage pool directories were world
    # traversable, letting an unprivileged hyperve-group user reach a shifted
    # custom volume and plant a setuid binary. Pool directories must not be
    # accessible to other users.
    hyperve storage create secreg-pool dir
    # shellcheck disable=SC2039,3043
    local src mode other
    src="$(hyperve storage get secreg-pool source)"

    for dir in "${src}" "${src}/containers" "${src}/custom" "${src}/images" "${src}/buckets"; do
        [ -d "${dir}" ] || continue
        mode="$(stat -c '%a' "${dir}")"
        other="$(printf '%s' "${mode}" | tail -c1)"
        case "${other}" in
            0|1) ;;
            *)
                echo "FAIL: ${dir} is accessible to other users (mode ${mode})" >&2
                false
                ;;
        esac
    done

    hyperve storage delete secreg-pool
}

# secreg_import_no_panic TARFILE [IMPORT ARGS...]
# Imports a crafted backup that must not crash the daemon. The import may fail
# or succeed, but a panic (the original DoS) is a failure.
secreg_import_no_panic() {
    # shellcheck disable=SC2039,3043
    local tarf out
    tarf="${1}"
    shift

    out="$(secreg_hyperve import "${tarf}" "$@" 2>&1 || true)"
    if printf '%s\n' "${out}" | grep -qiE 'panic|runtime error|invalid memory address|segmentation|slice bounds out of range'; then
        echo "FAIL: import of ${tarf} triggered a panic" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_volimport_reject MESSAGE POOL TARFILE
# Imports a custom volume backup that must be rejected with MESSAGE.
secreg_volimport_reject() {
    # shellcheck disable=SC2039,3043
    local msg pool tarf out
    msg="${1}"
    pool="${2}"
    tarf="${3}"

    if out="$(secreg_hyperve storage volume import "${pool}" "${tarf}" 2>&1)"; then
        echo "FAIL: volume import of ${tarf} was expected to be rejected but succeeded" >&2
        return 1
    fi

    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: volume import of ${tarf} rejected without the expected message" >&2
        echo "  expected: ${msg}" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_volimport_no_panic POOL TARFILE
# Imports a crafted custom volume backup that must not crash the daemon.
secreg_volimport_no_panic() {
    # shellcheck disable=SC2039,3043
    local pool tarf out
    pool="${1}"
    tarf="${2}"

    out="$(secreg_hyperve storage volume import "${pool}" "${tarf}" 2>&1 || true)"
    if printf '%s\n' "${out}" | grep -qiE 'panic|runtime error|invalid memory address|segmentation|slice bounds out of range'; then
        echo "FAIL: volume import of ${tarf} triggered a panic" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_yaml_drop_block FILE KEY
# Removes a two-space-indented block ("  KEY:") and its nested lines from a
# backup index.yaml, up to the next two-space-indented key.
secreg_yaml_drop_block() {
    # shellcheck disable=SC2039,3043
    local file key tmp
    file="${1}"
    key="${2}"
    tmp="${file}.tmp"

    awk -v key="${key}" '
        $0 ~ "^  " key ":[[:space:]]*$" { skip=1; next }
        skip && /^  [A-Za-z_]+:/ { skip=0 }
        !skip { print }
    ' "${file}" > "${tmp}"
    mv "${tmp}" "${file}"
}

test_security_regression_backup_dos() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local pool work d
    pool="$(hyperve storage list --format csv --columns n | head -n1)"
    work="${HYPERVE_DIR}/secreg-dos"
    rm -rf "${work}"
    mkdir -p "${work}"

    # Base instance backups (with and without a snapshot) to tamper with.
    hyperve init testimage secreg-src
    hyperve export secreg-src "${work}/inst.tar" --instance-only --compression none
    hyperve snapshot create secreg-src snap0
    hyperve export secreg-src "${work}/inst-snap.tar" --compression none
    hyperve delete -f secreg-src

    # Base custom volume backup with a snapshot.
    hyperve storage volume create "${pool}" secreg-volsrc
    hyperve storage volume snapshot create "${pool}" secreg-volsrc vsnap0
    hyperve storage volume export "${pool}" secreg-volsrc "${work}/vol.tar" --compression none
    hyperve storage volume delete "${pool}" secreg-volsrc

    # GHSA-hpjh-q53p-f27r / CVE-2026-115375: a dependent custom volume in an
    # instance backup whose name is a traversal chain escaped the pool on import
    # (bypass of the 81495/81496 name checks).
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/inst.tar" -C "${d}"
    cat >> "${d}/backup/index.yaml" <<EOF
  dependent_volumes:
    - volume:
        name: ../../../../../../root/secreg-pwned
        type: custom
        config: {}
      pool:
        name: ${pool}
        driver: dir
EOF
    tar cf "${work}/hpjh.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_reject "Invalid dependent volume name" "${work}/hpjh.tar"
    secreg_assert_alive

    # GHSA-4xg6-52mh-fpw8 / CVE-2026-48754: a null dependent volume entry crashed
    # the import with a nil dereference.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/inst.tar" -C "${d}"
    printf '  dependent_volumes:\n    - null\n' >> "${d}/backup/index.yaml"
    tar cf "${work}/4xg6.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_reject "Bad dependent volume definition found in index" "${work}/4xg6.tar"
    secreg_assert_alive

    # GHSA-8g7m-96c8-8wwc / CVE-2026-47753: an instance backup index without a
    # volume block dereferenced Config.Volume.Config.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/inst.tar" -C "${d}"
    secreg_yaml_drop_block "${d}/backup/index.yaml" volume
    tar cf "${work}/8g7m.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_no_panic "${work}/8g7m.tar"
    secreg_assert_alive
    hyperve delete -f secreg-src 2>/dev/null || true

    # GHSA-4m88-wxj4-9qj6 / CVE-2026-40251: a physical snapshot with empty snapshot
    # metadata caused an out-of-bounds slice panic during restore.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/inst-snap.tar" -C "${d}"
    secreg_yaml_drop_block "${d}/backup/index.yaml" snapshots
    secreg_yaml_drop_block "${d}/backup/index.yaml" volume_snapshots
    tar cf "${work}/4m88.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_no_panic "${work}/4m88.tar"
    secreg_assert_alive
    hyperve delete -f secreg-src 2>/dev/null || true

    # GHSA-r7w7-mmxr-47r9 / CVE-2026-40197: a null entry in volume_snapshots
    # crashed a custom volume import with a nil dereference.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/vol.tar" -C "${d}"
    secreg_yaml_drop_block "${d}/backup/index.yaml" volume_snapshots
    printf '  volume_snapshots:\n    - null\n' >> "${d}/backup/index.yaml"
    tar cf "${work}/r7w7.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_volimport_reject "Bad snapshot definition found in index" "${pool}" "${work}/r7w7.tar"
    secreg_assert_alive

    # GHSA-xhqx-mgh3-3h7q / CVE-2026-48756: a volume snapshot lacking expires_at
    # dereferenced a nil *time.Time during import.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/vol.tar" -C "${d}"
    sed -i '/^      expires_at:/d' "${d}/backup/index.yaml"
    tar cf "${work}/xhqx.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_volimport_no_panic "${pool}" "${work}/xhqx.tar"
    secreg_assert_alive
    hyperve storage volume delete "${pool}" secreg-volsrc 2>/dev/null || true

    # GHSA-x6pw-mh5w-pq73: a null entry in an instance backup's snapshot list
    # dereferenced a nil snapshot while rewriting backup.yaml on import. The config
    # that gets rewritten is the on-disk backup/container/backup.yaml, where the
    # snapshots list is top-level, so the null is injected there.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/inst-snap.tar" -C "${d}"
    awk '
        /^snapshots:/ { print "snapshots:"; print "- null"; skip=1; next }
        skip && /^[A-Za-z]/ { skip=0 }
        !skip { print }
    ' "${d}/backup/container/backup.yaml" > "${d}/backup/container/backup.yaml.tmp"
    mv "${d}/backup/container/backup.yaml.tmp" "${d}/backup/container/backup.yaml"
    tar cf "${work}/x6pw.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_import_reject "Bad snapshot definition found in index" "${work}/x6pw.tar"
    secreg_assert_alive
    hyperve delete -f secreg-src 2>/dev/null || true

    # GHSA-p45f-gqqj-6qq3: the snapshot names in the volume config section of a
    # backup index were used as path segments without validation. They must now be
    # valid names and match the validated top-level snapshot list; a config entry
    # that doesn't match (here a traversal chain) is rejected.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/vol.tar" -C "${d}"
    sed -i 's#name: vsnap0#name: ../../../../../../root/secreg-pwned#' "${d}/backup/index.yaml"
    tar cf "${work}/p45f.tar" -C "${d}" backup
    rm -rf "${d}"
    secreg_volimport_reject "Invalid snapshot name" "${pool}" "${work}/p45f.tar"
    secreg_assert_alive
    hyperve storage volume delete "${pool}" secreg-volsrc 2>/dev/null || true

    rm -rf "${work}"
    [ ! -e /root/secreg-pwned ] || { echo "FAIL: a backup import DoS case wrote /root/secreg-pwned" >&2; false; }
}

# secreg_bktimport_reject MESSAGE POOL TARFILE
# Imports a storage bucket backup that must be rejected with MESSAGE.
secreg_bktimport_reject() {
    # shellcheck disable=SC2039,3043
    local msg pool tarf out
    msg="${1}"
    pool="${2}"
    tarf="${3}"

    if out="$(secreg_hyperve storage bucket import "${pool}" "${tarf}" 2>&1)"; then
        echo "FAIL: bucket import of ${tarf} was expected to be rejected but succeeded" >&2
        return 1
    fi

    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: bucket import of ${tarf} rejected without the expected message" >&2
        echo "  expected: ${msg}" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

# secreg_bktimport_no_panic POOL TARFILE
# Imports a crafted storage bucket backup that must not crash the daemon.
secreg_bktimport_no_panic() {
    # shellcheck disable=SC2039,3043
    local pool tarf out
    pool="${1}"
    tarf="${2}"

    out="$(secreg_hyperve storage bucket import "${pool}" "${tarf}" 2>&1 || true)"
    if printf '%s\n' "${out}" | grep -qiE 'panic|runtime error|invalid memory address|segmentation|slice bounds out of range'; then
        echo "FAIL: bucket import of ${tarf} triggered a panic" >&2
        printf '  got: %s\n' "${out}" >&2
        return 1
    fi
}

test_security_regression_image_symlink() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work ex f out
    work="${HYPERVE_DIR}/secreg-img"
    rm -rf "${work}"
    mkdir -p "${work}"
    rm -f /tmp/secreg-pwned

    # Export the real test image to use as a valid container base to tamper.
    hyperve image export testimage "${work}/base"
    f="$(find "${work}" -maxdepth 1 -name 'base*' | head -1)"
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"

    # GHSA-6rqx-22hc-qm36 / CVE-2026-63125: an image shipping backup.yaml as a
    # symlink made the daemon write the instance config through it at create
    # (e.g. backup.yaml -> /etc/ld.so.preload for host code execution).
    # hyperve init reads stdin for a preseed, so it is fed /dev/null to avoid a hang.
    ln -sf /tmp/secreg-pwned "${ex}/backup.yaml"
    tar czf "${work}/evil-backup.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/evil-backup.tar.gz" --alias secreg-img-backup
    out="$(hyperve init secreg-img-backup secreg-imginst < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-imginst 2>/dev/null || true
    hyperve image delete secreg-img-backup
    if ! printf '%s\n' "${out}" | grep -qF "disallowed entries"; then
        echo "FAIL: image backup.yaml symlink was not rejected at instance create" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-vxp5-584q-c479 / CVE-2026-48752: templates shipped as a symlink in an
    # image let the daemon write rendered templates through it as root.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    rm -rf "${ex}/templates"
    ln -s /tmp/secreg-pwned "${ex}/templates"
    tar czf "${work}/evil-templates.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/evil-templates.tar.gz" --alias secreg-img-tpl
    out="$(hyperve init secreg-img-tpl secreg-imgtplinst < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-imgtplinst 2>/dev/null || true
    hyperve image delete secreg-img-tpl
    if ! printf '%s\n' "${out}" | grep -qF "disallowed entries"; then
        echo "FAIL: image templates symlink was not rejected at instance create" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-73hr-m85f-64v9 / CVE-2026-48750: an exec-output symlink in an image let
    # a recorded exec write its output through the symlink as root.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    ln -s /tmp/secreg-pwned "${ex}/exec-output"
    tar czf "${work}/evil-execout.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/evil-execout.tar.gz" --alias secreg-img-execout
    out="$(hyperve init secreg-img-execout secreg-imgexecinst < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-imgexecinst 2>/dev/null || true
    hyperve image delete secreg-img-execout
    if ! printf '%s\n' "${out}" | grep -qF "disallowed entries"; then
        echo "FAIL: image exec-output symlink was not rejected at instance create" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-5pgx-q9xx-j3qv: the metadata strip was extended from symlinks to all
    # non-regular files, so a special file (here a FIFO) shipped in image metadata
    # is now rejected too, not just symlinks.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    mkfifo "${ex}/secreg-fifo"
    tar czf "${work}/evil-fifo.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/evil-fifo.tar.gz" --alias secreg-img-fifo
    out="$(hyperve init secreg-img-fifo secreg-imgfifoinst < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-imgfifoinst 2>/dev/null || true
    hyperve image delete secreg-img-fifo
    if ! printf '%s\n' "${out}" | grep -qF "disallowed entries"; then
        echo "FAIL: a special file in image metadata was not rejected at instance create" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-2q3f-q5pq-g8wv / CVE-2026-48749: a rootfs symlink in an image redirected
    # the chroot file API to the host. The image carries a real rootfs/ (so it is
    # typed as a container) plus a trailing rootfs symlink; unpacking must refuse to
    # turn rootfs into a symlink and the create must fail with nothing written.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    tar cf "${work}/evil-rootfs.tar" -C "${ex}" .
    rm -rf "${ex}"
    sl="$(mktemp -d "${work}/XXXXXX")"
    ln -s / "${sl}/rootfs"
    tar rf "${work}/evil-rootfs.tar" -C "${sl}" rootfs
    rm -rf "${sl}"
    gzip -f "${work}/evil-rootfs.tar"
    hyperve image import "${work}/evil-rootfs.tar.gz" --alias secreg-img-rootfs
    if hyperve init secreg-img-rootfs secreg-imgrootfsinst < /dev/null >/dev/null 2>&1; then
        echo "FAIL: image rootfs symlink was accepted at instance create" >&2
        hyperve delete -f secreg-imgrootfsinst 2>/dev/null || true
        hyperve image delete secreg-img-rootfs 2>/dev/null || true
        false
    fi
    hyperve delete -f secreg-imgrootfsinst 2>/dev/null || true
    hyperve image delete secreg-img-rootfs
    secreg_assert_alive

    rm -rf "${work}"
    [ ! -e /tmp/secreg-pwned ] || { echo "FAIL: an image symlink wrote /tmp/secreg-pwned" >&2; rm -f /tmp/secreg-pwned; false; }
}

test_security_regression_bucket_dos() {
    # shellcheck disable=SC2039,3043
    local hyperve_backend poolName buckets_addr loop_file_1 loop_device_1 mnt work d isz keep

    hyperve_backend=$(storage_backend "$HYPERVE_DIR")
    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-bktdos"
    rm -rf "${work}"
    mkdir -p "${work}"
    mnt=""

    # Buckets on a dir pool need a real filesystem (the test suite may run on tmpfs).
    if [ "${hyperve_backend}" = "dir" ]; then
        configure_loop_device loop_file_1 loop_device_1
        mkfs.ext4 "${loop_device_1}"
        mnt="${TEST_DIR}/secreg-bktdos-mnt"
        mkdir "${mnt}"
        mount "${loop_device_1}" "${mnt}"
        losetup -d "${loop_device_1}"
        mkdir "${mnt}/s3"
        hyperve storage create secreg-s3 dir source="${mnt}/s3"
        poolName="secreg-s3"
    fi

    buckets_addr="127.0.0.1:$(local_tcp_port)"
    hyperve config set core.storage_buckets_address "${buckets_addr}"

    # GHSA-gc7j-g665-rxr9 / CVE-2026-40195: a bucket backup index.yaml without a
    # config block dereferenced a nil Config.Bucket.
    d="$(mktemp -d "${work}/XXXXXX")"
    mkdir -p "${d}/backup"
    cat > "${d}/backup/index.yaml" <<EOF
name: secreg-bkt
backend: dir
pool: ${poolName}
type: bucket
EOF
    tar czf "${work}/gc7j.tar.gz" -C "${d}" backup
    rm -rf "${d}"
    secreg_bktimport_reject "Valid bucket config not found in index" "${poolName}" "${work}/gc7j.tar.gz"
    secreg_assert_alive

    # GHSA-vg76-xmhg-j5x3 / CVE-2026-33743: a non-index tar entry shorter than
    # "backup/bucket/" caused a slice-bounds panic in UploadAllFiles.
    d="$(mktemp -d "${work}/XXXXXX")"
    mkdir -p "${d}/backup"
    cat > "${d}/backup/index.yaml" <<EOF
name: secreg-bkt
backend: dir
pool: ${poolName}
type: bucket
config:
  bucket:
    name: secreg-bkt
    description: ""
    config: {}
EOF
    echo x > "${d}/backup/b"
    tar czf "${work}/vg76.tar.gz" -C "${d}" backup
    rm -rf "${d}"
    secreg_bktimport_no_panic "${poolName}" "${work}/vg76.tar.gz"
    secreg_assert_alive
    hyperve storage bucket delete "${poolName}" secreg-bkt 2>/dev/null || true

    # GHSA-fwj8-62r8-8p8m / CVE-2026-41647: a truncated bucket backup made tr.Next()
    # return a non-EOF error with a nil header, dereferenced in UploadAllFiles. The
    # index.yaml sets optimized so GetInfo stops reading right after it and the
    # truncation is only reached later while streaming the bucket objects.
    d="$(mktemp -d "${work}/XXXXXX")"
    mkdir -p "${d}/backup/bucket"
    cat > "${d}/backup/index.yaml" <<EOF
name: secreg-bkt
backend: dir
pool: ${poolName}
type: bucket
optimized: false
config:
  bucket:
    name: secreg-bkt
    description: ""
    config: {}
  bucket_keys:
    - name: admin
      description: ""
      role: admin
EOF
    head -c 8192 /dev/zero | tr '\0' A > "${d}/backup/bucket/data"
    tar cf "${work}/fwj8.tar" -C "${d}" backup/index.yaml backup/bucket/data
    isz="$(wc -c < "${d}/backup/index.yaml")"
    # Keep the full index entry plus a partial second header so tr.Next() errors.
    keep=$(( 512 + ((isz + 511) / 512) * 512 + 256 ))
    truncate -s "${keep}" "${work}/fwj8.tar"
    rm -rf "${d}"
    secreg_bktimport_no_panic "${poolName}" "${work}/fwj8.tar"
    secreg_assert_alive
    hyperve storage bucket delete "${poolName}" secreg-bkt 2>/dev/null || true

    hyperve config unset core.storage_buckets_address
    if [ "${hyperve_backend}" = "dir" ]; then
        hyperve storage delete secreg-s3
        [ -z "${mnt}" ] || umount "${mnt}" 2>/dev/null || true
        deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    fi
    rm -rf "${work}"
}

# secreg_tpl_metadata FILE ARCH TARGET SOURCE WHEN
# Writes an image metadata.yaml carrying a single template entry.
secreg_tpl_metadata() {
    # shellcheck disable=SC2039,3043
    local file arch target source when
    file="${1}"
    arch="${2}"
    target="${3}"
    source="${4}"
    when="${5}"
    cat > "${file}" <<EOF
architecture: ${arch}
creation_date: 1793289598
properties:
  description: secreg-template
  os: BusyBox
templates:
  "${target}":
    when:
      - ${when}
    template: ${source}
EOF
}

# secreg_tpl_rejected INST SNIP
# Aborts unless the named instance's start hook failed with SNIP in the log.
secreg_tpl_rejected() {
    # shellcheck disable=SC2039,3043
    local inst snip
    inst="${1}"
    snip="${2}"
    if ! grep -F "instance=${inst}" "${HYPERVE_DIR}/hyperve.log" 2>/dev/null | grep -qF "${snip}"; then
        echo "FAIL: ${inst} template start was not rejected with: ${snip}" >&2
        grep -F "instance=${inst}" "${HYPERVE_DIR}/hyperve.log" 2>/dev/null | tail -n5 >&2 || true
        return 1
    fi
}

test_security_regression_template_traversal() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work f ex arch

    work="${HYPERVE_DIR}/secreg-tpl"
    rm -rf "${work}"
    mkdir -p "${work}"
    rm -f /tmp/secreg-tpl-pwned

    # A real container base to tamper with. Templates apply inside the start
    # hook (forklxc), so a rejection surfaces as a start failure with the real
    # cause recorded in the daemon log. init/start read stdin, fed /dev/null.
    hyperve image export testimage "${work}/base"
    f="$(find "${work}" -maxdepth 1 -name 'base*' | head -1)"
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    arch="$(awk -F'"' '/"architecture"/ {print $4; exit}' "${ex}/metadata.yaml")"
    rm -rf "${ex}"

    # GHSA-7f67-crqm-jgh7 / CVE-2026-23954: a template whose source path escaped
    # the template directory let the daemon read an arbitrary host file as the
    # template and render its content into the instance.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    secreg_tpl_metadata "${ex}/metadata.yaml" "${arch}" "/output" "../../../../../../etc/hostname" create
    tar czf "${work}/tpl-read.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/tpl-read.tar.gz" --alias secreg-tpl-read
    hyperve init secreg-tpl-read secreg-tplread < /dev/null
    if hyperve start secreg-tplread < /dev/null >/dev/null 2>&1; then
        echo "FAIL: template source traversal was accepted at start" >&2
        hyperve delete -f secreg-tplread 2>/dev/null || true
        hyperve image delete secreg-tpl-read 2>/dev/null || true
        false
    fi
    secreg_tpl_rejected secreg-tplread "attempting to read outside of template directory"
    hyperve delete -f secreg-tplread 2>/dev/null || true
    hyperve image delete secreg-tpl-read
    secreg_assert_alive

    # GHSA-83xr-5xxr-mh92 / CVE-2026-33897: a template whose target path escaped
    # the instance rootfs let the daemon write rendered content anywhere on the
    # host as root. The write is now confined to the rootfs via os.Root.
    ex="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${f}" -C "${ex}"
    secreg_tpl_metadata "${ex}/metadata.yaml" "${arch}" "/../../../../../../tmp/secreg-tpl-pwned" "template.tpl" create
    tar czf "${work}/tpl-write.tar.gz" -C "${ex}" .
    rm -rf "${ex}"
    hyperve image import "${work}/tpl-write.tar.gz" --alias secreg-tpl-write
    hyperve init secreg-tpl-write secreg-tplwrite < /dev/null
    if hyperve start secreg-tplwrite < /dev/null >/dev/null 2>&1; then
        echo "FAIL: template target traversal was accepted at start" >&2
        hyperve delete -f secreg-tplwrite 2>/dev/null || true
        hyperve image delete secreg-tpl-write 2>/dev/null || true
        false
    fi
    secreg_tpl_rejected secreg-tplwrite "path escapes from parent"
    hyperve delete -f secreg-tplwrite 2>/dev/null || true
    hyperve image delete secreg-tpl-write
    secreg_assert_alive

    rm -rf "${work}"
    [ ! -e /tmp/secreg-tpl-pwned ] || { echo "FAIL: a template traversal wrote /tmp/secreg-tpl-pwned" >&2; rm -f /tmp/secreg-tpl-pwned; false; }
}

test_security_regression_vm_template_traversal() {
    # GHSA-4qxq-p5hm-3q3p (CVE pending): the traversal guard added to the LXC
    # driver for CVE-2026-48752 was missing from the QEMU driver, so a VM image
    # whose template source path escaped the template directory let the daemon
    # read an arbitrary host file while generating the VM's config share. The
    # guard is now shared by both drivers.

    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work out

    work="${HYPERVE_DIR}/secreg-4qxq"
    rm -rf "${work}"
    mkdir -p "${work}"

    # A minimal VM image whose metadata carries a start template reading a host
    # file outside the template directory. A tiny qcow2 rootfs is enough: the
    # template is applied host-side in generateConfigShare, before QEMU runs.
    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-4qxq\n  os: secreg\ntemplates:\n  /output:\n    when:\n      - start\n    template: ../../../../../../etc/hostname\n' "$(uname -m)" > "${work}/metadata.yaml"
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    qemu-img create -f qcow2 "${work}/rootfs.img" 16M >/dev/null 2>&1

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-4qxq < /dev/null
    hyperve init secreg-4qxq secreg-4qxqvm --vm < /dev/null

    out="$(hyperve start secreg-4qxqvm < /dev/null 2>&1 || true)"
    hyperve stop -f secreg-4qxqvm 2>/dev/null || true
    hyperve delete -f secreg-4qxqvm 2>/dev/null || true
    hyperve image delete secreg-4qxq 2>/dev/null || true
    rm -rf "${work}"

    if ! printf '%s\n' "${out}" | grep -qF "attempting to read outside of template directory"; then
        echo "FAIL: VM template source traversal was not rejected at start" >&2
        printf '  start output: %s\n' "${out}" >&2
        false
        return
    fi

    secreg_assert_alive
}

test_security_regression_vm_screenshot_symlink() {
    # GHSA-q9vp-3wcg-8p4x / CVE-2026-33711: the VM VGA screenshot handler created
    # /tmp/hyperve_screenshot_<id> with os.Create, which follows a pre-planted
    # symlink and truncates and chmods the target as root. The fix removes the
    # path first and recreates it with O_EXCL, discarding any planted symlink.

    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work sockpath id captured victim out protected

    work="$(mktemp -d -p "${TEST_DIR}" XXX)"
    sockpath="${HYPERVE_DIR}/unix.socket"
    victim="${work}/victim"

    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-q9vp\n  os: secreg\n' "$(uname -m)" > "${work}/metadata.yaml"
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    qemu-img create -f qcow2 "${work}/rootfs.img" 64M >/dev/null 2>&1

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-q9vp < /dev/null
    hyperve init secreg-q9vp secreg-q9vpvm --vm < /dev/null

    # A blank framebuffer is enough.
    hyperve start secreg-q9vpvm < /dev/null

    # The screenshot path is derived from the instance's database ID.
    id="$(hyperve admin sql global --format csv,noheader "SELECT id FROM instances WHERE name = 'secreg-q9vpvm'")"
    if [ -z "${id}" ]; then
        echo "FAIL: could not look up the instance ID for the screenshot path" >&2
        false
    fi

    captured="/tmp/hyperve_screenshot_${id}"

    # The attack needs symlink following, which the kernel blocks by default in
    # sticky world-writable dirs; the advisory only bites where it is disabled.
    protected="$(cat /proc/sys/fs/protected_symlinks 2>/dev/null || echo 1)"
    echo 0 > /proc/sys/fs/protected_symlinks 2>/dev/null || true

    printf 'KEEPKEEPKEEP' > "${victim}"
    ln -sf "${victim}" "${captured}"

    curl -k -s --unix-socket "${sockpath}" "hyperve/1.0/instances/secreg-q9vpvm/console?type=vga" -o /dev/null 2>/dev/null || true

    out="$(cat "${victim}" 2>/dev/null || true)"

    printf '%s\n' "${protected}" > /proc/sys/fs/protected_symlinks 2>/dev/null || true

    # The fixed handler removes the planted symlink before creating its own file.
    if [ -L "${captured}" ]; then
        echo "FAIL: the screenshot handler left the planted symlink in place" >&2
        rm -f "${captured}"
        false
    fi

    rm -f "${captured}"
    hyperve stop -f secreg-q9vpvm 2>/dev/null || true
    hyperve delete -f secreg-q9vpvm 2>/dev/null || true
    hyperve image delete secreg-q9vp 2>/dev/null || true
    rm -rf "${work}"

    if [ "${out}" != "KEEPKEEPKEEP" ]; then
        echo "FAIL: VM screenshot followed a planted symlink and clobbered the target" >&2
        false
        return
    fi

    secreg_assert_alive
}

test_security_regression_vm_smbios_key() {
    # GHSA-wxrh-h92w-7p77: smbios11.* keys were placed in QEMU's
    # "-smbios type=11,value=..." argument with only the value escaped, so a key
    # name holding argument separators added SMBIOS parameters of its own, such
    # as a path that QEMU reads as root and exposes to the guest. The entries
    # are now passed through files, so the key never reaches the command line.

    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work secret pid

    work="$(mktemp -d -p "${TEST_DIR}" XXX)"
    secret="${work}/secret"
    echo secreg-wxrh-secret > "${secret}"

    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-wxrh\n  os: secreg\n' "$(uname -m)" > "${work}/metadata.yaml"
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    qemu-img create -f qcow2 "${work}/rootfs.img" 64M >/dev/null 2>&1

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-wxrh < /dev/null
    hyperve init secreg-wxrh secreg-wxrhvm --vm < /dev/null

    # A key that would turn into "value=secreg,path=<secret>,value=x".
    secreg_hyperve query -X PATCH --data '{"config":{"smbios11.secreg,path='"${secret}"',value":"x"}}' /1.0/instances/secreg-wxrhvm
    if ! hyperve start secreg-wxrhvm < /dev/null; then
        echo "FAIL: an smbios11 key name changed the QEMU command line and the VM didn't start" >&2
        hyperve delete -f secreg-wxrhvm
        hyperve image delete secreg-wxrh
        false
    fi

    pid="$(hyperve info secreg-wxrhvm | awk '/^PID:/ {print $2}')"
    if [ -z "${pid}" ]; then
        echo "FAIL: could not look up the QEMU process, test inconclusive" >&2
        false
    fi

    if tr '\0' '\n' < "/proc/${pid}/cmdline" | grep -qF "${secret}"; then
        echo "FAIL: an smbios11 key name added a host file path to the QEMU command line" >&2
        hyperve delete -f secreg-wxrhvm
        hyperve image delete secreg-wxrh
        false
    fi

    # Sanity: the entry was passed on, so the check above did look at a VM carrying it.
    if ! tr '\0' '\n' < "/proc/${pid}/cmdline" | grep -q '^type=11,path='; then
        echo "FAIL: no SMBIOS type 11 entry on the QEMU command line, test inconclusive" >&2
        false
    fi

    hyperve stop -f secreg-wxrhvm
    hyperve delete -f secreg-wxrhvm
    hyperve image delete secreg-wxrh
    rm -rf "${work}"
}

test_security_regression_nbd_socket() {
    # GHSA-3rgf-297m-775x: the NBD servers HyperVE runs to migrate or export a VM's
    # disk bound abstract unix sockets, which live in the network namespace with no
    # permission check, so any local user could connect while a transfer ran and
    # read or write the disk. The sockets are now path sockets in the root only run
    # directory. The regression signal is the inverse of the vulnerability: while an
    # NBD session is live, the server's socket exists as a filesystem path, not as an
    # abstract socket. A revert to abstract sockets leaves no such path behind.
    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to run virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to run virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work port nbdpid holdpid sock i

    work="$(mktemp -d -p "${TEST_DIR}" XXX)"

    # A blank VM is enough: the NBD export works on QEMU's attached block devices
    # through QMP and does not need a guest OS or agent.
    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-3rgf\n  os: secreg\n' "$(uname -m)" > "${work}/metadata.yaml"
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    qemu-img create -f qcow2 "${work}/rootfs.img" 64M >/dev/null 2>&1

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-3rgf < /dev/null
    hyperve init secreg-3rgf secreg-3rgfvm --vm < /dev/null
    hyperve start secreg-3rgfvm < /dev/null

    # Expose the VM's disks over a local NBD proxy; the backend NBD server starts on
    # the first client connection and stays up while that connection is held.
    secreg_hyperve low-level nbd secreg-3rgfvm --address 127.0.0.1:0 > "${work}/nbd.out" 2>&1 &
    nbdpid=$!

    port=""
    for i in $(seq 1 50); do
        port="$(sed -n 's|.*NBD listening on 127.0.0.1:\([0-9]*\).*|\1|p' "${work}/nbd.out" 2>/dev/null | head -1)"
        [ -n "${port}" ] && break
        sleep 0.2
    done

    if [ -z "${port}" ]; then
        echo "FAIL: the NBD proxy did not announce a listening port" >&2
        cat "${work}/nbd.out" >&2 2>/dev/null || true
        kill "${nbdpid}" 2>/dev/null || true
        hyperve delete -f secreg-3rgfvm 2>/dev/null || true
        hyperve image delete secreg-3rgf 2>/dev/null || true
        false
        return
    fi

    # Hold a connection open so the backend NBD server stays up while it is checked.
    # The helper touches "connected" once attached and exits when "release" appears.
    python3 - "${port}" "${work}/connected" "${work}/release" <<'EOF' &
import os, socket, sys, time

port, connected, release = int(sys.argv[1]), sys.argv[2], sys.argv[3]
s = socket.create_connection(("127.0.0.1", port), timeout=10)
open(connected, "w").close()
for _ in range(600):
    if os.path.exists(release):
        break
    time.sleep(0.1)
s.close()
EOF
    holdpid=$!

    for i in $(seq 1 50); do
        [ -e "${work}/connected" ] && break
        sleep 0.2
    done

    # Give the backend server a moment to bind after the proxy accepted the client.
    sock=""
    for i in $(seq 1 50); do
        sock="$(find "${HYPERVE_DIR}/run" -name qemu.nbd -type s 2>/dev/null | head -1)"
        [ -n "${sock}" ] && break
        sleep 0.2
    done

    kill "${holdpid}" "${nbdpid}" 2>/dev/null || true
    wait "${holdpid}" "${nbdpid}" 2>/dev/null || true

    hyperve delete -f secreg-3rgfvm
    hyperve image delete secreg-3rgf
    rm -rf "${work}"

    if [ -z "${sock}" ]; then
        echo "FAIL: no NBD path socket appeared under the run directory; the server may be using an abstract socket again" >&2
        false
        return
    fi

    secreg_assert_alive
}

# secreg_hmac HEXKEY DATA
# Prints the lowercase-hex HMAC-SHA256 of DATA under the hex-encoded key.
secreg_hmac() {
    printf '%s' "${2}" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:${1}" -binary | od -An -vtx1 | tr -d ' \n'
}

# secreg_dotdot N
# Prints N repetitions of "../".
secreg_dotdot() {
    # shellcheck disable=SC2039,3043
    local n i out
    n="${1}"
    i=0
    out=""
    while [ "${i}" -lt "${n}" ]; do
        out="../${out}"
        i=$((i + 1))
    done
    printf '%s' "${out}"
}

# secreg_s3_sign ENDPOINT BUCKET ACCESS SECRET KEY QS BODY [EXTRA_HEADER...]
# Signs a PUT with SigV4 over host;x-amz-content-sha256;x-amz-date and sends it.
# Any EXTRA_HEADER is sent but left out of the signature. SECREG_S3_SHA256, when
# set, is used as the x-amz-content-sha256 value instead of the body hash (for
# the streaming payload markers) and SECREG_S3_DECODED_LENGTH, when set, is sent
# as a signed x-amz-decoded-content-length header. A BODY of the form @FILE is
# read from FILE. Prints the response body followed by a trailing
# "SECREG_HTTP=<code>".
secreg_s3_sign() {
    # shellcheck disable=SC2039,3043
    local endpoint bucket access secret key qs body extra host uri url amz_date date_scope scope body_hash signed decoded canonical canonical_hash sts k sig auth
    endpoint="${1}"
    bucket="${2}"
    access="${3}"
    secret="${4}"
    key="${5}"
    qs="${6}"
    body="${7}"
    shift 7

    host="$(printf '%s' "${endpoint}" | sed -E 's#^[a-z]+://([^/]+).*#\1#')"
    uri="/${bucket}/${key}"
    if [ -n "${qs}" ]; then
        url="${endpoint}${uri}?${qs}"
    else
        url="${endpoint}${uri}"
    fi

    amz_date="$(date -u +%Y%m%dT%H%M%SZ)"
    date_scope="$(printf '%s' "${amz_date}" | cut -c1-8)"
    scope="${date_scope}/us-east-1/s3/aws4_request"
    case "${body}" in
        @*) body_hash="$(sha256sum "${body#@}" | awk '{print $1}')" ;;
        *) body_hash="$(printf '%s' "${body}" | sha256sum | awk '{print $1}')" ;;
    esac
    body_hash="${SECREG_S3_SHA256:-${body_hash}}"
    signed="host;x-amz-content-sha256;x-amz-date"
    decoded=""
    if [ -n "${SECREG_S3_DECODED_LENGTH:-}" ]; then
        signed="${signed};x-amz-decoded-content-length"
        decoded="x-amz-decoded-content-length:${SECREG_S3_DECODED_LENGTH}
"
    fi

    canonical="$(printf 'PUT\n%s\n%s\nhost:%s\nx-amz-content-sha256:%s\nx-amz-date:%s\n%s\n%s\n%s' \
        "${uri}" "${qs}" "${host}" "${body_hash}" "${amz_date}" "${decoded}" "${signed}" "${body_hash}")"
    canonical_hash="$(printf '%s' "${canonical}" | sha256sum | awk '{print $1}')"
    sts="$(printf 'AWS4-HMAC-SHA256\n%s\n%s\n%s' "${amz_date}" "${scope}" "${canonical_hash}")"

    k="$(printf 'AWS4%s' "${secret}" | od -An -vtx1 | tr -d ' \n')"
    k="$(secreg_hmac "${k}" "${date_scope}")"
    k="$(secreg_hmac "${k}" "us-east-1")"
    k="$(secreg_hmac "${k}" "s3")"
    k="$(secreg_hmac "${k}" "aws4_request")"
    sig="$(secreg_hmac "${k}" "${sts}")"
    auth="AWS4-HMAC-SHA256 Credential=${access}/${scope},SignedHeaders=${signed},Signature=${sig}"

    for extra in "$@"; do
        set -- "$@" -H "${extra}"
        shift
    done
    if [ -n "${SECREG_S3_DECODED_LENGTH:-}" ]; then
        set -- "$@" -H "X-Amz-Decoded-Content-Length: ${SECREG_S3_DECODED_LENGTH}"
    fi
    set -- "$@" -ksS -w '\nSECREG_HTTP=%{http_code}' -X PUT "${url}" \
        -H "Host: ${host}" -H "X-Amz-Date: ${amz_date}" \
        -H "X-Amz-Content-Sha256: ${body_hash}" -H "Authorization: ${auth}" \
        --data-binary "${body}"
    curl "$@"
}

test_security_regression_bucket_security() {
    # shellcheck disable=SC2039,3043
    local hyperve_backend poolName loop_file_1 loop_device_1 mnt rc
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    hyperve_backend="$(storage_backend "$HYPERVE_DIR")"
    poolName="$(hyperve profile device get default root pool)"
    mnt=""

    # Buckets on a dir pool need a real filesystem (the suite may run on tmpfs).
    if [ "${hyperve_backend}" = "dir" ]; then
        configure_loop_device loop_file_1 loop_device_1
        mkfs.ext4 "${loop_device_1}"
        mnt="${TEST_DIR}/secreg-s3sig-mnt"
        mkdir "${mnt}"
        mount "${loop_device_1}" "${mnt}"
        losetup -d "${loop_device_1}"
        mkdir "${mnt}/s3"
        hyperve storage create secreg-s3sig dir source="${mnt}/s3"
        poolName="secreg-s3sig"
    fi

    # Run in a subshell so that a failure doesn't leave the mount behind.
    set +e
    (
        set -e
        secreg_bucket_security_run "${poolName}"
    )
    rc=$?
    set -e

    if [ "${hyperve_backend}" = "dir" ]; then
        hyperve storage delete secreg-s3sig || true
        umount -l "${mnt}" 2>/dev/null || true
        deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    fi

    return "${rc}"
}

secreg_bucket_security_run() {
    # shellcheck disable=SC2039,3043
    local poolName buckets_addr endpoint ak sk out code up upenc vsz vsz2

    poolName="${1}"

    buckets_addr="127.0.0.1:$(local_tcp_port)"
    hyperve config set core.storage_buckets_address "${buckets_addr}"
    endpoint="https://${buckets_addr}"

    ak="SECREGS3ACCESS0001"
    sk="secregs3secretkey0001"
    hyperve storage bucket create "${poolName}" secreg-s3bkt
    hyperve storage bucket key create "${poolName}" secreg-s3bkt signer --role=admin --access-key="${ak}" --secret-key="${sk}" >/dev/null

    # Sanity: a correctly signed request is accepted, so the rejections below are
    # the security checks firing and not a broken signing helper.
    out="$(secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" sanitykey "" "hello")"
    code="$(printf '%s' "${out}" | sed -n 's/.*SECREG_HTTP=//p')"
    if [ "${code}" != "200" ]; then
        echo "FAIL: a valid SigV4 PutObject was rejected (HTTP ${code}); signing helper is broken" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # GHSA-ccjc-4qc3-jxqc / CVE-2026-48753: the S3 multipart upload ID was joined
    # to the uploads directory unsanitized, so a ../ upload ID let a signed part
    # write an arbitrary file on the host. The ID is now confined via os.Root.
    rm -rf /tmp/secreg-s3pwned
    mkdir /tmp/secreg-s3pwned
    up="$(secreg_dotdot 50)tmp/secreg-s3pwned"
    upenc="$(printf '%s' "${up}" | sed 's#/#%2F#g')"
    out="$(secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" anykey "partNumber=1&uploadId=${upenc}" "marker")"
    code="$(printf '%s' "${out}" | sed -n 's/.*SECREG_HTTP=//p')"
    if [ "${code}" = "200" ] || [ -e /tmp/secreg-s3pwned/part-00001 ]; then
        echo "FAIL: S3 multipart upload ID traversal was accepted (HTTP ${code})" >&2
        printf '  got: %s\n' "${out}" >&2
        rm -rf /tmp/secreg-s3pwned
        false
    fi
    rm -rf /tmp/secreg-s3pwned
    secreg_assert_alive

    # GHSA-mmj7-8rgf-mx2h / CVE-2026-115374: x-amz-* headers not covered by the
    # signature were honored, so an unsigned X-Amz-Copy-Source on an otherwise
    # valid request copied another object onto the target key.
    out="$(secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" targetkey "" "" "X-Amz-Copy-Source: secreg-s3bkt/sanitykey")"
    if ! printf '%s\n' "${out}" | grep -qiE 'must be signed|accessdenied'; then
        echo "FAIL: an unsigned X-Amz-Copy-Source header was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
    secreg_assert_alive

    # GHSA-8r3h-vc36-6xpx, GHSA-x8gj-2q73-qr6j / CVE-2026-115371. A restricted TLS
    # cert gets read-only access to the default project's inherited resources, but
    # only when reached through a project it is trusted for. secreg-x8p disables the
    # buckets feature so it inherits the bucket created in the default project above.
    # (The view/edit split that x8gj's key endpoints and pf5w's recursive key
    # stripping rely on needs a fine-grained authorizer; a TLS cert has full access
    # within its own projects, so those are covered by the OpenFGA suite instead.)
    hyperve project create secreg-x8p -c features.storage.buckets=false
    secreg_trust_restricted secreg-x8 secreg-x8p

    # GHSA-8r3h-vc36-6xpx: the inherited read is only allowed when reached through a
    # project the cert is trusted for. The cert may view the bucket through
    # secreg-x8p (which inherits it)...
    # GHSA-537m-jhcr-hxmm: the aws-chunked decoder allocated a buffer of the size
    # declared in each chunk header before reading it, with no bound and no check
    # against the declared decoded length, so a bucket key holder could make the
    # daemon reserve gigabytes per request. A 2GiB chunk is declared for a one
    # byte payload; it must be refused without the buffer being allocated.
    vsz="$(awk '/^VmSize:/ {print $2}' "/proc/$(cat "${HYPERVE_DIR}/hyperve.pid")/status")"
    out="$(SECREG_S3_SHA256=STREAMING-UNSIGNED-PAYLOAD-TRAILER SECREG_S3_DECODED_LENGTH=1 secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" chunkedkey "" "$(printf '80000000;chunk-signature=\r\nAAAAAAAAAAAAAAAA')" \
        "Content-Encoding: aws-chunked")"
    if ! printf '%s\n' "${out}" | grep -q 'chunk size'; then
        echo "FAIL: an oversized aws-chunked chunk was not refused by the decoder" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    vsz2="$(awk '/^VmSize:/ {print $2}' "/proc/$(cat "${HYPERVE_DIR}/hyperve.pid")/status")"
    if [ $((vsz2 - vsz)) -gt 524288 ]; then
        echo "FAIL: hyperved grew by $(((vsz2 - vsz) / 1024))MiB on a declared 2GiB chunk" >&2
        false
    fi

    # A chunk within the declared length but over the implementation bound is
    # refused too, and an honest small chunk still goes through.
    out="$(SECREG_S3_SHA256=STREAMING-UNSIGNED-PAYLOAD-TRAILER SECREG_S3_DECODED_LENGTH=33554432 secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" chunkedkey "" "$(printf '2000000;chunk-signature=\r\nAAAAAAAAAAAAAAAA')" \
        "Content-Encoding: aws-chunked")"
    if ! printf '%s\n' "${out}" | grep -q 'chunk size'; then
        echo "FAIL: a 32MiB aws-chunked chunk was not refused by the decoder" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    printf '5\r\nhello\r\n0\r\n\r\n' > "${TEST_DIR}/secreg-chunked"
    out="$(SECREG_S3_SHA256=STREAMING-UNSIGNED-PAYLOAD-TRAILER SECREG_S3_DECODED_LENGTH=5 secreg_s3_sign "${endpoint}" secreg-s3bkt "${ak}" "${sk}" chunkedkey "" "@${TEST_DIR}/secreg-chunked" \
        "Content-Encoding: aws-chunked")"
    rm -f "${TEST_DIR}/secreg-chunked"
    code="$(printf '%s\n' "${out}" | sed -n 's/^SECREG_HTTP=//p')"
    if [ "${code}" != "200" ]; then
        echo "FAIL: a valid aws-chunked upload was refused" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    secreg_cert_allowed secreg-x8 "/1.0/storage-pools/${poolName}/buckets/secreg-s3bkt?project=secreg-x8p"
    # ...but not by addressing the default project directly.
    secreg_cert_forbidden secreg-x8 "/1.0/storage-pools/${poolName}/buckets/secreg-s3bkt?project=default"
    # GHSA-x8gj-2q73-qr6j: the key endpoints require can_edit, so the inherited
    # default project exposes no S3 credentials to the restricted cert.
    secreg_cert_forbidden secreg-x8 "/1.0/storage-pools/${poolName}/buckets/secreg-s3bkt/keys?project=default"
    secreg_cert_forbidden secreg-x8 "/1.0/storage-pools/${poolName}/buckets/secreg-s3bkt/keys/signer?project=default"

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-x8.crt")"
    hyperve project delete secreg-x8p
    rm -f "${HYPERVE_CONF}/secreg-x8.crt" "${HYPERVE_CONF}/secreg-x8.key"
    secreg_assert_alive

    hyperve storage bucket delete "${poolName}" secreg-s3bkt
    hyperve config unset core.storage_buckets_address
}

test_security_regression_systemd_credential() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local key out

    rm -f /tmp/secreg-cred-pwned
    hyperve init testimage secreg-credinst < /dev/null

    # GHSA-q4q8-7f2j-9h9f / CVE-2026-33945: a systemd credential name may itself
    # contain periods and slashes, so "systemd.credential.../../../path" escaped
    # the per-instance credentials directory and wrote an arbitrary host file as
    # root at start. The write is now confined to that directory via os.Root.
    key="systemd.credential.$(secreg_dotdot 12)tmp/secreg-cred-pwned"
    hyperve config set secreg-credinst "${key}=pwned"
    out="$(hyperve start secreg-credinst < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-credinst 2>/dev/null || true
    if ! printf '%s\n' "${out}" | grep -qF "path escapes from parent"; then
        echo "FAIL: systemd credential name traversal was not rejected at start" >&2
        printf '  got: %s\n' "${out}" >&2
        rm -f /tmp/secreg-cred-pwned
        false
    fi
    secreg_assert_alive

    [ ! -e /tmp/secreg-cred-pwned ] || { echo "FAIL: a systemd credential wrote /tmp/secreg-cred-pwned" >&2; rm -f /tmp/secreg-cred-pwned; false; }
}

test_security_regression_rebuild_idmap() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local base i

    # GHSA-9c46-v3hw-v6m8: rebuilding a never-started unprivileged container cleared
    # all three idmap volatile keys, and the start-time check only reallocated a map
    # when one already existed, so the container booted with an identity map and ran
    # as privileged (container root = host root). A map must be allocated when none
    # is set. Inside the guest the uid map must therefore not map root to host uid 0.
    hyperve init testimage secreg-rb < /dev/null
    hyperve rebuild testimage secreg-rb < /dev/null
    hyperve start secreg-rb < /dev/null

    base=""
    for i in $(seq 1 30); do
        base="$(hyperve exec secreg-rb -- cat /proc/self/uid_map 2>/dev/null | awk 'NR==1{print $2}')"
        [ -n "${base}" ] && break
        sleep 0.5
    done
    hyperve delete -f secreg-rb

    if [ -z "${base}" ]; then
        echo "FAIL: could not read the container uid map after rebuild and start" >&2
        false
    fi
    if [ "${base}" = "0" ]; then
        echo "FAIL: rebuilt container booted with an identity idmap (running privileged)" >&2
        false
    fi
}

test_security_regression_operation_cancel() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local opid

    # GHSA-cwg9-8mc4-hf7j: operations with no specific permission (such as the token
    # operations behind trust tokens) could be cancelled by any authenticated client
    # by UUID. Cancellation is now limited to the operation's requestor or a client
    # that can edit the project. A restricted certificate scoped elsewhere must not
    # be able to cancel the pending token operation.
    hyperve project create secreg-opcp
    secreg_trust_restricted secreg-opout secreg-opcp

    hyperve config trust add secreg-optok >/dev/null
    opid=""
    for _ in $(seq 1 20); do
        opid="$(hyperve operation list --all-projects --format csv 2>/dev/null | awk -F, '$2 == "TOKEN" && $4 == "RUNNING" { print $1; exit }')"
        [ -n "${opid}" ] && break
        sleep 0.5
    done
    if [ -z "${opid}" ]; then
        echo "FAIL: could not obtain a pending token operation id" >&2
        false
    fi

    secreg_cert_forbidden secreg-opout "/1.0/operations/${opid}" -X DELETE

    hyperve operation delete "${opid}" 2>/dev/null || true
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-opout.crt")"
    hyperve project delete secreg-opcp
    rm -f "${HYPERVE_CONF}/secreg-opout.crt" "${HYPERVE_CONF}/secreg-opout.key"
}

test_security_regression_operation_secret() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local sock create opid control getop

    # GHSA-h2j8-4crh-vhfc: websocket operations (migration, exec, console) embed
    # their per-connection secrets in the operation metadata. These were broadcast
    # to every event listener and returned by operation queries, so a project event
    # viewer could read a migration's secret and hijack its data channels. The
    # secrets are now returned only in the synchronous create response and stripped
    # from every other render. Exec exercises the same render path without a live
    # migration: its metadata carries the "fds" secret map.
    hyperve launch testimage secreg-opsec
    sock="${HYPERVE_DIR}/unix.socket"

    create="$(curl -s --unix-socket "${sock}" -X POST \
        -d '{"command":["/bin/sh"],"wait-for-websocket":true,"interactive":false,"environment":{}}' \
        hyperve/1.0/instances/secreg-opsec/exec)"

    # The create response is the one-time secret delivery, so it must carry the
    # secrets; otherwise their absence from the query below would prove nothing.
    control="$(printf '%s\n' "${create}" | jq -r '.metadata.metadata.fds.control // empty')"
    if [ -z "${control}" ]; then
        echo "FAIL: the exec create response did not contain the websocket secrets" >&2
        printf '  got: %s\n' "${create}" >&2
        false
    fi

    opid="$(printf '%s\n' "${create}" | jq -r '.metadata.id')"

    getop="$(curl -s --unix-socket "${sock}" "hyperve/1.0/operations/${opid}")"

    # Querying the operation must not return the secrets.
    if printf '%s\n' "${getop}" | jq -e '.metadata.metadata.fds' >/dev/null 2>&1; then
        echo "FAIL: querying the operation leaked the websocket secrets" >&2
        printf '  got: %s\n' "${getop}" >&2
        false
    fi

    # Sanity: the operation is still rendered (its other metadata is present), so
    # the absence above is the strip and not a missing or empty operation.
    if ! printf '%s\n' "${getop}" | jq -e '.metadata.metadata.command' >/dev/null 2>&1; then
        echo "FAIL: the operation query did not return the expected metadata" >&2
        printf '  got: %s\n' "${getop}" >&2
        false
    fi

    hyperve operation delete "${opid}" 2>/dev/null || true
    hyperve delete -f secreg-opsec
}

test_security_regression_guestapi_image() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local fp_other fp_local out

    # Build the /dev/hyperve guest-API client; busybox has no HTTP-over-unix-socket
    # tool, so the request from inside the container goes through this helper.
    (
        cd dev_hyperve-client || return
        go build -tags netgo -buildvcs=false ./...
    )

    # GHSA-f7xp-22ph-v444: the guest-API image export forwarded the guest-controlled
    # "project" query parameter straight to imageExport, so a container with
    # security.guestapi.images could export any public image of any project. The
    # project is now pinned to the instance's own project.

    # A distinct public image present only in another project.
    hyperve project create secreg-gimg -c features.images=true -c features.profiles=false
    hyperve image copy testimage local: --project default --target-project secreg-gimg --alias secreg-base
    hyperve init secreg-base secreg-gpub --project secreg-gimg

    # Two unmodified instances published in the same second get the same fingerprint.
    echo secreg-other | hyperve file push - secreg-gpub/secreg-other --project secreg-gimg

    hyperve publish secreg-gpub --project secreg-gimg --alias secreg-other --public
    hyperve delete secreg-gpub --project secreg-gimg
    # The guest-API export matches on the exact (full) fingerprint.
    fp_other="$(hyperve image info secreg-other --project secreg-gimg | awk '/^Fingerprint:/ {print $2}')"

    # A distinct public image in the container's own (default) project, for the
    # positive control below.
    hyperve init testimage secreg-lpub
    hyperve publish secreg-lpub --alias secreg-local --public
    hyperve delete secreg-lpub
    fp_local="$(hyperve image info secreg-local | awk '/^Fingerprint:/ {print $2}')"

    hyperve launch testimage secreg-gctr -c security.guestapi=true -c security.guestapi.images=true
    hyperve file push --mode 0755 dev_hyperve-client/dev_hyperve-client secreg-gctr/bin/

    # Sanity: a public image in the container's own project exports, so the
    # cross-project rejection below is the pin and not a broken client.
    out="$(hyperve exec secreg-gctr -- dev_hyperve-client image-export "${fp_local}" default)"
    if [ "${out}" != "status=200" ]; then
        echo "FAIL: guest-API export of an in-project public image did not return 200" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # The attack: the other project's image does not exist in the instance's own
    # project, so pinning must turn the export into a not-found instead of leaking it.
    out="$(hyperve exec secreg-gctr -- dev_hyperve-client image-export "${fp_other}" secreg-gimg)"
    if [ "${out}" != "status=404" ]; then
        echo "FAIL: the guest API exported an image from another project" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve delete -f secreg-gctr
    hyperve image delete secreg-local
    hyperve image delete secreg-other --project secreg-gimg
    hyperve image delete secreg-base --project secreg-gimg
    hyperve project delete secreg-gimg
    rm -f dev_hyperve-client/dev_hyperve-client
}

test_security_regression_networkacl_events() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local out

    # GHSA-9f75-5fjw-5jvv: OVN network-acl log events are broadcast with an empty
    # project, so the per-project permission check in the event server is skipped
    # and a client with view-events on any single project received every project's
    # ACL logs. network-acl is now a privileged event type (like logging): a client
    # without server-level privileged-event access is refused when it asks for it.
    hyperve project create secreg-aclp
    secreg_trust_restricted secreg-aclc secreg-aclp

    secreg_cert_forbidden secreg-aclc "/1.0/events?project=secreg-aclp&type=network-acl"

    # Sanity: the same restricted cert may subscribe to a non-privileged event type
    # on its project, so the rejection above is the privileged-type gate and not a
    # blanket events or project denial. The stream stays open, so bound the wait.
    out="$(curl -k -s --max-time 3 \
        --cert "${HYPERVE_CONF}/secreg-aclc.crt" --key "${HYPERVE_CONF}/secreg-aclc.key" \
        "https://${HYPERVE_ADDR}/1.0/events?project=secreg-aclp&type=lifecycle" 2>/dev/null || true)"
    if printf '%s\n' "${out}" | grep -q '"error_code":403'; then
        echo "FAIL: the restricted cert could not subscribe to a non-privileged event type (setup/authz issue)" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-aclc.crt")"
    hyperve project delete secreg-aclp
    rm -f "${HYPERVE_CONF}/secreg-aclc.crt" "${HYPERVE_CONF}/secreg-aclc.key"
}

test_security_regression_guestapi_cgroup() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out

    # Build the guest-API client; busybox has no HTTP-over-unix-socket tool.
    (
        cd dev_hyperve-client || return
        go build -tags netgo -buildvcs=false ./...
    )

    # GHSA-v736-5xp3-jghf: the guest API maps a connection to its instance from the
    # peer PID, falling back to the process cgroup path. The fallback accepted the
    # first "lxc.monitor." found anywhere in the path, so a container could create a
    # cgroup named after another container below its own and be served that other
    # container's guest API. Only the first lxc.payload./lxc.monitor. component is
    # trusted now. Both instances share the default idmap so the guest-API uid check
    # (root maps to the same host uid) does not mask the misidentification.
    hyperve launch testimage secreg-cgvictim
    hyperve launch testimage secreg-cgattack
    hyperve file push --mode 0755 dev_hyperve-client/dev_hyperve-client secreg-cgattack/bin/

    # The attack script forges a cgroup named after the victim, moves the querying
    # process into it, then hits the guest API. It is pushed as a file (not an inline
    # exec) to survive the test hyperve wrapper's argument handling. meta-data names
    # the identified instance; the SETUP_FAIL markers ensure the attack was actually
    # staged, so a pass can't come from the forged cgroup silently not taking effect.
    cat > "${HYPERVE_DIR}/secreg-cgattack.sh" << 'SCRIPT'
#!/bin/sh
mkdir -p /sys/fs/cgroup/lxc.monitor.secreg-cgvictim 2>/dev/null || { echo SETUP_FAIL_MKDIR; exit 0; }
echo $$ > /sys/fs/cgroup/lxc.monitor.secreg-cgvictim/cgroup.procs 2>/dev/null || { echo SETUP_FAIL_MOVE; exit 0; }
grep -q lxc.monitor.secreg-cgvictim /proc/self/cgroup || { echo SETUP_FAIL_APPLY; exit 0; }
exec dev_hyperve-client meta-data
SCRIPT
    hyperve file push --mode 0755 "${HYPERVE_DIR}/secreg-cgattack.sh" secreg-cgattack/root/secreg-cgattack.sh
    out="$(secreg_hyperve exec secreg-cgattack -- /root/secreg-cgattack.sh)"

    case "${out}" in
        *SETUP_FAIL*)
            echo "FAIL: could not stage the forged cgroup inside the container" >&2
            printf '  got: %s\n' "${out}" >&2
            false
            ;;
    esac

    if printf '%s\n' "${out}" | grep -q 'local-hostname: secreg-cgvictim'; then
        echo "FAIL: a forged cgroup made the guest API serve another instance" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    if ! printf '%s\n' "${out}" | grep -q 'local-hostname: secreg-cgattack'; then
        echo "FAIL: the guest API did not identify the connecting container as itself" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve delete -f secreg-cgattack secreg-cgvictim
    rm -f dev_hyperve-client/dev_hyperve-client "${HYPERVE_DIR}/secreg-cgattack.sh"
}

test_security_regression_s3_signed_payload() {
    # shellcheck disable=SC2039,3043
    local hyperve_backend poolName buckets_addr loop_file_1 loop_device_1 mnt ak sk
    # shellcheck disable=SC2039,3043
    local pid baseline peak growth body bodyHash auth date code curlpid cur i

    hyperve_backend="$(storage_backend "$HYPERVE_DIR")"
    case "${hyperve_backend}" in
        ceph | linstor)
            echo "==> SKIP: Local storage needed for the S3 bucket server"
            export TEST_UNMET_REQUIREMENT="local storage needed for the S3 bucket server"
            return
            ;;
    esac

    # GHSA-8mgx-h4v8-xqv2: the local S3 server verified a signed-payload request by
    # reading the whole body into memory to check its hash before verifying the
    # signature. Anyone knowing a valid access key could make the daemon buffer an
    # arbitrarily large body. The signature is now checked first and the body is
    # hashed as it streams, so a bad-signature request is rejected without buffering.
    poolName="$(hyperve profile device get default root pool)"
    mnt=""

    # Buckets on a dir pool need a real filesystem (the suite may run on tmpfs).
    if [ "${hyperve_backend}" = "dir" ]; then
        configure_loop_device loop_file_1 loop_device_1
        mkfs.ext4 "${loop_device_1}"
        mnt="${TEST_DIR}/secreg-s3dos-mnt"
        mkdir "${mnt}"
        mount "${loop_device_1}" "${mnt}"
        losetup -d "${loop_device_1}"
        mkdir "${mnt}/s3"
        hyperve storage create secreg-s3dos dir source="${mnt}/s3"
        poolName="secreg-s3dos"
    fi

    buckets_addr="127.0.0.1:$(local_tcp_port)"
    hyperve config set core.storage_buckets_address "${buckets_addr}"

    ak="SECREGS3DOSKEY0001"
    sk="secregs3dossecret0001"
    hyperve storage bucket create "${poolName}" secreg-s3dos
    hyperve storage bucket key create "${poolName}" secreg-s3dos signer --role=admin --access-key="${ak}" --secret-key="${sk}" > /dev/null

    # A valid access key, a signed-payload hash (so the body-hash path is taken) and a
    # deliberately wrong signature. The hash need not match the body: pre-fix the body
    # is buffered before that is noticed, post-fix the bad signature is caught first.
    date="20260101T000000Z"
    bodyHash="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    auth="AWS4-HMAC-SHA256 Credential=${ak}/20260101/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=0000000000000000000000000000000000000000000000000000000000000000"

    # Sanity: a small request with this bad signature is rejected (4xx), confirming the
    # endpoint is live, the access key is known and the request reaches authentication.
    code="$(curl -k -s -o /dev/null -w '%{http_code}' -X PUT \
        -H "Expect:" -H "X-Amz-Date: ${date}" -H "X-Amz-Content-Sha256: ${bodyHash}" \
        -H "Authorization: ${auth}" --data-binary "probe" \
        "https://${buckets_addr}/secreg-s3dos/secreg-probe")"
    case "${code}" in
        4*) ;;
        *)
            echo "FAIL: probe request was not rejected (http ${code}); test setup is broken" >&2
            false
            ;;
    esac

    pid="$(cat "${HYPERVE_DIR}/hyperve.pid")"
    body="${TEST_DIR}/secreg-s3dos-body"
    head -c 209715200 /dev/zero > "${body}"

    baseline="$(awk '/^VmRSS:/ {print $2}' "/proc/${pid}/status")"
    baseline="${baseline:-0}"

    # Upload the body slowly so the daemon's memory can be sampled while in flight.
    # Pre-fix the daemon buffers the whole body before rejecting on the signature;
    # post-fix it rejects immediately and never reads the body.
    curl -k -s -o /dev/null --max-time 30 --limit-rate 50M -X PUT \
        -H "Expect:" -H "X-Amz-Date: ${date}" -H "X-Amz-Content-Sha256: ${bodyHash}" \
        -H "Authorization: ${auth}" -T "${body}" \
        "https://${buckets_addr}/secreg-s3dos/secreg-dos" &
    curlpid=$!

    peak="${baseline}"
    i=0
    while kill -0 "${curlpid}" 2>/dev/null && [ "${i}" -lt 2000 ]; do
        cur="$(awk '/^VmRSS:/ {print $2}' "/proc/${pid}/status" 2>/dev/null)"
        cur="${cur:-0}"
        if [ "${cur}" -gt "${peak}" ]; then
            peak="${cur}"
        fi

        i=$((i + 1))
        sleep 0.05
    done
    wait "${curlpid}" 2>/dev/null || true

    cur="$(awk '/^VmRSS:/ {print $2}' "/proc/${pid}/status" 2>/dev/null)"
    cur="${cur:-0}"
    if [ "${cur}" -gt "${peak}" ]; then
        peak="${cur}"
    fi

    growth=$((peak - baseline))
    echo "==> s3_signed_payload RSS baseline=${baseline}kB peak=${peak}kB growth=${growth}kB"
    if [ "${growth}" -gt 51200 ]; then
        echo "FAIL: a 200MiB bad-signature request grew hyperved RSS by ${growth}kB (buffered body)" >&2
        false
    fi

    secreg_assert_alive

    rm -f "${body}"
    hyperve storage bucket delete "${poolName}" secreg-s3dos
    hyperve config unset core.storage_buckets_address
    if [ "${hyperve_backend}" = "dir" ]; then
        hyperve storage delete secreg-s3dos
        [ -z "${mnt}" ] || umount "${mnt}" 2>/dev/null || true
        deconfigure_loop_device "${loop_file_1}" "${loop_device_1}"
    fi
}

test_security_regression_copy_privileged() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local pool

    pool="$(hyperve storage list --format csv --columns n | head -n1)"

    # GHSA-mq9x-prm8-3vpw / CVE-2026-62941: on a cross-project instance copy the
    # project restriction check ran only BEFORE the source instance's config was
    # merged into the request, so a privileged source could be copied into a
    # restricted project and carry security.privileged past the restriction. The
    # merged config is re-checked now.
    #
    # The request is sent raw with an empty config: the CLI would forward the source
    # config itself, which the pre-merge check already catches, so that would not
    # exercise the vulnerable path. With config empty the privileged key is only
    # introduced by the server-side source merge. A local root disk on the source is
    # carried by that same merge, so with no profiles the only restricted key is
    # security.privileged, making "Privileged containers are forbidden" the sole
    # possible rejection rather than an unrelated device restriction.
    hyperve project create secreg-mq9x -c restricted=true

    hyperve init testimage secreg-mq9x-src -c security.privileged=true
    hyperve config device add secreg-mq9x-src root disk pool="${pool}" path=/

    secreg_query_reject 'Privileged containers are forbidden' POST "/1.0/instances?project=secreg-mq9x" \
        '{"name":"secreg-mq9x-dst","source":{"type":"copy","source":"secreg-mq9x-src","project":"default"},"profiles":[],"config":{},"devices":{}}'

    if hyperve info secreg-mq9x-dst --project secreg-mq9x > /dev/null 2>&1; then
        echo "FAIL: a privileged instance was copied into a restricted project" >&2
        hyperve delete -f secreg-mq9x-dst --project secreg-mq9x
        false
    fi

    hyperve delete -f secreg-mq9x-src
    hyperve project delete secreg-mq9x
}

test_security_regression_snapshot_restore_privileged() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local pool

    pool="$(hyperve storage list --format csv --columns n | head -n1)"

    # GHSA-48q5-w887-33wv / CVE-2026-48751: snapshot restore ignored project
    # restrictions, so a snapshot carrying a restricted key (raw.lxc, raw.qemu,
    # security.privileged, ...) could be restored in a restricted project to run a
    # low-level or privileged instance and execute arbitrary commands on the host.
    # Restore now re-checks the snapshot's config against the project restrictions.
    #
    # A snapshot is taken carrying raw.lxc while low-level config is still allowed, the
    # key is cleared, then low-level config is blocked, mirroring a snapshot that holds
    # a now-forbidden key (as produced by crafting an instance elsewhere and moving it
    # in). Restoring it must be rejected. raw.lxc is used rather than security.privileged
    # because the latter also flips the idmap, which trips the volatile-config check on
    # a different key first; raw.lxc changes nothing volatile, isolating the low-level
    # restriction. Restore reverts config in place rather than re-creating, so this
    # check (not a create-path one) is what blocks it.
    hyperve project create secreg-48q5 -c restricted=true -c restricted.containers.lowlevel=allow -c restricted.snapshots=allow -c features.images=false
    hyperve profile device add default root disk pool="${pool}" path=/ --project secreg-48q5
    hyperve init testimage secreg-48q5-c1 --project secreg-48q5 -c raw.lxc="lxc.environment=SECREG=1"
    hyperve snapshot create secreg-48q5-c1 snap0 --project secreg-48q5
    hyperve config unset secreg-48q5-c1 raw.lxc --project secreg-48q5
    hyperve project set secreg-48q5 restricted.containers.lowlevel=block

    secreg_expect_fail 'Use of low-level config "raw.lxc"' \
        hyperve snapshot restore secreg-48q5-c1 snap0 --project secreg-48q5

    hyperve delete -f secreg-48q5-c1 --project secreg-48q5
    hyperve project delete secreg-48q5
}

test_security_regression_import_body_limit() {
    # shellcheck disable=SC2039,3043
    local out big

    # GHSA-98vh-x9cx-9cfp: many endpoints streamed an unbounded request body into
    # memory or temporary files, so an authenticated user could exhaust the host's
    # disk or memory. Request bodies are now capped at 1 MiB except on endpoints that
    # genuinely need a large body (images, instances, volumes, buckets, file pushes),
    # which opt out via LargeRequest. A 2 MiB body to a normal endpoint (profiles) is
    # read through MaxBytesReader and must be rejected.
    big="${TEST_DIR}/secreg-98vh-body"
    {
        printf '{"name":"secreg-98vh","config":{"user.pad":"'
        head -c 2097152 /dev/zero | tr '\0' 'A'
        printf '"}}'
    } > "${big}"

    out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X POST -H "Content-Type: application/json" --data-binary @"${big}" hyperve/1.0/profiles)"
    if ! printf '%s\n' "${out}" | grep -q "request body too large"; then
        echo "FAIL: a 2MiB body on a non-large endpoint was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    rm -f "${big}"
    hyperve profile delete secreg-98vh 2>/dev/null || true
}

test_security_regression_cert_chain() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local out

    # GHSA-xg75-xf37-cph9: the HTTPS listener uses tls.RequestClientCert, so the
    # handshake only proves possession of the first certificate in the client's
    # chain. The trust checks looped over the whole chain and matched each entry, so
    # a client could authenticate as any trust entry by appending that entry's
    # certificate to its own chain. Only the first peer certificate is trusted now.
    gen_cert_and_key "${HYPERVE_CONF}/secreg-trusted.key" "${HYPERVE_CONF}/secreg-trusted.crt" "secreg-trusted.local"
    hyperve config trust add-certificate "${HYPERVE_CONF}/secreg-trusted.crt"
    gen_cert_and_key "${HYPERVE_CONF}/secreg-attacker.key" "${HYPERVE_CONF}/secreg-attacker.crt" "secreg-attacker.local"

    # Sanity: the trusted certificate on its own authenticates, so "untrusted" below
    # is the chain being rejected and not some unrelated breakage.
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-trusted.crt" --key "${HYPERVE_CONF}/secreg-trusted.key" "https://${HYPERVE_ADDR}/1.0")"
    if ! printf '%s\n' "${out}" | grep -q '"auth":"trusted"'; then
        echo "FAIL: the trusted certificate did not authenticate; test setup is broken" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Present the untrusted attacker certificate as the leaf with the trusted
    # certificate appended; the connection must be treated as untrusted.
    cat "${HYPERVE_CONF}/secreg-attacker.crt" "${HYPERVE_CONF}/secreg-trusted.crt" > "${HYPERVE_CONF}/secreg-chain.crt"
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-chain.crt" --key "${HYPERVE_CONF}/secreg-attacker.key" "https://${HYPERVE_ADDR}/1.0")"
    if ! printf '%s\n' "${out}" | grep -q '"auth":"untrusted"'; then
        echo "FAIL: a trusted certificate appended to an untrusted chain was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-trusted.crt")"
    rm -f "${HYPERVE_CONF}/secreg-trusted.crt" "${HYPERVE_CONF}/secreg-trusted.key" \
        "${HYPERVE_CONF}/secreg-attacker.crt" "${HYPERVE_CONF}/secreg-attacker.key" "${HYPERVE_CONF}/secreg-chain.crt"
}

test_security_regression_image_fingerprint() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local body

    # GHSA-p2v3-6wvc-cv3p: imageDownload used the requested fingerprint directly as
    # an on-disk file name. On the remote-copy path a request carrying a secret skips
    # alias resolution, so the raw fingerprint reached the filesystem and a value with
    # path separators could escape the images directory. The fingerprint is now
    # validated as a hex string before any filesystem use. The check runs before the
    # download connects, so a secret request to the local server with a traversal
    # fingerprint is rejected up front.
    body='{"source":{"type":"image","mode":"pull","server":"https://'"${HYPERVE_ADDR}"'","protocol":"hyperve","secret":"secreg","fingerprint":"../../../../../../tmp/secreg-p2v3"}}'
    secreg_expect_fail 'Invalid image fingerprint' secreg_hyperve query --wait -X POST --data "${body}" /1.0/images
    rm -f /tmp/secreg-p2v3.download /tmp/secreg-p2v3.download.rootfs
    secreg_assert_alive
}

test_security_regression_image_cross_project() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp op out sane

    # GHSA-c6wx-8679-hpr9: imageDownload reused an identical image already present
    # in another project without checking the caller could see it. A client
    # restricted to its own project could therefore pull a private image belonging
    # to a different project by referencing its fingerprint. Reuse now requires the
    # image to be public or the caller to hold "can_view" on it; otherwise it is
    # downloaded afresh to prove access and the reuse shortcut no longer leaks it.
    #
    # The source image must live in a non-default project: default-project images
    # are inherited by every project, so a restricted certificate legitimately holds
    # "can_view" on those and reusing them is not a disclosure.
    fp="$(hyperve image info testimage | awk '/^Fingerprint:/ {print $2}')"

    hyperve project create secreg-c6wx-src
    hyperve project create secreg-c6wx
    hyperve image copy testimage localhost: --target-project secreg-c6wx-src
    # Remove the default-project copy so the image exists only in the source
    # project, otherwise the inherited-images rule grants the restricted cert a
    # legitimate view and reuse is not a disclosure.
    hyperve image delete testimage
    secreg_trust_restricted secreg-c6wx secreg-c6wx

    # Sanity: the restricted certificate cannot see the image in the source project,
    # so a successful reuse below is a real cross-project disclosure.
    sane="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-c6wx.crt" --key "${HYPERVE_CONF}/secreg-c6wx.key" \
        "https://${HYPERVE_ADDR}/1.0/images/${fp}?project=secreg-c6wx-src")"
    if printf '%s' "${sane}" | grep -q '"status_code":200'; then
        echo "FAIL: the restricted certificate could already see the source image; setup is broken" >&2
        printf '  got: %s\n' "${sane}" >&2
        false
    fi

    # As the restricted certificate, try to pull the private image into its own
    # project by fingerprint. A secret is set so alias resolution is skipped and a
    # valid protocol is recorded, meaning only the can_view check stops the reuse.
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-c6wx.crt" --key "${HYPERVE_CONF}/secreg-c6wx.key" \
        -X POST --data '{"source":{"type":"image","mode":"pull","server":"https://'"${HYPERVE_ADDR}"'","protocol":"hyperve","secret":"secreg","fingerprint":"'"${fp}"'"}}' \
        "https://${HYPERVE_ADDR}/1.0/images?project=secreg-c6wx")"
    op="$(printf '%s' "${out}" | sed -n 's/.*"operation":"\([^"]*\)".*/\1/p')"
    if [ -n "${op}" ]; then
        curl -k -s --cert "${HYPERVE_CONF}/secreg-c6wx.crt" --key "${HYPERVE_CONF}/secreg-c6wx.key" \
            "https://${HYPERVE_ADDR}${op}/wait" >/dev/null
    fi

    if hyperve image info "${fp}" --project secreg-c6wx >/dev/null 2>&1; then
        echo "FAIL: a restricted client pulled a private cross-project image" >&2
        hyperve image delete "${fp}" --project secreg-c6wx 2>/dev/null || true
        false
    fi

    hyperve image delete "${fp}" --project secreg-c6wx-src
    hyperve project delete secreg-c6wx
    hyperve project delete secreg-c6wx-src
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-c6wx.crt")"
    rm -f "${HYPERVE_CONF}/secreg-c6wx.crt" "${HYPERVE_CONF}/secreg-c6wx.key"
}

test_security_regression_image_url_ssrf() {
    # shellcheck disable=SC2039,3043
    local port marker ready body out listener

    # GHSA-8gw4-p4wq-4hcv: imgPostURLInfo issued the preflight HEAD to the source
    # URL before enforcing the project's restricted.images.servers restriction, so a
    # user in such a project could still make the daemon send HEAD requests to
    # arbitrary hosts (blind SSRF). The restriction is now checked before the HEAD.
    port="$(local_tcp_port)"
    marker="${TEST_DIR}/secreg-8gw4-hit"
    ready="${TEST_DIR}/secreg-8gw4-ready"
    rm -f "${marker}" "${ready}"

    # One-shot listener: records a hit if the daemon connects, i.e. the HEAD was sent.
    python3 - "${port}" "${marker}" "${ready}" <<'EOF' &
import socket, sys
port, marker, ready = int(sys.argv[1]), sys.argv[2], sys.argv[3]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(1)
open(ready, "w").close()
s.settimeout(15)
try:
    conn, _ = s.accept()
    open(marker, "w").write("hit")
    conn.close()
except Exception:
    pass
finally:
    s.close()
EOF
    listener=$!

    # Wait until the listener is bound before triggering the request.
    # shellcheck disable=SC2039,3043
    local i
    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    hyperve project create secreg-8gw4 \
        -c restricted=true \
        -c restricted.images.servers=images.example.invalid

    # Import from a URL whose host is not in the allowed list.
    body='{"source":{"type":"url","url":"http://127.0.0.1:'"${port}"'/"}}'
    out="$(secreg_hyperve query --wait -X POST --data "${body}" "/1.0/images?project=secreg-8gw4" 2>&1 || true)"

    kill "${listener}" 2>/dev/null || true
    wait "${listener}" 2>/dev/null || true

    if [ -e "${marker}" ]; then
        echo "FAIL: a restricted project triggered a preflight HEAD to a disallowed server" >&2
        hyperve project delete secreg-8gw4 2>/dev/null || true
        rm -f "${marker}" "${ready}"
        false
    fi

    # Sanity: the import was rejected by the image-server restriction, so the absent
    # HEAD is that restriction and not some unrelated failure.
    if ! printf '%s\n' "${out}" | grep -qF "isn't allowed in this project"; then
        echo "FAIL: the URL import was not rejected by the image-server restriction" >&2
        printf '  got: %s\n' "${out}" >&2
        hyperve project delete secreg-8gw4 2>/dev/null || true
        rm -f "${marker}" "${ready}"
        false
    fi

    hyperve project delete secreg-8gw4
    rm -f "${marker}" "${ready}"
}

test_security_regression_image_url_hash() {
    # shellcheck disable=SC2039,3043
    local port ready server body out victim i

    # GHSA-f6m5-xw2g-xc4x: a url-source image import issues a preflight HEAD and
    # then downloads using the server-supplied HyperVE-Image-Hash as the on-disk file
    # name (protocol "direct", os.Create(<hash>.download)). A malicious image server
    # could therefore return a hash with path separators, causing the host to create
    # (truncating any existing file) and, on the inevitable hash mismatch, remove a
    # file outside the images directory. The hash is now validated as a hex
    # fingerprint before any filesystem use.
    port="$(local_tcp_port)"
    ready="${TEST_DIR}/secreg-f6m5-ready"
    # The traversal hash below resolves to this path once ".download" is appended.
    victim="/tmp/secreg-f6m5.download"
    rm -f "${ready}"
    echo "KEEP" > "${victim}"

    # Malicious image server: answers the preflight HEAD with a traversal hash and a
    # download URL, and serves a body for the subsequent GET.
    python3 - "${port}" "${ready}" <<'EOF' &
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port, ready = int(sys.argv[1]), sys.argv[2]


class H(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(200)
        self.send_header("HyperVE-Image-Hash", "../../../../../../../../tmp/secreg-f6m5")
        self.send_header("HyperVE-Image-URL", "http://127.0.0.1:%d/img" % port)
        self.end_headers()

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"secreg")

    def log_message(self, *a):
        pass


srv = HTTPServer(("127.0.0.1", port), H)
open(ready, "w").close()
srv.timeout = 20
srv.handle_request()
srv.handle_request()
EOF
    server=$!

    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    body='{"source":{"type":"url","url":"http://127.0.0.1:'"${port}"'/"}}'
    out="$(secreg_hyperve query --wait -X POST --data "${body}" /1.0/images 2>&1 || true)"

    kill "${server}" 2>/dev/null || true
    wait "${server}" 2>/dev/null || true

    if [ "$(cat "${victim}" 2>/dev/null)" != "KEEP" ]; then
        echo "FAIL: a malicious image hash truncated or removed a file outside the images directory (${victim})" >&2
        rm -f "${victim}" "${ready}"
        false
    fi

    if ! printf '%s\n' "${out}" | grep -qF "Invalid image fingerprint"; then
        echo "FAIL: a server-supplied traversal image hash was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        rm -f "${victim}" "${ready}"
        false
    fi

    rm -f "${victim}" "${ready}"
    secreg_assert_alive
}

test_security_regression_metadata_symlink() {
    # The instance directory is only directly accessible for file-based backends.
    if [ "$(storage_backend "${HYPERVE_DIR}")" != "dir" ]; then
        echo "==> SKIP: dir storage needed to reach the instance directory"
        export TEST_UNMET_REQUIREMENT="dir storage needed to reach the instance directory"
        return
    fi

    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local victim cdir out

    # GHSA-fmjx-5j3g-997p: the instance metadata API opened metadata.yaml by joining
    # it onto the instance path and followed a symlink there, so an image (or on-disk
    # tampering) whose metadata.yaml points at a host file could disclose and overwrite
    # that file as root. Metadata access is now confined with os.OpenRoot, which
    # refuses a symlink that escapes the instance directory.
    victim="/tmp/secreg-fmjx-secret"
    printf 'architecture: x86_64\nproperties:\n  secreg: SECREGFMJXLEAK\n' > "${victim}"

    hyperve init testimage secreg-fmjx
    cdir="${HYPERVE_DIR}/containers/secreg-fmjx"
    rm -f "${cdir}/metadata.yaml"
    ln -s "${victim}" "${cdir}/metadata.yaml"

    out="$(secreg_hyperve query /1.0/instances/secreg-fmjx/metadata 2>&1 || true)"
    if printf '%s\n' "${out}" | grep -qF "SECREGFMJXLEAK"; then
        echo "FAIL: the metadata API followed a symlink and disclosed a host file" >&2
        printf '  got: %s\n' "${out}" >&2
        hyperve delete secreg-fmjx --force 2>/dev/null || true
        rm -f "${victim}"
        false
    fi

    hyperve delete secreg-fmjx --force
    rm -f "${victim}"
    secreg_assert_alive
}

test_security_regression_backup_nil_container() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work d
    work="${HYPERVE_DIR}/secreg-x5r6"
    rm -rf "${work}"
    mkdir -p "${work}"

    # A clean, uncompressed instance backup used as the base to tamper with.
    hyperve init testimage secreg-x5r6-src
    hyperve export secreg-x5r6-src "${work}/base.tar" --instance-only --compression none
    hyperve delete -f secreg-x5r6-src

    # GHSA-x5r6-jr56-89pv: backup.GetInfo() trusts the inline backup/index.yaml, so a
    # backup can pass import preflight with a valid inline config while carrying a
    # legacy backup/container/backup.yaml that omits the container section. During
    # restore that legacy file is reparsed and UpdateInstanceConfig dereferenced the
    # nil Container, crashing the daemon. A missing container is now rejected.
    d="$(mktemp -d "${work}/XXXXXX")"
    tar xf "${work}/base.tar" -C "${d}"
    printf '{}\n' > "${d}/backup/container/backup.yaml"
    tar cf "${work}/x5r6.tar" -C "${d}" backup
    rm -rf "${d}"

    secreg_import_no_panic "${work}/x5r6.tar"
    secreg_assert_alive

    hyperve delete -f secreg-x5r6-src 2>/dev/null || true
    rm -rf "${work}"
}

test_security_regression_image_export_traversal() {
    # shellcheck disable=SC2039,3043
    local port work crt key ready target victim conf fp bin server i out

    # GHSA-9pqw-c7m4-xvg7: `hyperve image export` took the local filename for a
    # downloaded unified image from the server-controlled Content-Disposition header
    # and joined it with the target directory, so a malicious image server could
    # write the export outside the target through a "../"-laden filename. The name
    # is now basenamed before the join.
    port="$(local_tcp_port)"
    work="${TEST_DIR}/secreg-9pqw"
    rm -rf "${work}"
    mkdir -p "${work}"
    crt="${work}/server.crt"
    key="${work}/server.key"
    ready="${work}/ready"
    target="${work}/target"
    conf="${work}/conf"
    # Victim sits one level above the chosen target, on the same filesystem (so the
    # cross-dir rename the exploit performs succeeds; /tmp would be a separate mount).
    victim="${work}/secreg-9pqw-pwned"
    mkdir -p "${target}" "${conf}"
    rm -f "${victim}"

    # Cert needs an IP SAN: the client verifies the hostname even when pinning a
    # self-signed server certificate via --accept-certificate.
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -nodes \
        -keyout "${key}" -out "${crt}" -days 1 -subj "/CN=secreg-9pqw" \
        -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1

    # The body is served as the unified image; its sha256 is requested as the
    # fingerprint so the client's hash check passes and control reaches the rename.
    printf 'secreg-9pqw image body\n' > "${work}/body"
    fp="$(sha256sum "${work}/body" | awk '{print $1}')"

    # Malicious hyperve-protocol image server: public /1.0, alias lookups 404, and an
    # export response whose Content-Disposition filename escapes the target dir.
    python3 - "${port}" "${crt}" "${key}" "${work}/body" "${ready}" <<'EOF' &
import http.server, ssl, sys, json
port, crt, key, bodyfile, ready = sys.argv[1:6]
body = open(bodyfile, "rb").read()

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, ctype, data, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        p = self.path.split("?")[0]
        if p == "/1.0":
            meta = {"api_status": "stable", "api_version": "1.0", "auth": "untrusted",
                    "public": True, "auth_methods": ["tls"], "environment": {}}
            self._send(200, "application/json",
                       json.dumps({"type": "sync", "status": "Success",
                                   "status_code": 200, "metadata": meta}).encode())
        elif p.endswith("/export"):
            self._send(200, "application/octet-stream", body, {
                "X-HyperVE-Type": "hyperve",
                "Content-Disposition": 'inline; filename="../secreg-9pqw-pwned"',
            })
        else:
            self._send(404, "application/json",
                       b'{"type":"error","error":"not found","error_code":404}')

    do_HEAD = do_GET

httpd = http.server.HTTPServer(("127.0.0.1", int(port)), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(crt, key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
open(ready, "w").close()
httpd.serve_forever()
EOF
    server=$!

    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    # Raw binary with an isolated config so the malicious remote and its cert do
    # not touch the test daemon's trust store. --force-local is omitted so the
    # named remote is actually used.
    bin="$(unset -f hyperve hyperve_remote 2>/dev/null; command -v hyperve)"

    out="$(HYPERVE_CONF="${conf}" "${bin}" remote add secreg-9pqw "https://127.0.0.1:${port}" \
        --protocol hyperve --public --accept-certificate 2>&1)" || {
        echo "FAIL: could not add the malicious image remote" >&2
        printf '  got: %s\n' "${out}" >&2
        kill "${server}" 2>/dev/null || true
        wait "${server}" 2>/dev/null || true
        rm -rf "${work}"
        false
        return
    }

    out="$(HYPERVE_CONF="${conf}" "${bin}" image export "secreg-9pqw:${fp}" "${target}" 2>&1 || true)"

    kill "${server}" 2>/dev/null || true
    wait "${server}" 2>/dev/null || true

    # The vulnerable client writes the export to the traversal target; the fixed
    # client basenames it and keeps it inside the chosen directory.
    if [ -e "${victim}" ]; then
        echo "FAIL: image export escaped the target directory to ${victim}" >&2
        printf '  export output: %s\n' "${out}" >&2
        rm -f "${victim}"
        rm -rf "${work}"
        false
        return
    fi

    if [ ! -e "${target}/secreg-9pqw-pwned" ]; then
        echo "FAIL: the export did not complete (basenamed file missing), test inconclusive" >&2
        printf '  export output: %s\n' "${out}" >&2
        rm -rf "${work}"
        false
        return
    fi

    rm -f "${victim}"
    rm -rf "${work}"
}

test_security_regression_bridge_antispoof() {
    # shellcheck disable=SC2039,3043
    local net acl inst dev chain block macpos arppos i

    # GHSA-p7fw-vjjm-2rwp / CVE-2025-52890: a rule-ordering regression in the
    # nftables bridge filter placed the "ct established / arp accept / NDP accept"
    # rules ahead of the MAC anti-spoofing drops, so an instance could ARP/NDP spoof
    # another instance on the same bridge. The accept rules now come after the MAC
    # filter, so a frame with a spoofed source MAC is dropped first.
    if ! command -v nft >/dev/null 2>&1; then
        echo "==> SKIP: nft needed to inspect the bridge firewall"
        export TEST_UNMET_REQUIREMENT="nft needed to inspect the bridge firewall"
        return
    fi

    ensure_import_testimage

    net="secregbr0"
    acl="secregp7fw"
    inst="c-secreg-p7fw"
    dev="nspoof"
    chain="in.${inst}.${dev}"

    hyperve network create "${net}" ipv4.address=10.42.71.1/24 ipv4.nat=false ipv6.address=none
    hyperve network acl create "${acl}"
    hyperve network acl rule add "${acl}" ingress action=drop
    hyperve network acl rule add "${acl}" egress action=allow

    hyperve init testimage "${inst}"
    # A bridged NIC with both MAC filtering and an ACL: this renders both the MAC
    # anti-spoof drops and the ACL-gated arp/NDP accept rules in one chain.
    hyperve config device add "${inst}" "${dev}" nic \
        network="${net}" \
        security.mac_filtering=true \
        security.acls="${acl}"
    hyperve start "${inst}"

    # Wait for the bridge filter chain to be populated.
    block=""
    i=0
    while [ "${i}" -lt 50 ]; do
        block="$(nft -s list chain bridge hyperve "${chain}" 2>/dev/null || true)"
        if printf '%s\n' "${block}" | grep -q 'ether saddr != '; then
            break
        fi

        sleep 0.2
        i=$((i + 1))
    done

    if ! printf '%s\n' "${block}" | grep -q 'ether saddr != '; then
        echo "FAIL: MAC anti-spoof rule not found in chain ${chain}" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    if ! printf '%s\n' "${block}" | grep -q 'ether type arp accept'; then
        echo "FAIL: 'arp accept' rule not found in chain ${chain}" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    # The MAC anti-spoof drop must come before the blanket arp accept, otherwise a
    # spoofed-MAC ARP frame is accepted before it can be dropped.
    macpos="$(printf '%s\n' "${block}" | grep -n 'ether saddr != ' | head -1 | cut -d: -f1)"
    arppos="$(printf '%s\n' "${block}" | grep -n 'ether type arp accept' | head -1 | cut -d: -f1)"

    if [ "${arppos}" -lt "${macpos}" ]; then
        echo "FAIL: 'arp accept' (line ${arppos}) precedes the MAC anti-spoof drop (line ${macpos}); ARP spoofing is possible" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    hyperve delete -f "${inst}"
    hyperve network acl delete "${acl}"
    hyperve network delete "${net}"
}

test_security_regression_bridge_dhcp_order() {
    # shellcheck disable=SC2039,3043
    local net acl inst dev chain block macpos dhcppos i

    # GHSA-9q7c-qmhm-jv86 / CVE-2025-52889: a companion ordering regression in the
    # same nftables bridge filter placed the "basic connectivity" accepts (DHCPv4,
    # DNS, IPv6 RS/RA) ahead of the MAC/IP anti-spoof drops, so an instance could
    # send DHCP with a spoofed MAC and exhaust the pool. The DHCP accept now comes
    # after the MAC filter.
    if ! command -v nft >/dev/null 2>&1; then
        echo "==> SKIP: nft needed to inspect the bridge firewall"
        export TEST_UNMET_REQUIREMENT="nft needed to inspect the bridge firewall"
        return
    fi

    ensure_import_testimage

    net="secregbr1"
    acl="secreg9q7c"
    inst="c-secreg-9q7c"
    dev="nspoof"
    chain="in.${inst}.${dev}"

    hyperve network create "${net}" ipv4.address=10.42.72.1/24 ipv4.nat=false ipv6.address=none
    hyperve network acl create "${acl}"
    hyperve network acl rule add "${acl}" ingress action=drop
    hyperve network acl rule add "${acl}" egress action=allow

    hyperve init testimage "${inst}"
    hyperve config device add "${inst}" "${dev}" nic \
        network="${net}" \
        security.mac_filtering=true \
        security.acls="${acl}"
    hyperve start "${inst}"

    block=""
    i=0
    while [ "${i}" -lt 50 ]; do
        block="$(nft -s list chain bridge hyperve "${chain}" 2>/dev/null || true)"
        if printf '%s\n' "${block}" | grep -q 'ether saddr != '; then
            break
        fi

        sleep 0.2
        i=$((i + 1))
    done

    if ! printf '%s\n' "${block}" | grep -q 'ether saddr != '; then
        echo "FAIL: MAC anti-spoof rule not found in chain ${chain}" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    if ! printf '%s\n' "${block}" | grep -q 'udp dport 67 accept'; then
        echo "FAIL: DHCPv4 accept rule not found in chain ${chain}" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    # The MAC anti-spoof drop must come before the DHCP accept, otherwise a
    # spoofed-MAC DHCP request is accepted before it can be dropped.
    macpos="$(printf '%s\n' "${block}" | grep -n 'ether saddr != ' | head -1 | cut -d: -f1)"
    dhcppos="$(printf '%s\n' "${block}" | grep -n 'udp dport 67 accept' | head -1 | cut -d: -f1)"

    if [ "${dhcppos}" -lt "${macpos}" ]; then
        echo "FAIL: DHCP accept (line ${dhcppos}) precedes the MAC anti-spoof drop (line ${macpos}); DHCP spoofing is possible" >&2
        printf '  chain: %s\n' "${block}" >&2
        hyperve delete -f "${inst}" 2>/dev/null || true
        hyperve network acl delete "${acl}" 2>/dev/null || true
        hyperve network delete "${net}" 2>/dev/null || true
        false
        return
    fi

    hyperve delete -f "${inst}"
    hyperve network acl delete "${acl}"
    hyperve network delete "${net}"
}

test_security_regression_webui_token() {
    # shellcheck disable=SC2039,3043
    local uidir out bin url port token webpid code goodcode i

    # GHSA-453r-g2pg-cxxq / CVE-2026-33898: the local web server started by
    # `hyperve webui` validated the auth_token only when it arrived in a cookie; a
    # token supplied in the URL query was persisted as a cookie and accepted without
    # being compared to the expected value. A local or remote attacker who reached
    # the random localhost port therefore gained full access. The URL token is now
    # validated too (and an Origin check was added).
    uidir="${TEST_DIR}/secreg-ui"
    out="${TEST_DIR}/secreg-webui.out"
    mkdir -p "${uidir}"
    echo '<html>secreg-ui</html>' > "${uidir}/index.html"
    rm -f "${out}"

    # webui refuses to start unless the daemon serves /ui/, which requires HYPERVE_UI
    # set when the daemon starts, so restart the daemon with it exported.
    export HYPERVE_UI="${uidir}"
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    bin="$(unset -f hyperve hyperve_remote 2>/dev/null; command -v hyperve)"

    # webui blocks serving, so run it in the background and read its announced URL.
    "${bin}" webui > "${out}" 2>&1 &
    webpid=$!

    url=""
    i=0
    while [ "${i}" -lt 50 ]; do
        url="$(grep -o 'http://127.0.0.1:[0-9]*/ui?auth_token=[0-9a-f-]*' "${out}" 2>/dev/null | head -1 || true)"
        if [ -n "${url}" ]; then
            break
        fi

        sleep 0.2
        i=$((i + 1))
    done

    port="$(printf '%s' "${url}" | sed -n 's|http://127.0.0.1:\([0-9]*\)/.*|\1|p')"
    token="$(printf '%s' "${url}" | sed -n 's|.*auth_token=\(.*\)|\1|p')"

    goodcode=""
    code=""
    if [ -n "${port}" ] && [ -n "${token}" ]; then
        # The genuine token must be accepted (sanity, so a bogus rejection is real).
        goodcode="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/1.0?auth_token=${token}" || true)"

        # A bogus token in the URL must be rejected.
        code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/1.0?auth_token=00000000-0000-0000-0000-000000000000" || true)"
    fi

    kill "${webpid}" 2>/dev/null || true
    wait "${webpid}" 2>/dev/null || true

    # Restore the daemon to its normal (no-UI) state for later tests.
    unset HYPERVE_UI
    shutdown_hyperve "${HYPERVE_DIR}"
    respawn_hyperve "${HYPERVE_DIR}" true

    if [ -z "${url}" ]; then
        echo "FAIL: hyperve webui did not announce a web server URL" >&2
        cat "${out}" >&2 2>/dev/null || true
        rm -f "${out}"
        false
        return
    fi

    if [ "${goodcode}" = "401" ] || [ -z "${goodcode}" ]; then
        echo "FAIL: the genuine auth_token was rejected (code '${goodcode}'); test inconclusive" >&2
        rm -f "${out}"
        false
        return
    fi

    if [ "${code}" != "401" ]; then
        echo "FAIL: a bogus auth_token in the URL was accepted (HTTP '${code}'); webui authentication bypass" >&2
        rm -f "${out}"
        false
        return
    fi

    rm -f "${out}"
}

test_security_regression_simplestreams_fingerprint() {
    # shellcheck disable=SC2039,3043
    local work srv build crt key ready conf port bin real fake out server i

    # GHSA-p8mm-23gg-jc9r / CVE-2026-33542: the simplestreams client verified each
    # downloaded file against the per-file sha256 from the (server-controlled) index
    # but never checked that the combined image hash matched the requested
    # fingerprint, so a malicious server could serve content that did not correspond
    # to the fingerprint the user asked for. The full image hash is now validated.
    if ! command -v hyperve-simplestreams >/dev/null 2>&1; then
        echo "==> SKIP: hyperve-simplestreams needed to build the catalog"
        export TEST_UNMET_REQUIREMENT="hyperve-simplestreams needed to build the catalog"
        return
    fi

    work="${TEST_DIR}/secreg-p8mm"
    srv="${work}/srv"
    build="${work}/build"
    conf="${work}/conf"
    crt="${work}/s.crt"
    key="${work}/s.key"
    ready="${work}/ready"
    rm -rf "${work}"
    mkdir -p "${srv}" "${build}" "${conf}/servercerts" "${work}/out"

    # Build a minimal but valid simplestreams catalog (no daemon needed).
    cat > "${build}/metadata.yaml" <<YAML
architecture: x86_64
creation_date: 1700000000
properties:
  description: secreg p8mm
  os: secreg
  release: test
  variant: default
  architecture: x86_64
YAML
    tar cJf "${build}/meta.tar.xz" -C "${build}" metadata.yaml
    mkdir -p "${build}/rootfs-dir"
    echo secreg-p8mm > "${build}/rootfs-dir/file"
    tar cJf "${build}/rootfs.tar.xz" -C "${build}/rootfs-dir" .

    ( cd "${srv}" && hyperve-simplestreams add "${build}/meta.tar.xz" "${build}/rootfs.tar.xz" >/dev/null 2>&1 )

    # The advertised combined fingerprint; tamper it so it no longer matches the
    # actual hash of the served files, leaving per-file hashes (and paths) intact.
    real="$(grep -oE 'combined_rootxz_sha256":"[0-9a-f]{64}' "${srv}/streams/v1/images.json" | head -1 | grep -oE '[0-9a-f]{64}')"
    fake="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    if [ -z "${real}" ]; then
        echo "FAIL: could not read the catalog's combined fingerprint" >&2
        rm -rf "${work}"
        false
        return
    fi

    python3 - "${srv}/streams/v1/images.json" "${real}" "${fake}" <<'EOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
old = '"combined_rootxz_sha256":"' + sys.argv[2] + '"'
new = '"combined_rootxz_sha256":"' + sys.argv[3] + '"'
s = p.read_text()
p.write_text(s.replace(old, new, 1))
EOF

    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -nodes \
        -keyout "${key}" -out "${crt}" -days 1 -subj "/CN=secreg-p8mm" \
        -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1

    port="$(local_tcp_port)"

    # Static server answering both plaintext HTTP and TLS on one port: the index is
    # fetched over HTTPS, the image files over HTTP (the client tries HTTP first).
    python3 - "${srv}" "${port}" "${crt}" "${key}" "${ready}" <<'EOF' &
import socket, ssl, sys, http.server, socketserver, functools
root, port, crt, key, ready = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(crt, key)

class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

Handler = functools.partial(H, directory=root)

class Dual(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def get_request(self):
        sock, addr = self.socket.accept()
        try:
            peek = sock.recv(1, socket.MSG_PEEK)
        except Exception:
            peek = b''
        if peek == b'\x16':
            sock = ctx.wrap_socket(sock, server_side=True)
        return sock, addr

    def handle_error(self, request, client_address):
        pass

srv = Dual(("127.0.0.1", port), Handler)
open(ready, "w").close()
srv.serve_forever()
EOF
    server=$!

    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    bin="$(unset -f hyperve hyperve_remote 2>/dev/null; command -v hyperve)"
    HYPERVE_CONF="${conf}" "${bin}" remote add secreg-p8mm "https://127.0.0.1:${port}" \
        --protocol simplestreams --accept-certificate >/dev/null 2>&1
    # Pin the self-signed cert (remote add does not do this for simplestreams).
    cp "${crt}" "${conf}/servercerts/secreg-p8mm.crt"

    out="$(HYPERVE_CONF="${conf}" "${bin}" image export "secreg-p8mm:${fake}" "${work}/out/" 2>&1 || true)"

    kill "${server}" 2>/dev/null || true
    wait "${server}" 2>/dev/null || true

    if ! printf '%s\n' "${out}" | grep -qF "Image fingerprint doesn't match"; then
        echo "FAIL: a simplestreams image whose content didn't match the requested fingerprint was accepted" >&2
        printf '  export output: %s\n' "${out}" >&2
        rm -rf "${work}"
        false
        return
    fi

    rm -rf "${work}"
}

test_security_regression_ovn_tls_ca() {
    # GHSA-c839-4qxr-j4x3 / CVE-2026-40243: the OVN database TLS clients disabled
    # Go's server verification and used a custom verifier that built its trust
    # roots from the certificates the peer presented, so any peer certificate was
    # accepted. The fix anchors trust in the configured CA. Exercised on the
    # northbound client via a rogue server whose cert is signed by a foreign CA.

    # Needs OVS: the daemon reads the southbound address from external_ids before
    # connecting to the northbound DB, so without it setupOVN never reaches the
    # TLS code.
    if ! command -v ovs-vsctl >/dev/null 2>&1 || ! ovs-vsctl show >/dev/null 2>&1; then
        echo "==> SKIP: Open vSwitch needed to reach the OVN client"
        export TEST_UNMET_REQUIREMENT="Open vSwitch needed to reach the OVN client"
        return
    fi

    # shellcheck disable=SC2039,3043
    local sock work port out ready server set_remote i

    sock="${HYPERVE_DIR}/unix.socket"

    # A southbound remote must be set for setupOVN to proceed; set a dummy one if
    # the host has none, and remove it again afterwards.
    set_remote=0
    if [ -z "$(ovs-vsctl --if-exists get open_vswitch . external_ids:ovn-remote 2>/dev/null | tr -d '"')" ]; then
        ovs-vsctl set open_vswitch . external_ids:ovn-remote="ssl:127.0.0.1:16642"
        set_remote=1
    fi

    work="$(mktemp -d -p "${TEST_DIR}" XXX)"
    (
        cd "${work}" || exit 1
        # Configured (trusted) CA and the client certificate it signs.
        openssl req -x509 -newkey rsa:2048 -nodes -keyout goodca.key -out goodca.crt -days 3650 -subj "/CN=secreg-good-ca" >/dev/null 2>&1
        openssl req -newkey rsa:2048 -nodes -keyout client.key -out client.csr -subj "/CN=secreg-client" >/dev/null 2>&1
        openssl x509 -req -in client.csr -CA goodca.crt -CAkey goodca.key -CAcreateserial -out client.crt -days 3650 >/dev/null 2>&1
        # A foreign CA and the rogue server certificate it signs.
        openssl req -x509 -newkey rsa:2048 -nodes -keyout attackerca.key -out attackerca.crt -days 3650 -subj "/CN=secreg-attacker-ca" >/dev/null 2>&1
        openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=secreg-rogue-nb" >/dev/null 2>&1
        openssl x509 -req -in server.csr -CA attackerca.crt -CAkey attackerca.key -CAcreateserial -out server.crt -days 3650 >/dev/null 2>&1
        # The rogue server offers its foreign CA alongside the leaf, which the
        # broken verifier would have trusted as a root.
        cat server.crt attackerca.crt > serverchain.pem
    )

    port="$(local_tcp_port)"
    ready="${work}/ready"
    python3 - "${port}" "${work}/serverchain.pem" "${work}/server.key" "${ready}" <<'EOF' &
import socket, ssl, sys, threading
port, chain, key, ready = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(chain, key)
ctx.verify_mode = ssl.CERT_NONE
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", port))
srv.listen(5)
open(ready, "w").close()

def handle(c):
    try:
        ss = ctx.wrap_socket(c, server_side=True)
        ss.recv(4096)
    except Exception:
        pass
    finally:
        try:
            c.close()
        except Exception:
            pass

while True:
    try:
        conn, _ = srv.accept()
    except Exception:
        break
    threading.Thread(target=handle, args=(conn,), daemon=True).start()
EOF
    server=$!

    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    # Point the northbound client at the rogue server with the trusted CA
    # configured; setting the keys triggers an immediate connection attempt.
    out="$(curl -k -s --unix-socket "${sock}" -X PATCH \
        --data-binary "$(jq -n --arg nb "ssl:127.0.0.1:${port}" --arg ca "$(cat "${work}/goodca.crt")" --arg cc "$(cat "${work}/client.crt")" --arg ck "$(cat "${work}/client.key")" '{config:{"network.ovn.northbound_connection":$nb,"network.ovn.ca_cert":$ca,"network.ovn.client_cert":$cc,"network.ovn.client_key":$ck}}')" \
        hyperve/1.0 2>&1)"

    kill "${server}" 2>/dev/null || true
    wait "${server}" 2>/dev/null || true

    # Clear any config that might have been stored.
    curl -k -s --unix-socket "${sock}" -X PATCH \
        -d '{"config":{"network.ovn.northbound_connection":"","network.ovn.ca_cert":"","network.ovn.client_cert":"","network.ovn.client_key":""}}' \
        hyperve/1.0 >/dev/null 2>&1 || true

    if [ "${set_remote}" = 1 ]; then
        ovs-vsctl remove open_vswitch . external_ids ovn-remote >/dev/null 2>&1 || true
    fi
    rm -rf "${work}"

    if ! printf '%s\n' "${out}" | grep -qi "certificate signed by unknown authority"; then
        echo "FAIL: OVN northbound client accepted a server certificate not signed by the configured CA" >&2
        printf '  patch response: %s\n' "${out}" >&2
        false
        return
    fi

    secreg_assert_alive
}

test_security_regression_cluster_migration_override() {
    # GHSA-qw5c-v953-38gw / CVE-2026-62940: the cross-member migration handler
    # applied user-supplied config, device and profile overrides without any
    # project restriction check, so a restricted project could set keys such as
    # security.privileged while moving an instance between cluster members. The
    # fix re-checks the overridden config against the project's restrictions.

    # Needs the clustering network infrastructure (bridge + netns).
    if ! command -v iptables >/dev/null 2>&1; then
        echo "==> SKIP: iptables needed for the clustering bridge"
        export TEST_UNMET_REQUIREMENT="iptables needed for the clustering bridge"
        return
    fi

    # shellcheck disable=SC2039,3043
    local HYPERVE_DIR HYPERVE_ONE_DIR HYPERVE_TWO_DIR ns1 ns2 prefix bridge cert out rc priv d

    setup_clustering_bridge
    prefix="inc$$"
    bridge="${prefix}"

    setup_clustering_netns 1
    HYPERVE_ONE_DIR="$(mktemp -d -p "${TEST_DIR}" XXX)"
    chmod +x "${HYPERVE_ONE_DIR}"
    ns1="${prefix}1"
    spawn_hyperve_and_bootstrap_cluster "${ns1}" "${bridge}" "${HYPERVE_ONE_DIR}"

    cert="$(sed ':a;N;$!ba;s/\n/\n\n/g' "${HYPERVE_ONE_DIR}/cluster.crt")"

    setup_clustering_netns 2
    HYPERVE_TWO_DIR="$(mktemp -d -p "${TEST_DIR}" XXX)"
    chmod +x "${HYPERVE_TWO_DIR}"
    ns2="${prefix}2"
    spawn_hyperve_and_join_cluster "${ns2}" "${bridge}" "${cert}" 2 1 "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" ensure_import_testimage

    # A restricted project that forbids privileged containers; cluster targeting is
    # allowed so the move isn't blocked for an unrelated reason.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create secreg-qw5c \
        -c restricted=true \
        -c restricted.cluster.target=allow \
        -c features.images=false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve profile device add default root disk pool=data path=/ --project secreg-qw5c

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage secreg-qw5c-c1 --project secreg-qw5c --target node1

    # Try to gain privilege via a config override on a cross-member move.
    out="$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve move secreg-qw5c-c1 --project secreg-qw5c --target node2 --config security.privileged=true 2>&1)" && rc=0 || rc=1

    # Record the resulting privilege level before tearing the cluster down.
    priv="$(HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve config get secreg-qw5c-c1 security.privileged --project secreg-qw5c 2>/dev/null || true)"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f secreg-qw5c-c1 --project secreg-qw5c 2>/dev/null || true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve profile device remove default root --project secreg-qw5c 2>/dev/null || true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete secreg-qw5c 2>/dev/null || true

    # Hard-kill both members and drop them from cleanup tracking. Graceful
    # teardown of a quorum-less two-node cluster is far too slow, and the final
    # wipe of TEST_DIR removes the leftover directories.
    for d in "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}"; do
        if [ -e "${d}/hyperve.pid" ]; then
            kill -9 "$(cat "${d}/hyperve.pid")" 2>/dev/null || true
        fi
        find "${d}" -name shmounts -exec umount -l {} \; 2>/dev/null || true
        find "${d}" -name dev_hyperve -exec umount -l {} \; 2>/dev/null || true
        sed "\\|^${d}|d" -i "${TEST_DIR}/daemons" 2>/dev/null || true
    done
    teardown_clustering_netns || true
    teardown_clustering_bridge || true

    if [ "${rc}" = 0 ] || [ "${priv}" = "true" ]; then
        echo "FAIL: cross-member migration applied a privileged override in a restricted project" >&2
        printf '  move rc=%s priv=%s output: %s\n' "${rc}" "${priv}" "${out}" >&2
        false
        return
    fi

    if ! printf '%s\n' "${out}" | grep -qiE "privileged|forbidden|restricted"; then
        echo "FAIL: cross-member migration override was rejected but not for a restriction reason" >&2
        printf '  move output: %s\n' "${out}" >&2
        false
        return
    fi
}

test_security_regression_cluster_refresh_pull() {
    # GHSA-443p-7392-h4v2 / CVE-2026-115370: on a clustered server a migration
    # request with refresh set for an existing instance short-circuits straight
    # into the migration sink, skipping the AllowInstanceCreation check that
    # forbids pull mode migration in restricted projects. A restricted project
    # could thus make the server open an outbound connection to an arbitrary URL.
    # The pull mode restriction is now checked at the start of that short-circuit.

    # Needs the clustering network infrastructure (bridge + netns).
    if ! command -v iptables >/dev/null 2>&1; then
        echo "==> SKIP: iptables needed for the clustering bridge"
        export TEST_UNMET_REQUIREMENT="iptables needed for the clustering bridge"
        return
    fi

    # shellcheck disable=SC2039,3043
    local HYPERVE_DIR HYPERVE_ONE_DIR HYPERVE_TWO_DIR ns1 ns2 prefix bridge cert out d sock

    setup_clustering_bridge
    prefix="inc$$"
    bridge="${prefix}"

    setup_clustering_netns 1
    HYPERVE_ONE_DIR="$(mktemp -d -p "${TEST_DIR}" XXX)"
    chmod +x "${HYPERVE_ONE_DIR}"
    ns1="${prefix}1"
    spawn_hyperve_and_bootstrap_cluster "${ns1}" "${bridge}" "${HYPERVE_ONE_DIR}"

    cert="$(sed ':a;N;$!ba;s/\n/\n\n/g' "${HYPERVE_ONE_DIR}/cluster.crt")"

    setup_clustering_netns 2
    HYPERVE_TWO_DIR="$(mktemp -d -p "${TEST_DIR}" XXX)"
    chmod +x "${HYPERVE_TWO_DIR}"
    ns2="${prefix}2"
    spawn_hyperve_and_join_cluster "${ns2}" "${bridge}" "${cert}" 2 1 "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" ensure_import_testimage

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project create secreg-443p \
        -c restricted=true \
        -c features.images=false
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve profile device add default root disk pool=data path=/ --project secreg-443p

    # An existing instance so the refresh short-circuit is taken.
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve init testimage secreg-443p-c1 --project secreg-443p --target node1

    # A pull mode migration refresh. The dead peer URL fails fast if the check is
    # skipped, so the restriction rejection is the only "pull mode" signal.
    sock="${HYPERVE_ONE_DIR}/unix.socket"
    out="$(curl -k -s --unix-socket "${sock}" -X POST \
        -d '{"name":"secreg-443p-c1","source":{"type":"migration","mode":"pull","refresh":true,"operation":"https://127.0.0.1:1/1.0/operations/00000000-0000-0000-0000-000000000000/websocket","secrets":{"control":"secreg"}}}' \
        "hyperve/1.0/instances?project=secreg-443p" 2>&1)"

    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve delete -f secreg-443p-c1 --project secreg-443p 2>/dev/null || true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve profile device remove default root --project secreg-443p 2>/dev/null || true
    HYPERVE_DIR="${HYPERVE_ONE_DIR}" hyperve project delete secreg-443p 2>/dev/null || true

    for d in "${HYPERVE_TWO_DIR}" "${HYPERVE_ONE_DIR}"; do
        if [ -e "${d}/hyperve.pid" ]; then
            kill -9 "$(cat "${d}/hyperve.pid")" 2>/dev/null || true
        fi
        find "${d}" -name shmounts -exec umount -l {} \; 2>/dev/null || true
        find "${d}" -name dev_hyperve -exec umount -l {} \; 2>/dev/null || true
        sed "\\|^${d}|d" -i "${TEST_DIR}/daemons" 2>/dev/null || true
    done
    teardown_clustering_netns || true
    teardown_clustering_bridge || true

    if ! printf '%s\n' "${out}" | grep -qF "Restricted projects aren't allowed to use pull mode migration"; then
        echo "FAIL: clustered refresh allowed pull mode migration in a restricted project" >&2
        printf '  response: %s\n' "${out}" >&2
        false
        return
    fi
}

# secreg_cert_get NAME PATH
# Prints the body of an authenticated GET with the NAME certificate.
secreg_cert_get() {
    curl -k -s --cert "${HYPERVE_CONF}/${1}.crt" --key "${HYPERVE_CONF}/${1}.key" "https://${HYPERVE_ADDR}${2}"
}

test_security_regression_cert_metadata() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fpA out desc cert poolName fpImg op

    ensure_import_testimage
    # A project inheriting profiles, zones, images and volumes from default, one that does not.
    hyperve project create secreg-cmi -c features.profiles=false -c features.networks.zones=false -c features.images=false -c features.storage.volumes=false
    hyperve project create secreg-cmf -c features.profiles=true -c features.networks.zones=true -c features.images=true -c features.storage.volumes=true
    hyperve profile create secreg-cmprof
    hyperve profile set secreg-cmprof user.secreg-marker=default-profile
    hyperve network zone create secreg-cm.example.net
    poolName=$(hyperve profile device get default root pool)
    hyperve storage volume create "${poolName}" secreg-cmvol
    fpImg="$(hyperve image info testimage | awk '/^Fingerprint:/ {print $2}')"

    # A: owner certificate, confined to the inheriting project.
    secreg_trust_restricted secreg-cma secreg-cmi
    # B: confined to the non-inheriting project.
    secreg_trust_restricted secreg-cmb secreg-cmf
    # N: restricted certificate with no project at all.
    gen_cert_and_key "${HYPERVE_CONF}/secreg-cmn.key" "${HYPERVE_CONF}/secreg-cmn.crt" "secreg-cmn.local"
    hyperve config trust add-certificate "${HYPERVE_CONF}/secreg-cmn.crt" --restricted

    fpA="$(cert_fingerprint "${HYPERVE_CONF}/secreg-cma.crt")"
    curl -k -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X PATCH -d '{"description":"owner-label"}' "hyperve/1.0/certificates/${fpA}" > /dev/null

    # GHSA-7643-2vqq-56p3: the ownership check on a non-admin certificate update
    # only ran when the certificate material changed, so any trusted client could
    # rewrite another trust entry's description from its fingerprint.
    secreg_cert_forbidden secreg-cmb "/1.0/certificates/${fpA}" -X PATCH -d '{"description":"changed-by-b"}'
    secreg_cert_forbidden secreg-cmn "/1.0/certificates/${fpA}" -X PATCH -d '{"description":"changed-by-n"}'
    desc="$(curl -k -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/certificates/${fpA}" | jq -r '.metadata.description')"
    if [ "${desc}" != "owner-label" ]; then
        echo "FAIL: another certificate changed the trust entry description to ${desc}" >&2
        false
    fi

    # The holder may still update its own description.
    secreg_cert_allowed secreg-cma "/1.0/certificates/${fpA}" -X PATCH -d '{"description":"changed-by-a"}'
    desc="$(curl -k -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/certificates/${fpA}" | jq -r '.metadata.description')"
    if [ "${desc}" != "changed-by-a" ]; then
        echo "FAIL: the certificate holder could not update its own description (got ${desc})" >&2
        false
    fi

    # GHSA-3c9p-936j-gv99 (residual of GHSA-8r3h-vc36-6xpx): all-projects listings
    # admitted every default project profile and zone to restricted certificates
    # whether or not one of their projects inherits them.
    for cert in secreg-cmn secreg-cmb; do
        out="$(secreg_cert_get "${cert}" "/1.0/profiles?all-projects=true&recursion=1")"
        if printf '%s\n' "${out}" | grep -q 'secreg-cmprof\|default-profile'; then
            echo "FAIL: ${cert} listed the default project profile through all-projects" >&2
            printf '  got: %s\n' "${out}" >&2
            false
        fi

        out="$(secreg_cert_get "${cert}" "/1.0/network-zones?all-projects=true&recursion=1")"
        if printf '%s\n' "${out}" | grep -q 'secreg-cm.example.net'; then
            echo "FAIL: ${cert} listed the default project network zone through all-projects" >&2
            printf '  got: %s\n' "${out}" >&2
            false
        fi
    done

    # A certificate whose project inherits them still gets the default objects.
    out="$(secreg_cert_get secreg-cma "/1.0/profiles?all-projects=true&recursion=1")"
    if ! printf '%s\n' "${out}" | grep -q 'default-profile'; then
        echo "FAIL: the inheriting project lost its default profiles through all-projects" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    out="$(secreg_cert_get secreg-cma "/1.0/network-zones?all-projects=true&recursion=1")"
    if ! printf '%s\n' "${out}" | grep -q 'secreg-cm.example.net'; then
        echo "FAIL: the inheriting project lost its default network zones through all-projects" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # The single-object check had the same gap: a default project volume or image
    # was viewable through any trusted project, including one with its own volumes
    # and images, which let a restricted client copy the default volume or reuse
    # the private default image by fingerprint.
    secreg_cert_forbidden secreg-cmb "/1.0/storage-pools/${poolName}/volumes/custom?project=secreg-cmf" \
        -X POST -d '{"name":"secreg-cmcopy","source":{"type":"copy","name":"secreg-cmvol","pool":"'"${poolName}"'","project":"default"}}'
    if hyperve storage volume show "${poolName}" secreg-cmcopy --project secreg-cmf >/dev/null 2>&1; then
        echo "FAIL: a restricted client copied a default project volume into a project not inheriting volumes" >&2
        false
    fi

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-cmb.crt" --key "${HYPERVE_CONF}/secreg-cmb.key" \
        -X POST --data '{"source":{"type":"image","mode":"pull","server":"https://'"${HYPERVE_ADDR}"'","protocol":"hyperve","secret":"secreg","fingerprint":"'"${fpImg}"'"}}' \
        "https://${HYPERVE_ADDR}/1.0/images?project=secreg-cmf")"
    op="$(printf '%s' "${out}" | sed -n 's/.*"operation":"\([^"]*\)".*/\1/p')"
    if [ -n "${op}" ]; then
        curl -k -s --cert "${HYPERVE_CONF}/secreg-cmb.crt" --key "${HYPERVE_CONF}/secreg-cmb.key" "https://${HYPERVE_ADDR}${op}/wait" >/dev/null
    fi

    if hyperve image info "${fpImg}" --project secreg-cmf >/dev/null 2>&1; then
        echo "FAIL: a restricted client reused the private default project image in a project not inheriting images" >&2
        hyperve image delete "${fpImg}" --project secreg-cmf 2>/dev/null || true
        false
    fi

    # The pool's used_by list follows the same rule.
    out="$(secreg_cert_get secreg-cmb "/1.0/storage-pools/${poolName}?project=secreg-cmf")"
    if printf '%s\n' "${out}" | grep -q 'secreg-cmvol'; then
        echo "FAIL: the pool used_by list exposed a default project volume to a non-inheriting project" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    out="$(secreg_cert_get secreg-cma "/1.0/storage-pools/${poolName}?project=secreg-cmi")"
    if ! printf '%s\n' "${out}" | grep -q 'secreg-cmvol'; then
        echo "FAIL: the pool used_by list lost the inherited default project volume" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    for cert in secreg-cma secreg-cmb secreg-cmn; do
        hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/${cert}.crt")"
        rm -f "${HYPERVE_CONF}/${cert}.crt" "${HYPERVE_CONF}/${cert}.key"
    done
    hyperve storage volume delete "${poolName}" secreg-cmvol
    hyperve network zone delete secreg-cm.example.net
    hyperve profile delete secreg-cmprof
    hyperve project delete secreg-cmf
    hyperve project delete secreg-cmi
    secreg_assert_alive
}

test_security_regression_backup_dependent_volume() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName work out

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-bdv"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA-hm9p-jjr8-3jp8: an instance backup import created the dependent custom
    # volumes listed in its index in the effective storage project without checking
    # the caller may create volumes there. A client restricted to a project that
    # takes its volumes from default could thus create a volume in default, with
    # the backup's configuration, while a direct volume creation was refused.
    hyperve init testimage secreg-bdv
    hyperve storage volume create "${poolName}" secreg-bdvvol
    hyperve config device add secreg-bdv data disk pool="${poolName}" source=secreg-bdvvol path=/data dependent=true
    hyperve export secreg-bdv "${work}/backup.tar.gz"
    hyperve delete secreg-bdv
    hyperve storage volume delete "${poolName}" secreg-bdvvol 2>/dev/null || true

    # Not a restricted project, those can't use dependent disks on another project's volumes at all.
    hyperve project create secreg-bdvr -c features.storage.volumes=false -c features.images=false
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-bdvr
    secreg_trust_restricted secreg-bdv secreg-bdvr

    secreg_cert_forbidden secreg-bdv "/1.0/storage-pools/${poolName}/volumes/custom?project=secreg-bdvr" \
        -X POST -d '{"name":"secreg-bdvdirect","type":"custom"}'
    secreg_cert_forbidden secreg-bdv "/1.0/instances?project=secreg-bdvr" \
        -X POST -H "Content-Type: application/octet-stream" -H "X-HyperVE-name: secreg-bdvimp" --data-binary "@${work}/backup.tar.gz"
    if hyperve storage volume show "${poolName}" secreg-bdvvol >/dev/null 2>&1; then
        echo "FAIL: a restricted client created a dependent volume in the default project through a backup import" >&2
        false
    fi

    if hyperve info secreg-bdvimp --project secreg-bdvr >/dev/null 2>&1; then
        echo "FAIL: the refused backup import still created the instance" >&2
        false
    fi

    # An administrator importing into the same project still gets the volume.
    out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X POST -H "Content-Type: application/octet-stream" -H "X-HyperVE-name: secreg-bdvimp" \
        --data-binary "@${work}/backup.tar.gz" "hyperve/1.0/instances?project=secreg-bdvr")"
    curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/$(printf '%s\n' "${out}" | jq -r '.metadata.id')/wait" >/dev/null
    if ! hyperve storage volume show "${poolName}" secreg-bdvvol >/dev/null 2>&1; then
        echo "FAIL: the administrator backup import did not create the dependent volume" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve delete secreg-bdvimp --project secreg-bdvr
    hyperve storage volume delete "${poolName}" secreg-bdvvol 2>/dev/null || true
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-bdv.crt")"
    rm -f "${HYPERVE_CONF}/secreg-bdv.crt" "${HYPERVE_CONF}/secreg-bdv.key"
    hyperve project delete secreg-bdvr
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_live_migration_secret() {
    # shellcheck disable=SC2039,3043
    local HYPERVE_LIVE_DIR stub sock create getop opid

    # GHSA-j5qp-xv8h-whfp (residual of GHSA-h2j8-4crh-vhfc): the strip list for
    # websocket operation renders covered the control, filesystem and exec secrets
    # but not the live migration state channel ("criu"), so event and operation
    # viewers still received that secret. A stub criu on the daemon's PATH is
    # enough for a container live migration source to be set up.
    stub="${TEST_DIR}/secreg-criu"
    mkdir -p "${stub}"
    printf '#!/bin/sh\nexit 1\n' > "${stub}/criu"
    chmod +x "${stub}/criu"

    HYPERVE_LIVE_DIR=$(mktemp -d -p "${TEST_DIR}" XXX)
    chmod +x "${HYPERVE_LIVE_DIR}"
    PATH="${stub}:${PATH}" spawn_hyperve "${HYPERVE_LIVE_DIR}" true
    sock="${HYPERVE_LIVE_DIR}/unix.socket"

    (
        set -e
        # shellcheck disable=SC2030
        HYPERVE_DIR="${HYPERVE_LIVE_DIR}"
        ensure_import_testimage
        hyperve launch testimage secreg-live
    )

    create="$(curl -s --unix-socket "${sock}" -X POST -d '{"migration":true,"live":true}' hyperve/1.0/instances/secreg-live)"
    opid="$(printf '%s\n' "${create}" | jq -r '.metadata.id')"
    if ! printf '%s\n' "${create}" | jq -e '.metadata.metadata.criu' >/dev/null 2>&1; then
        echo "FAIL: the live migration create response did not contain the state secret" >&2
        printf '  got: %s\n' "${create}" >&2
        false
    fi

    getop="$(curl -s --unix-socket "${sock}" "hyperve/1.0/operations/${opid}")"
    if printf '%s\n' "${getop}" | jq -e '.metadata.metadata | has("criu") or has("control") or has("fs")' | grep -q true; then
        echo "FAIL: querying the live migration operation leaked a websocket secret" >&2
        printf '  got: %s\n' "${getop}" >&2
        false
    fi

    if ! printf '%s\n' "${getop}" | jq -e '.metadata.class == "websocket"' >/dev/null 2>&1; then
        echo "FAIL: the operation query did not return the expected operation" >&2
        printf '  got: %s\n' "${getop}" >&2
        false
    fi

    HYPERVE_DIR="${HYPERVE_LIVE_DIR}" hyperve operation delete "${opid}" 2>/dev/null || true
    HYPERVE_DIR="${HYPERVE_LIVE_DIR}" hyperve delete -f secreg-live
    kill_hyperve "${HYPERVE_LIVE_DIR}"
    rm -rf "${stub}"
}

test_security_regression_large_request_bodies() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName work body out path

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-lrb"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA-cxqx-x785-5926: endpoints flagged as accepting large (streamed) uploads
    # also have JSON and symlink branches which buffered the whole body, so a
    # restricted client could make the daemon allocate memory proportional to an
    # arbitrarily large request. Those branches now apply the usual 1MiB limit.
    hyperve project create secreg-lrb -c features.images=false -c features.profiles=false
    secreg_trust_restricted secreg-lrb secreg-lrb
    hyperve storage volume create "${poolName}" secreg-lrbvol --project secreg-lrb

    head -c 8388608 /dev/zero | tr '\0' A > "${work}/pad"
    for path in "/1.0/instances?project=secreg-lrb" "/1.0/storage-pools/${poolName}/volumes?project=secreg-lrb" "/1.0/storage-pools/${poolName}/volumes/custom?project=secreg-lrb" "/1.0/storage-pools/${poolName}/buckets?project=secreg-lrb"; do
        { printf '{"name":"bad name!","description":"'; cat "${work}/pad"; printf '"}'; } > "${work}/body.json"
        out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-lrb.crt" --key "${HYPERVE_CONF}/secreg-lrb.key" -X POST -H "Content-Type: application/json" \
            --data-binary "@${work}/body.json" "https://${HYPERVE_ADDR}${path}" 2>&1 || true)"
        if ! printf '%s\n' "${out}" | grep -q 'request body too large'; then
            echo "FAIL: an 8MiB JSON body to ${path} was not refused by the size limit" >&2
            printf '  got: %s\n' "${out}" >&2
            false
        fi
    done

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-lrb.crt" --key "${HYPERVE_CONF}/secreg-lrb.key" -X POST \
        -H "Content-Type: application/octet-stream" -H "X-HyperVE-type: symlink" -H "X-HyperVE-write: overwrite" \
        --data-binary "@${work}/pad" "https://${HYPERVE_ADDR}/1.0/storage-pools/${poolName}/volumes/custom/secreg-lrbvol/files?project=secreg-lrb&path=/link" 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'Symlink target is too long'; then
        echo "FAIL: an 8MiB symlink target was not refused" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # A regular symlink still works.
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-lrb.crt" --key "${HYPERVE_CONF}/secreg-lrb.key" -X POST \
        -H "Content-Type: application/octet-stream" -H "X-HyperVE-type: symlink" -H "X-HyperVE-write: overwrite" \
        --data-binary "/etc/hostname" "https://${HYPERVE_ADDR}/1.0/storage-pools/${poolName}/volumes/custom/secreg-lrbvol/files?project=secreg-lrb&path=/link")"
    if ! printf '%s\n' "${out}" | grep -q '"status_code":200'; then
        echo "FAIL: a short symlink target was refused" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve storage volume delete "${poolName}" secreg-lrbvol --project secreg-lrb
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-lrb.crt")"
    rm -f "${HYPERVE_CONF}/secreg-lrb.crt" "${HYPERVE_CONF}/secreg-lrb.key"
    hyperve project delete secreg-lrb
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_push_migration() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName target out msg

    poolName=$(hyperve profile device get default root pool)

    # GHSA-chhj-pwx6-9cx3: pull mode migration is refused in restricted projects
    # as the server would connect to a user-chosen URL, but push mode, where the
    # request carries the target operation URL and certificate, was not covered
    # for instances, snapshots or custom volumes.
    hyperve project create secreg-push -c restricted=true -c restricted.snapshots=allow -c features.images=false -c features.storage.volumes=true
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-push
    hyperve init testimage secreg-pushi --project secreg-push
    hyperve snapshot create secreg-pushi snap0 --project secreg-push
    hyperve storage volume create "${poolName}" secreg-pushv --project secreg-push
    secreg_trust_restricted secreg-push secreg-push

    target='{"operation":"https://127.0.0.1:1/1.0/operations/secreg","certificate":"","secrets":{"control":"a","fs":"b"}}'
    msg="Restricted projects aren't allowed to use push mode migration"

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"migration":true,"instance_only":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-pushi?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: a restricted project could push migrate an instance" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"migration":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-pushi/snapshots/snap0?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: a restricted project could push migrate a snapshot" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"name":"secreg-pushv","migration":true,"volume_only":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/storage-pools/${poolName}/volumes/custom/secreg-pushv?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -qF "${msg}"; then
        echo "FAIL: a restricted project could push migrate a custom volume" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # restricted.migrations.servers allows push mode to the listed servers only.
    hyperve project set secreg-push restricted.migrations.servers=127.0.0.2:1
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"migration":true,"instance_only":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-pushi?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -qF "Migration server"; then
        echo "FAIL: a restricted project could push migrate to an unlisted server" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve project set secreg-push restricted.migrations.servers=127.0.0.1:1
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"migration":true,"instance_only":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-pushi?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -q '"status_code":100'; then
        echo "FAIL: push migration to a listed server did not start an operation" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/$(printf '%s\n' "${out}" | jq -r '.metadata.id')/wait" >/dev/null
    hyperve project unset secreg-push restricted.migrations.servers

    # Sanity: the same request in an unrestricted project is accepted as an
    # operation (which then fails to reach the closed port), so the refusals above
    # come from the restriction and not from the request shape.
    hyperve project set secreg-push restricted=false
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-push.crt" --key "${HYPERVE_CONF}/secreg-push.key" -X POST \
        -d '{"migration":true,"instance_only":true,"target":'"${target}"'}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-pushi?project=secreg-push")"
    if ! printf '%s\n' "${out}" | grep -q '"status_code":100'; then
        echo "FAIL: push migration from an unrestricted project did not start an operation" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/$(printf '%s\n' "${out}" | jq -r '.metadata.id')/wait" >/dev/null

    hyperve storage volume delete "${poolName}" secreg-pushv --project secreg-push
    hyperve delete secreg-pushi --project secreg-push
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-push.crt")"
    rm -f "${HYPERVE_CONF}/secreg-push.crt" "${HYPERVE_CONF}/secreg-push.key"
    hyperve project delete secreg-push
    secreg_assert_alive
}

# secreg_yaml_add_volume_config FILE KEY VALUE
# Adds KEY: VALUE to the "volume" section's "config" mapping of a backup
# metadata file, so the suite can present a backup whose recorded root volume
# configuration carries an option the project isn't allowed to set.
secreg_yaml_add_volume_config() {
    python3 - "${1}" "${2}" "${3}" <<'PYEOF'
import sys

path, key, value = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(path).read().splitlines()
out = []
i = 0
while i < len(lines):
    line = lines[i]
    out.append(line)
    stripped = line.strip()
    if stripped == "volume:":
        indent = len(line) - len(line.lstrip())
        i += 1
        # Walk the volume section looking for its own config mapping.
        while i < len(lines):
            cur = lines[i]
            curIndent = len(cur) - len(cur.lstrip())
            if cur.strip() and curIndent <= indent:
                break

            if cur.strip() in ("config:", "config: {}") and curIndent == indent + 2:
                out.append(" " * (indent + 2) + "config:")
                out.append(" " * (indent + 4) + "%s: %s" % (key, value))
                i += 1
                break

            out.append(cur)
            i += 1

        continue

    i += 1

open(path, "w").write("\n".join(out) + "\n")
PYEOF
}

test_security_regression_qemu_config_value() {
    # GHSA-pending: the QEMU config writer emitted every value as a quoted
    # string with no escaping, and a VM disk device's guest path had no
    # validator, so a path containing a quote and a line break could add
    # configuration sections the daemon never generated, bypassing
    # restricted.virtual-machines.lowlevel. The writer and the disk device
    # validator now both refuse quotes and line breaks.

    # VM support is required.
    if [ ! -e /dev/kvm ] || ! command -v qemu-img >/dev/null 2>&1; then
        return 0
    fi

    # shellcheck disable=SC2039,3043
    local work poolName devPrefix

    work="${HYPERVE_DIR}/secreg-qcv"
    rm -rf "${work}"
    mkdir -p "${work}"
    poolName=$(hyperve profile device get default root pool)

    # A minimal VM image is enough: the device config is validated on attach,
    # well before QEMU is involved.
    printf 'architecture: x86_64\ncreation_date: 1700000000\nproperties:\n  description: secreg-qcv\n  os: secreg\n' > "${work}/metadata.yaml"
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    qemu-img create -f qcow2 "${work}/rootfs.img" 16M >/dev/null 2>&1

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-qcv < /dev/null
    hyperve init secreg-qcv secreg-qcvvm --vm < /dev/null
    hyperve storage volume create "${poolName}" secreg-qcvvol

    devPrefix='{"devices":{"shared":{"type":"disk","pool":"'"${poolName}"'","source":"secreg-qcvvol","path":'

    # A quote would end the generated quoted value early.
    secreg_query_reject 'may not contain quotes or line breaks' PATCH /1.0/instances/secreg-qcvvm \
        "${devPrefix}"'"/data\"x"}}}'

    # A line break would start a new entry.
    secreg_query_reject 'may not contain quotes or line breaks' PATCH /1.0/instances/secreg-qcvvm \
        "${devPrefix}"'"/data\nx"}}}'

    # Sanity: the same device with a plain path is accepted, so the refusals
    # above come from the new check and not from the request shape.
    secreg_hyperve query -X PATCH --data "${devPrefix}"'"/data"}}}' /1.0/instances/secreg-qcvvm

    hyperve delete -f secreg-qcvvm
    hyperve storage volume delete "${poolName}" secreg-qcvvol
    hyperve image delete secreg-qcv
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_instance_volume_config() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName work msg out err name

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-ivc"
    rm -rf "${work}"
    mkdir -p "${work}"
    msg='"block.create_options" cannot be set in a restricted project'

    # GHSA-pending: a restricted project may not set block.create_options, whose
    # value becomes arguments to the filesystem formatter run as root, but only
    # custom volumes were checked. The instance root volume configuration reached
    # the storage driver unchecked, both from the root disk device's initial
    # values and from an instance backup's recorded volume configuration. The
    # restriction now covers the instance volume too.
    hyperve project create secreg-ivc -c restricted=true -c features.images=false

    # Through the root disk device's initial values, which a project's own
    # profile may carry. The volume is created by the operation, so the refusal
    # surfaces there rather than on the request.
    hyperve profile device add default root disk pool="${poolName}" path=/ initial.block.create_options="-L secregivc" --project secreg-ivc
    secreg_expect_fail "${msg}" secreg_hyperve init --empty secreg-ivci --project secreg-ivc
    hyperve profile device remove default root --project secreg-ivc
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-ivc

    # And through the same initial values set directly on a new instance.
    out="$(secreg_hyperve query -X POST --data '{"name":"secreg-ivcj","source":{"type":"none"},"devices":{"root":{"type":"disk","path":"/","pool":"'"${poolName}"'","initial.block.create_options":"-L secregivc"}}}' "/1.0/instances?project=secreg-ivc")"
    err="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/$(printf '%s\n' "${out}" | jq -r '.id')/wait" | jq -r '.metadata.err')"
    if ! printf '%s\n' "${err}" | grep -qF "${msg}"; then
        echo "FAIL: a restricted project set the option through a new instance's root disk" >&2
        printf '  got: %s\n' "${err}" >&2
        false
    fi

    for name in secreg-ivci secreg-ivcj; do
        if hyperve info "${name}" --project secreg-ivc >/dev/null 2>&1; then
            echo "FAIL: the refused instance ${name} was still created" >&2
            false
        fi
    done

    # Through an instance backup's recorded root volume configuration.
    hyperve init testimage secreg-ivcsrc
    hyperve export secreg-ivcsrc "${work}/backup.tar.gz"
    hyperve delete secreg-ivcsrc

    mkdir -p "${work}/x"
    tar xzf "${work}/backup.tar.gz" -C "${work}/x"
    for f in "${work}/x/backup/index.yaml" "${work}/x/backup/container/backup.yaml"; do
        if [ -e "${f}" ]; then
            secreg_yaml_add_volume_config "${f}" "block.create_options" "-L secregivc"
        fi
    done

    if ! grep -q 'block.create_options' "${work}/x/backup/index.yaml"; then
        echo "FAIL: the test could not place the option in the backup metadata" >&2
        false
    fi

    tar czf "${work}/tampered.tar.gz" -C "${work}/x" backup
    secreg_import_reject "${msg}" "${work}/tampered.tar.gz" --project secreg-ivc

    # Sanity: the unmodified backup imports into the same project, so the
    # refusal above is the option and not the import path.
    secreg_hyperve import "${work}/backup.tar.gz" --project secreg-ivc
    hyperve delete secreg-ivcsrc --project secreg-ivc

    hyperve project delete secreg-ivc
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_migration_message_size() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local out opID control fs wsURL err

    # GHSA-pending: incoming migration websockets had no bound on a protocol
    # message, and the protocol read each one fully into memory, so the peer
    # could make the receiving daemon allocate as much as it liked. A protocol
    # maximum is now enforced for every caller. The limit lives in the protocol
    # rather than on the websocket, as the filesystem connection legitimately
    # carries a large stream.
    (
        cd secreg-ws || return
        go build -tags netgo -buildvcs=false ./...
    )

    # A push-mode receive: the daemon waits for the peer to connect with the
    # secrets it hands out, so the suite can act as that peer.
    out="$(secreg_hyperve query -X POST --data "{\"name\":\"secreg-wsmig\",\"architecture\":\"$(uname -m)\",\"source\":{\"type\":\"migration\",\"mode\":\"push\"}}" /1.0/instances)"
    opID="$(printf '%s\n' "${out}" | jq -r '.id')"
    control="$(printf '%s\n' "${out}" | jq -r '.metadata.control')"
    fs="$(printf '%s\n' "${out}" | jq -r '.metadata.fs')"
    wsURL="wss://${HYPERVE_ADDR}/1.0/operations/${opID}/websocket"

    if [ "${control}" = "null" ] || [ "${fs}" = "null" ]; then
        echo "FAIL: the push migration operation did not return its secrets" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # One message past the protocol maximum.
    secreg-ws/secreg-ws "${wsURL}" $((33 * 1024 * 1024)) "${control}" "${fs}" || true
    err="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/${opID}/wait" | jq -r '.metadata.err')"
    if ! printf '%s\n' "${err}" | grep -qF "exceeds the maximum size"; then
        echo "FAIL: an oversized migration message was not refused" >&2
        printf '  got: %s\n' "${err}" >&2
        false
    fi

    hyperve delete -f secreg-wsmig 2>/dev/null || true

    # Sanity: a small message gets past the bound and fails later in the
    # protocol, so the refusal above is the size and not the connection.
    out="$(secreg_hyperve query -X POST --data "{\"name\":\"secreg-wsmig\",\"architecture\":\"$(uname -m)\",\"source\":{\"type\":\"migration\",\"mode\":\"push\"}}" /1.0/instances)"
    opID="$(printf '%s\n' "${out}" | jq -r '.id')"
    control="$(printf '%s\n' "${out}" | jq -r '.metadata.control')"
    fs="$(printf '%s\n' "${out}" | jq -r '.metadata.fs')"
    wsURL="wss://${HYPERVE_ADDR}/1.0/operations/${opID}/websocket"

    secreg-ws/secreg-ws "${wsURL}" 16 "${control}" "${fs}" || true
    err="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/${opID}/wait" | jq -r '.metadata.err')"
    if printf '%s\n' "${err}" | grep -qF "exceeds the maximum size"; then
        echo "FAIL: a small migration message was refused as oversized" >&2
        printf '  got: %s\n' "${err}" >&2
        false
    fi

    hyperve delete -f secreg-wsmig 2>/dev/null || true
    rm -f secreg-ws/secreg-ws
    secreg_assert_alive
}

secreg_tpm_devnum() {
    # Print the device numbers of a device node as sysfs reports them.
    # shellcheck disable=SC2039,3043
    local majorHex minorHex

    majorHex=$(stat -c '%t' "$1")
    minorHex=$(stat -c '%T' "$1")
    printf '%d:%d\n' "0x${majorHex}" "0x${minorHex}"
}

secreg_tpm_check_nodes() {
    # Compare the instance's TPM nodes against sysfs for the index swtpm reported.
    # shellcheck disable=SC2039,3043
    local index rawNode rmNode

    index=$(sed -n 's|^New TPM device: /dev/tpm\([0-9]*\) .*|\1|p' "${HYPERVE_DIR}/logs/secreg-tpm/tpm.vtpm.log")
    [ -n "${index}" ] || { echo "FAIL: swtpm did not report a TPM device"; return 1; }
    [ "${index}" = "$1" ] || { echo "FAIL: expected TPM index $1, swtpm reported ${index}"; return 1; }

    rawNode=$(secreg_tpm_devnum "${HYPERVE_DIR}/devices/secreg-tpm/unix.vtpm.dev-tpm0")
    rmNode=$(secreg_tpm_devnum "${HYPERVE_DIR}/devices/secreg-tpm/unix.vtpm.dev-tpmrm0")

    if [ "${rawNode}" != "$(cat "/sys/class/tpm/tpm${index}/dev")" ]; then
        echo "FAIL: raw TPM node ${rawNode} does not match tpm${index}"
        return 1
    fi

    if [ "${rmNode}" != "$(cat "/sys/class/tpmrm/tpmrm${index}/dev")" ]; then
        echo "FAIL: TPM resource manager node ${rmNode} does not match tpmrm${index}"
        return 1
    fi
}

test_security_regression_tpm_device_numbers() {
    # GHSA-pending: the container TPM device computed the resource manager
    # node from the raw device numbers with a wrong minor constant and the
    # raw major. The node for TPM index 0 was unusable, and the node for TPM
    # index 244 was the resource manager of TPM index 0, which may belong to
    # the host or to another instance. Both nodes now come from sysfs.

    # swtpm and the vtpm proxy module are required.
    if ! command -v swtpm >/dev/null 2>&1; then
        return 0
    fi

    if [ ! -e /dev/vtpmx ] && ! modprobe tpm_vtpm_proxy >/dev/null 2>&1; then
        return 0
    fi

    # Other TPMs would make the index allocation below unpredictable.
    if [ -n "$(ls -A /sys/class/tpm 2>/dev/null)" ]; then
        return 0
    fi

    # shellcheck disable=SC2039,3043
    local work pids i

    work="${HYPERVE_DIR}/secreg-tpm"
    rm -rf "${work}"
    mkdir -p "${work}"

    ensure_import_testimage
    hyperve init testimage secreg-tpm
    hyperve config device add secreg-tpm vtpm tpm path=/dev/tpm0 pathrm=/dev/tpmrm0

    # Index 0 uses the legacy misc device numbers for the raw node.
    hyperve start secreg-tpm
    secreg_tpm_check_nodes 0
    hyperve stop -f secreg-tpm

    # Occupy indices 0 to 243 with bare proxies standing in for other TPMs.
    pids=""
    for i in $(seq 0 243); do
        mkdir -p "${work}/${i}"
        swtpm chardev --tpm2 --tpmstate "dir=${work}/${i}" --vtpm-proxy >/dev/null 2>&1 &
        pids="${pids} $!"
    done

    for i in $(seq 1 60); do
        [ -e /sys/class/tpm/tpm243 ] && break
        sleep 0.5
    done

    # The instance now gets index 244 and must not be handed tpmrm0.
    hyperve start secreg-tpm
    secreg_tpm_check_nodes 244
    hyperve delete -f secreg-tpm

    # shellcheck disable=SC2086
    kill ${pids}
    # shellcheck disable=SC2086
    wait ${pids} 2>/dev/null || true
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_bridged_nic_routes() {
    # shellcheck disable=SC2039,3043
    local brName msg key

    brName="secregrt$$"
    msg="not allowed in project"

    # GHSA-cwm9-v375-rgvv: the route keys of a bridged NIC are installed in the
    # host's routing table, but nothing compared them with the project's
    # restrictions, so a restricted project could point any prefix on the host
    # at one of its instances. They must now fall within the subnets the
    # project lists for that network in restricted.networks.subnets.
    hyperve network create "${brName}" ipv4.address=10.239.47.1/24 ipv4.nat=false ipv4.routes=10.239.48.0/24 ipv6.address=fd42:4a7:239::1/64 ipv6.nat=false ipv6.routes=fd42:4a7:240::/64
    hyperve project create secreg-rt -c restricted=true -c features.images=false -c restricted.networks.access="${brName}"
    hyperve profile device add default root disk pool="$(hyperve profile device get default root pool)" path=/ --project secreg-rt
    hyperve init --empty secreg-rt1 --project secreg-rt

    # Without any subnet listed for the network, no host-side route is allowed.
    for key in ipv4.routes=198.51.100.0/24 ipv6.routes=2001:db8:1::/64 ipv4.routes.external=198.51.100.0/24 ipv6.routes.external=2001:db8:1::/64; do
        secreg_expect_fail "${msg}" hyperve config device add secreg-rt1 eth0 nic network="${brName}" "${key}" --project secreg-rt
    done

    # A new instance can't carry such a route either.
    secreg_expect_fail "${msg}" hyperve init --empty secreg-rt2 --project secreg-rt --network "${brName}" -d eth0,ipv4.routes=198.51.100.0/24

    # With subnets listed, routes within them are accepted and others still refused.
    hyperve project set secreg-rt restricted.networks.subnets="${brName}:10.239.48.0/24,${brName}:fd42:4a7:240::/64"
    secreg_expect_fail "${msg}" hyperve config device add secreg-rt1 eth0 nic network="${brName}" ipv4.routes=10.239.48.0/25,198.51.100.0/24 --project secreg-rt
    secreg_expect_fail "${msg}" hyperve config device add secreg-rt1 eth0 nic network="${brName}" ipv6.routes=fd42:4a7:241::/64 --project secreg-rt
    hyperve config device add secreg-rt1 eth0 nic network="${brName}" ipv4.routes=10.239.48.0/25 ipv6.routes=fd42:4a7:240::/72 --project secreg-rt

    # An existing device can't be moved outside of them.
    secreg_expect_fail "${msg}" hyperve config device set secreg-rt1 eth0 ipv4.routes=198.51.100.0/24 --project secreg-rt

    hyperve delete secreg-rt1 --project secreg-rt
    hyperve project delete secreg-rt
    hyperve network delete "${brName}"
}

test_security_regression_volume_snapshot_names() {
    # shellcheck disable=SC2039,3043
    local pool out opID control fs wsURL err name

    pool="$(hyperve profile device get default root pool)"

    # GHSA-hfwr-h8hx-pw2g: the snapshot names of a custom volume received
    # through migration come from the source and were used as path segments
    # without validation, letting a malicious source create snapshots outside of
    # the storage pool. They must now be valid names.
    (
        cd secreg-ws || return
        go build -tags netgo -buildvcs=false ./...
    )

    # A push-mode receive: the daemon waits for the peer to connect with the
    # secrets it hands out, so the suite can act as the source. The second name
    # is a sanity check: a valid one gets past the validation and fails later in
    # the protocol, so the refusal of the first is the name itself.
    for name in ../secreg-escape snap0; do
        out="$(secreg_hyperve query -X POST --data "{\"name\":\"secreg-snapvol\",\"type\":\"custom\",\"content_type\":\"filesystem\",\"source\":{\"type\":\"migration\",\"mode\":\"push\"}}" "/1.0/storage-pools/${pool}/volumes/custom")"
        opID="$(printf '%s\n' "${out}" | jq -r '.id')"
        control="$(printf '%s\n' "${out}" | jq -r '.metadata.control')"
        fs="$(printf '%s\n' "${out}" | jq -r '.metadata.fs')"
        wsURL="wss://${HYPERVE_ADDR}/1.0/operations/${opID}/websocket"

        if [ "${control}" = "null" ] || [ "${fs}" = "null" ]; then
            echo "FAIL: the push migration operation did not return its secrets" >&2
            printf '  got: %s\n' "${out}" >&2
            false
        fi

        secreg-ws/secreg-ws "${wsURL}" "offer=${name}" "${control}" "${fs}" || true
        err="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/${opID}/wait" | jq -r '.metadata.err')"
        hyperve storage volume delete "${pool}" secreg-snapvol 2>/dev/null || true

        if [ "${name}" = "snap0" ]; then
            if printf '%s\n' "${err}" | grep -qF "Invalid snapshot name"; then
                echo "FAIL: a valid snapshot name was refused" >&2
                printf '  got: %s\n' "${err}" >&2
                false
            fi

            continue
        fi

        if ! printf '%s\n' "${err}" | grep -qF "Invalid snapshot name"; then
            echo "FAIL: a snapshot name escaping the volume was not refused" >&2
            printf '  got: %s\n' "${err}" >&2
            false
        fi
    done

    rm -f secreg-ws/secreg-ws
    secreg_assert_alive
}

test_security_regression_metrics_labels() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out

    # GHSA-25w7-6vhq-9xqg: label values such as interface names and mount points
    # are controlled by the guest and were written as is, letting a guest inject
    # labels or break the whole metrics output. They must now be escaped.
    hyperve launch testimage secreg-met < /dev/null
    hyperve exec secreg-met -- ip link set eth0 down
    secreg_hyperve exec secreg-met -- ip link set eth0 name 'x",a="b'

    out="$(hyperve query "/1.0/metrics?project=default")"
    hyperve delete -f secreg-met

    if printf '%s\n' "${out}" | grep -qF 'device="x",a="b"'; then
        echo "FAIL: an interface name injected a label into the metrics" >&2
        false
    fi

    if ! printf '%s\n' "${out}" | grep -qF 'device="x\",a=\"b",name="secreg-met"'; then
        echo "FAIL: the interface name is missing from the metrics or isn't escaped" >&2
        printf '%s\n' "${out}" | grep -F 'secreg-met' | grep -F 'hyperve_network_receive_bytes_total' >&2 || true
        false
    fi
}

test_security_regression_restricted_snapshots() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local msg work

    msg="doesn't allow for snapshot creation"
    work="${HYPERVE_DIR}/secreg-snap"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA-m976-4gjw-7vhp: restricted.snapshots=block was only checked when
    # creating a snapshot directly, so copying, migrating or importing an
    # instance with snapshots into the project still created them.
    # The source carries its own root disk and no profile, so nothing else in
    # the restricted project gets in the way.
    hyperve project create secreg-snap -c restricted=true -c restricted.snapshots=block
    hyperve init testimage secreg-snapsrc --no-profiles -s "$(hyperve profile device get default root pool)" < /dev/null
    hyperve snapshot create secreg-snapsrc snap0
    hyperve export secreg-snapsrc "${work}/full.tar.gz"
    hyperve export secreg-snapsrc "${work}/only.tar.gz" --instance-only

    # A restricted project can only be the target of a migration in relay mode.
    secreg_expect_fail "${msg}" hyperve copy secreg-snapsrc secreg-snap1 --target-project secreg-snap
    secreg_expect_fail "${msg}" hyperve copy secreg-snapsrc localhost:secreg-snap2 --target-project secreg-snap --mode relay
    secreg_expect_fail "${msg}" hyperve import "${work}/full.tar.gz" secreg-snap3 --project secreg-snap

    if [ -n "$(hyperve list --project secreg-snap --format csv --columns n)" ]; then
        echo "FAIL: a refused instance was left behind in the restricted project" >&2
        hyperve list --project secreg-snap >&2
        false
    fi

    # Sanity: the same three work without the snapshots.
    hyperve copy secreg-snapsrc secreg-snap1 --target-project secreg-snap --instance-only
    hyperve copy secreg-snapsrc localhost:secreg-snap2 --target-project secreg-snap --instance-only --mode relay
    hyperve import "${work}/only.tar.gz" secreg-snap3 --project secreg-snap

    hyperve delete secreg-snap1 secreg-snap2 secreg-snap3 --project secreg-snap
    hyperve delete secreg-snapsrc
    hyperve project delete secreg-snap
    rm -rf "${work}"
}

test_security_regression_block_file_symlink() {
    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to create virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to create virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work out

    work="${HYPERVE_DIR}/secreg-blk"
    rm -rf "${work}"
    mkdir -p "${work}/backup"

    # GHSA-f886-r3x9-fp2r: on a storage driver keeping a VM's block file inside
    # its config volume, the files of an image or backup are unpacked next to
    # it first and could replace it with a symlink, through which the block data
    # was then written to a host path of the image's or backup's choosing. The
    # VMs are only created, never started, so a tiny empty disk is enough.
    hyperve storage create secreg-blk dir
    printf 'secreg\n' > "${work}/victim"
    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-f886\n  os: secreg\n' "$(uname -m)" > "${work}/metadata.yaml"
    qemu-img create -f qcow2 "${work}/rootfs.img" 16M >/dev/null 2>&1

    # An image shipping root.img as a symlink.
    ln -s "${work}/victim" "${work}/root.img"
    tar cf "${work}/evil-meta.tar" -C "${work}" metadata.yaml root.img
    hyperve image import "${work}/evil-meta.tar" "${work}/rootfs.img" --alias secreg-blk-evil < /dev/null
    out="$(hyperve init secreg-blk-evil secreg-blkvm --vm -s secreg-blk -d root,size=16MiB < /dev/null 2>&1 || true)"
    hyperve delete -f secreg-blkvm 2>/dev/null || true
    hyperve image delete secreg-blk-evil

    if ! printf '%s\n' "${out}" | grep -qF "isn't a regular file"; then
        echo "FAIL: an image replacing the VM block file with a symlink was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # A backup doing the same.
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml
    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-blk < /dev/null
    hyperve init secreg-blk secreg-blkvm --vm -s secreg-blk -d root,size=16MiB < /dev/null
    hyperve export secreg-blkvm "${work}/backup.tar" --instance-only --compression none
    hyperve delete secreg-blkvm
    hyperve image delete secreg-blk

    tar xf "${work}/backup.tar" -C "${work}/backup"
    ln -s "${work}/victim" "${work}/backup/backup/virtual-machine/root.img"
    tar cf "${work}/evil-backup.tar" -C "${work}/backup" backup
    out="$(hyperve import "${work}/evil-backup.tar" secreg-blkvm 2>&1 || true)"
    hyperve delete -f secreg-blkvm 2>/dev/null || true

    if ! printf '%s\n' "${out}" | grep -qF "isn't a regular file"; then
        echo "FAIL: a backup replacing the VM block file with a symlink was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Neither went through the symlink.
    if [ "$(cat "${work}/victim")" != "secreg" ]; then
        echo "FAIL: the file targeted by the symlink was overwritten" >&2
        false
    fi

    hyperve storage delete secreg-blk
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_device_cgroup() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out

    # GHSA-f886-r3x9-fp2r: only privileged containers had a devices cgroup, so
    # an unprivileged one could open any device node that made its way into its
    # root filesystem, for example through an image or a backup. The node here
    # is /dev/kmsg, which isn't part of the devices a container is allowed.
    hyperve launch testimage secreg-dev < /dev/null
    mknod -m 0666 "${HYPERVE_DIR}/containers/secreg-dev/rootfs/secreg-kmsg" c 1 11
    out="$(hyperve exec secreg-dev -- sh -c ': > /secreg-kmsg' 2>&1 || true)"

    # Sanity: the devices a container is allowed still work.
    hyperve exec secreg-dev -- sh -c ': > /dev/null'
    hyperve delete -f secreg-dev

    if ! printf '%s\n' "${out}" | grep -qF "Operation not permitted"; then
        echo "FAIL: an unprivileged container could open a device node outside of its allowed devices" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi
}

# secreg_a01_cert_status NAME PATH [CURL ARGS...]
# Prints the HTTP status of a request made with the NAME certificate.
secreg_a01_cert_status() {
    # shellcheck disable=SC2039,3043
    local cert path
    cert="${1}"
    path="${2}"
    shift 2

    curl -k -s -o /dev/null -w '%{http_code}' --cert "${HYPERVE_CONF}/${cert}.crt" --key "${HYPERVE_CONF}/${cert}.key" "$@" "https://${HYPERVE_ADDR}${path}"
}

# secreg_a01_bearer_auth TOKEN
# Prints how the daemon classifies a request carrying TOKEN as its bearer token.
secreg_a01_bearer_auth() {
    curl -k -s -H "Authorization: Bearer ${1}" "https://${HYPERVE_ADDR}/1.0" | jq -r '.metadata.auth'
}

test_security_regression_cert_project_rewrite() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp projects status

    hyperve project create secreg-cpa
    hyperve project create secreg-cpb
    secreg_trust_restricted secreg-cpr secreg-cpa
    fp="$(cert_fingerprint "${HYPERVE_CONF}/secreg-cpr.crt")"

    # GHSA pending: a restricted client updating its own trust entry could
    # replace the list of projects it is confined to, as long as the new list
    # was as long as the old one, and so move itself into any project.
    secreg_a01_cert_status secreg-cpr "/1.0/certificates/${fp}" -X PATCH -d '{"projects":["secreg-cpb"]}' > /dev/null
    projects="$(curl -k -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/certificates/${fp}" | jq -r '.metadata.projects | join(",")')"
    if [ "${projects}" != "secreg-cpa" ]; then
        echo "FAIL: a restricted client changed its own project list to ${projects}" >&2
        false
    fi

    status="$(secreg_a01_cert_status secreg-cpr "/1.0/projects/secreg-cpb")"
    if [ "${status}" != "403" ]; then
        echo "FAIL: a restricted client reached a project it isn't confined to (HTTP ${status})" >&2
        false
    fi

    # The client still reaches its own project.
    status="$(secreg_a01_cert_status secreg-cpr "/1.0/projects/secreg-cpa")"
    if [ "${status}" != "200" ]; then
        echo "FAIL: a restricted client lost access to its own project (HTTP ${status})" >&2
        false
    fi

    hyperve config trust remove "${fp}"
    rm -f "${HYPERVE_CONF}/secreg-cpr.crt" "${HYPERVE_CONF}/secreg-cpr.key"
    hyperve project delete secreg-cpb
    hyperve project delete secreg-cpa
}

test_security_regression_cert_deleted_project() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp status

    hyperve project create secreg-cdp
    hyperve project create secreg-cdk
    secreg_trust_restricted secreg-cdr secreg-cdp,secreg-cdk
    fp="$(cert_fingerprint "${HYPERVE_CONF}/secreg-cdr.crt")"

    status="$(secreg_a01_cert_status secreg-cdr "/1.0/projects/secreg-cdp")"
    if [ "${status}" != "200" ]; then
        echo "FAIL: a restricted client can't reach its own project (HTTP ${status})" >&2
        false
    fi

    # GHSA pending: deleting a project left its name in the daemon's view of
    # the certificates confined to it, so a new project created under the same
    # name was open to the clients of the old one.
    hyperve project delete secreg-cdp
    hyperve project create secreg-cdp

    status="$(secreg_a01_cert_status secreg-cdr "/1.0/projects/secreg-cdp")"
    if [ "${status}" != "403" ]; then
        echo "FAIL: a restricted client reached a project recreated under a deleted project's name (HTTP ${status})" >&2
        false
    fi

    # The other project of the certificate is unaffected.
    status="$(secreg_a01_cert_status secreg-cdr "/1.0/projects/secreg-cdk")"
    if [ "${status}" != "200" ]; then
        echo "FAIL: a restricted client lost access to its remaining project (HTTP ${status})" >&2
        false
    fi

    # The same goes for a renamed project.
    hyperve project rename secreg-cdk secreg-cdn
    hyperve project create secreg-cdk

    status="$(secreg_a01_cert_status secreg-cdr "/1.0/projects/secreg-cdk")"
    if [ "${status}" != "403" ]; then
        echo "FAIL: a restricted client reached a project created under a renamed project's old name (HTTP ${status})" >&2
        false
    fi

    status="$(secreg_a01_cert_status secreg-cdr "/1.0/projects/secreg-cdn")"
    if [ "${status}" != "200" ]; then
        echo "FAIL: a restricted client lost access to its renamed project (HTTP ${status})" >&2
        false
    fi

    hyperve config trust remove "${fp}"
    rm -f "${HYPERVE_CONF}/secreg-cdr.crt" "${HYPERVE_CONF}/secreg-cdr.key"
    hyperve project delete secreg-cdk
    hyperve project delete secreg-cdn
    hyperve project delete secreg-cdp
}

test_security_regression_oidc_token_binding() {
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local access auth

    spawn_oidc
    hyperve config set "oidc.issuer=http://127.0.0.1:$(cat "${TEST_DIR}/oidc.port")/"
    hyperve config set "oidc.client.id=device"
    set_oidc secreg-oidc-user

    BROWSER=curl hyperve remote add --accept-certificate secreg-oidc "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info secreg-oidc: | grep ^auth_user_name | sed "s/.*: //g")" = "secreg-oidc-user" ]
    access="$(jq -r '.access_token' "${HYPERVE_CONF}/oidctokens/secreg-oidc.json")"

    # The access token issued for our client authenticates.
    auth="$(secreg_a01_bearer_auth "${access}")"
    if [ "${auth}" != "trusted" ]; then
        echo "FAIL: the access token of the configured client was not accepted (${auth})" >&2
        false
    fi

    # GHSA pending: without oidc.audience, any access token signed by the
    # issuer was accepted, including those issued to other clients.
    hyperve config set "oidc.client.id=device-opaque"
    auth="$(secreg_a01_bearer_auth "${access}")"
    if [ "${auth}" = "trusted" ]; then
        echo "FAIL: an access token issued to another client of the same issuer was accepted" >&2
        false
    fi

    hyperve remote remove secreg-oidc
    kill_oidc
    hyperve config unset oidc.issuer
    hyperve config unset oidc.client.id
}

test_security_regression_volume_content_type() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName out

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: the file, SFTP and NBD endpoints of a custom volume didn't
    # check the volume's content type, and a refresh could turn a block volume
    # into a filesystem one. Either way the volume's own block file ended up
    # treated as content, so a later use of the volume as a disk went through
    # whatever had replaced it.
    hyperve storage volume create "${poolName}" secreg-ctblk --type=block size=8MiB
    hyperve storage volume create "${poolName}" secreg-ctfs

    # File access to a block volume.
    out="$(secreg_hyperve query "/1.0/storage-pools/${poolName}/volumes/custom/secreg-ctblk/files?path=/" 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -qF "Only filesystem volumes support file access"; then
        echo "FAIL: file access to a block custom volume was not refused" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Filesystem volumes keep working.
    printf 'secreg\n' | hyperve storage volume file push - "${poolName}" secreg-ctfs/marker
    [ "$(hyperve storage volume file pull "${poolName}" secreg-ctfs/marker -)" = "secreg" ]

    # Refresh of a block volume from a filesystem one.
    out="$(hyperve storage volume copy "${poolName}/secreg-ctfs" "${poolName}/secreg-ctblk" --refresh 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -qF "cannot be refreshed from a volume of content type"; then
        echo "FAIL: a block custom volume was refreshed from a filesystem volume" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    if [ "$(hyperve storage volume get "${poolName}" secreg-ctblk --property content_type)" != "block" ]; then
        echo "FAIL: the refresh target is no longer a block volume" >&2
        false
    fi

    hyperve storage volume delete "${poolName}" secreg-ctblk
    hyperve storage volume delete "${poolName}" secreg-ctfs
    secreg_assert_alive
}

test_security_regression_split_image_rootfs() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work out

    work="${HYPERVE_DIR}/secreg-sir"
    rm -rf "${work}"
    mkdir -p "${work}/meta/rootfs" "${work}/root/bin" "${work}/victim"

    # GHSA pending: the metadata tarball of a split image is unpacked before
    # the root filesystem, so it could ship symlinks under "rootfs" and have
    # parts of the root filesystem unpacked into host directories of its choosing.
    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-sir\n  os: secreg\n' "$(uname -m)" > "${work}/meta/metadata.yaml"
    ln -s "${work}/victim" "${work}/meta/rootfs/bin"
    tar cf "${work}/meta.tar" -C "${work}/meta" metadata.yaml rootfs

    printf 'secreg\n' > "${work}/root/bin/planted"
    tar cf "${work}/rootfs.tar" -C "${work}/root" bin/planted

    hyperve image import "${work}/meta.tar" "${work}/rootfs.tar" --alias secreg-sir
    out="$(hyperve init secreg-sir secreg-sirc 2>&1 || true)"
    hyperve delete -f secreg-sirc 2>/dev/null || true
    hyperve image delete secreg-sir

    if [ -e "${work}/victim/bin/planted" ]; then
        echo "FAIL: the root filesystem of a split image was unpacked through a symlink" >&2
        rm -rf "${work}"
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    if ! printf '%s\n' "${out}" | grep -qF "Image metadata tarball contains rootfs content"; then
        echo "FAIL: a split image shipping rootfs in its metadata tarball was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_device_paths() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: device paths inside the instance could hold ".." components,
    # placing the mount point or device node outside of the instance's root.
    hyperve init testimage secreg-dp
    hyperve storage volume create "${poolName}" secreg-dpvol

    secreg_expect_fail 'Path may not contain ".." components' \
        hyperve config device add secreg-dp data disk pool="${poolName}" source=secreg-dpvol path=mnt/../../../../secreg-escape

    # Plain paths still work.
    hyperve config device add secreg-dp data disk pool="${poolName}" source=secreg-dpvol path=/mnt/data
    hyperve config device remove secreg-dp data

    hyperve delete -f secreg-dp
    hyperve storage volume delete "${poolName}" secreg-dpvol
    secreg_assert_alive
}

test_security_regression_restricted_idmap_root() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: restricted.idmap.uid/gid limit which host IDs raw.idmap may
    # use but not what they map to, so an allowed host user could be mapped onto
    # the container's root and own the instance's files on the host.
    hyperve project create secreg-dpr -c restricted=true -c features.images=false \
        -c restricted.idmap.uid=1000 -c restricted.idmap.gid=1000
    hyperve profile device add default root disk path=/ pool="${poolName}" --project secreg-dpr
    hyperve init testimage secreg-dpc --project secreg-dpr

    secreg_expect_fail 'Use of low-level "raw.idmap" element' \
        hyperve config set secreg-dpc raw.idmap "uid 1000 0" --project secreg-dpr
    secreg_expect_fail 'Use of low-level "raw.idmap" element' \
        hyperve config set secreg-dpc raw.idmap "gid 1000 0" --project secreg-dpr

    # Mapping onto an unprivileged ID is still allowed.
    hyperve config set secreg-dpc raw.idmap "uid 1000 1000" --project secreg-dpr

    hyperve delete -f secreg-dpc --project secreg-dpr
    hyperve project delete secreg-dpr
    secreg_assert_alive
}

test_security_regression_vm_image_backing_file() {
    if [ ! -e /dev/kvm ] || ! command -v "qemu-system-$(uname -m)" > /dev/null 2>&1; then
        echo "==> SKIP: QEMU and KVM needed to create virtual machines"
        export TEST_UNMET_REQUIREMENT="QEMU and KVM needed to create virtual machines"
        return
    fi

    # shellcheck disable=SC2039,3043
    local work out

    work="${HYPERVE_DIR}/secreg-vbf"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA pending: a VM image in QCOW2 format could name a backing file, which
    # was followed when the image got converted into the instance's disk, copying
    # any host file or block device into a disk the guest can read. The VM is
    # only created, never started.
    hyperve storage create secreg-vbf dir
    printf 'secreg-host-secret\n' > "${work}/victim"
    truncate -s 1M "${work}/victim"
    printf 'architecture: %s\ncreation_date: 1700000000\nproperties:\n  description: secreg-vbf\n  os: secreg\n' "$(uname -m)" > "${work}/metadata.yaml"
    qemu-img create -f qcow2 -b "${work}/victim" -F raw "${work}/rootfs.img" >/dev/null 2>&1
    tar cf "${work}/meta.tar" -C "${work}" metadata.yaml

    hyperve image import "${work}/meta.tar" "${work}/rootfs.img" --alias secreg-vbf < /dev/null
    out="$(hyperve init secreg-vbf secreg-vbfvm --vm -s secreg-vbf -d root,size=16MiB < /dev/null 2>&1 || true)"

    if grep -qsF "secreg-host-secret" "${HYPERVE_DIR}/storage-pools/secreg-vbf/virtual-machines/secreg-vbfvm/root.img"; then
        echo "FAIL: the backing file of a VM image was copied into the instance's disk" >&2
        hyperve delete -f secreg-vbfvm 2>/dev/null || true
        hyperve image delete secreg-vbf
        false
    fi

    hyperve delete -f secreg-vbfvm 2>/dev/null || true
    hyperve image delete secreg-vbf

    if ! printf '%s\n' "${out}" | grep -qF "Image refers to a backing file or to an external data file"; then
        echo "FAIL: a VM image with a backing file was not rejected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve storage delete secreg-vbf
    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_liblxc_config_file() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work marker poolName

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-llc"
    marker="${HYPERVE_DIR}/secreg-llc-marker"
    rm -rf "${work}" "${marker}"
    mkdir -p "${work}/image"

    # GHSA pending: liblxc loads <lxcpath>/<name>/config by itself and that
    # directory is the instance's volume, so an image with a top-level "config"
    # file had it applied as raw liblxc configuration, hooks included, without
    # going through raw.lxc and its project restriction.
    hyperve image export testimage "${work}/testimage"
    tar xf "${work}"/testimage* -C "${work}/image"
    printf 'lxc.hook.pre-start = /bin/sh -c "echo secreg > %s"\n' "${marker}" > "${work}/image/config"
    tar cf "${work}/evil.tar" -C "${work}/image" .

    hyperve project create secreg-llc -c restricted=true
    hyperve profile device add default root disk path=/ pool="${poolName}" --project secreg-llc
    hyperve image import "${work}/evil.tar" --alias secreg-llc --project secreg-llc

    # Whether the instance starts or not doesn't matter, the hook must not run.
    hyperve launch secreg-llc secreg-llcc --project secreg-llc 2>&1 || true
    hyperve delete -f secreg-llcc --project secreg-llc 2>/dev/null || true
    hyperve image delete secreg-llc --project secreg-llc
    hyperve project delete secreg-llc

    if [ -e "${marker}" ]; then
        echo "FAIL: a liblxc config file shipped in an image was loaded and its hook ran on the host" >&2
        rm -f "${marker}"
        false
    fi

    rm -rf "${work}"
    secreg_assert_alive
}

test_security_regression_syscall_lists() {
    ensure_import_testimage

    # GHSA pending: the syscall allow and deny lists were written as is into the
    # seccomp policy, so a value with an action or extra lines added entries.
    hyperve init testimage secreg-icv

    secreg_expect_fail "Invalid syscall" \
        hyperve config set secreg-icv security.syscalls.deny "mount notify"
    secreg_expect_fail "Invalid syscall" \
        hyperve config set secreg-icv security.syscalls.allow "mount notify"
    secreg_expect_fail "Invalid syscall" \
        hyperve config set secreg-icv security.syscalls.deny "$(printf 'umount\n2 notify')"

    # A plain list is still accepted.
    hyperve config set secreg-icv security.syscalls.deny "$(printf 'mount\numount')"
    hyperve config unset secreg-icv security.syscalls.deny

    hyperve delete -f secreg-icv
    secreg_assert_alive
}

test_security_regression_volatile_hwaddr() {
    ensure_import_testimage

    # GHSA pending: volatile hardware addresses were written as is into the DHCP
    # server's host files, so a value with extra fields or lines added entries.
    hyperve init testimage secreg-icv

    secreg_expect_fail "Invalid hardware address" \
        hyperve config set secreg-icv volatile.eth0.hwaddr "$(printf '00:16:3e:aa:bb:cc\n00:16:3e:11:22:33,10.0.0.99')"
    secreg_expect_fail "Invalid hardware address" \
        hyperve config set secreg-icv volatile.eth0.hwaddr "00:16:3e:aa:bb:cc,10.0.0.99"

    # A plain address is still accepted.
    hyperve config set secreg-icv volatile.eth0.hwaddr "00:16:3e:aa:bb:cc"

    hyperve delete -f secreg-icv
    secreg_assert_alive
}

test_security_regression_instance_dir_owner() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName work owner

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-own"
    rm -rf "${work}"
    mkdir -p "${work}/img" "${work}/bkp"

    # GHSA pending: the owner an image or backup stated for its top-level
    # directory was applied to the instance's directory on the host. That
    # directory being root-owned is what keeps local users away from the
    # container's files, setuid binaries included.
    hyperve image export testimage "${work}/export"
    tar -C "${work}/img" -xf "${work}"/export*
    (
        cd "${work}/img" || exit 1
        tar --no-recursion --owner=12345 --group=12345 -cf "${work}/img.tar" .
        find . -mindepth 1 -maxdepth 1 -print0 | xargs -0 tar --numeric-owner -rf "${work}/img.tar"
    )

    hyperve image import "${work}/img.tar" --alias secreg-own
    hyperve init secreg-own secreg-own1

    owner="$(stat -c %u:%g "${HYPERVE_DIR}/storage-pools/${poolName}/containers/secreg-own1")"
    if [ "${owner}" != "0:0" ]; then
        echo "FAIL: an image set the owner of the instance directory on the host" >&2
        printf '  got: %s\n' "${owner}" >&2
        false
    fi

    # Same through a backup.
    hyperve export secreg-own1 "${work}/backup.tar.gz" --instance-only
    hyperve delete secreg-own1
    tar -C "${work}/bkp" --numeric-owner -xzf "${work}/backup.tar.gz"
    chown 12345:12345 "${work}/bkp/backup/container"
    tar -C "${work}/bkp" --numeric-owner -czf "${work}/backup2.tar.gz" backup
    hyperve import "${work}/backup2.tar.gz" secreg-own2

    owner="$(stat -c %u:%g "${HYPERVE_DIR}/storage-pools/${poolName}/containers/secreg-own2")"
    if [ "${owner}" != "0:0" ]; then
        echo "FAIL: a backup set the owner of the instance directory on the host" >&2
        printf '  got: %s\n' "${owner}" >&2
        false
    fi

    hyperve delete secreg-own2
    hyperve image delete secreg-own
    rm -rf "${work}"
}

test_security_regression_proxy_socket_paths() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work

    work="${HYPERVE_DIR}/secreg-prx"
    rm -rf "${work}"
    mkdir -p "${work}"

    if [ ! -d /sys/kernel/security/apparmor ]; then
        echo "==> SKIP: the proxy helper is only confined on AppArmor systems"
        return
    fi

    # GHSA pending: the proxy helper's AppArmor profile resolved the
    # instance-side unix socket path on the host, so whatever a local user
    # had planted at that path on the host decided whether the device started
    # and what the profile contained.
    touch "${work}/app"

    hyperve init testimage secreg-prx
    hyperve config device add secreg-prx web proxy bind=host listen=tcp:127.0.0.1:18080 connect="unix:${work}/app/app.sock"

    if ! hyperve start secreg-prx; then
        echo "FAIL: a host file at the instance-side socket path blocked the proxy device" >&2
        false
    fi

    hyperve delete -f secreg-prx
    rm -rf "${work}"
}

test_security_regression_file_api_nss() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work dir

    work="${HYPERVE_DIR}/secreg-nss"
    rm -rf "${work}"
    mkdir -p "${work}/out"

    # GHSA pending: the file API helper entered the instance's filesystem
    # before its first user/group lookup, so the C library read nsswitch.conf
    # and loaded the NSS module it named from the instance, running
    # instance-supplied code as host root. A stopped container is enough.
    cat > "${work}/nss.c" << 'EOF'
#include <fcntl.h>
#include <unistd.h>

__attribute__((constructor)) static void hit(void)
{
    int fd = open("/secreg-nss-loaded", O_CREAT | O_WRONLY, 0644);

    if (fd >= 0)
        close(fd);
}
EOF
    cc -shared -fPIC -o "${work}/libnss_secreg.so.2" "${work}/nss.c"

    hyperve init testimage secreg-nss
    printf 'passwd: secreg\ngroup: secreg\n' > "${work}/nsswitch.conf"
    hyperve file push "${work}/nsswitch.conf" secreg-nss/etc/nsswitch.conf
    for dir in /lib /usr/lib /lib64 /usr/lib64 "/lib/$(uname -m)-linux-gnu" "/usr/lib/$(uname -m)-linux-gnu"; do
        hyperve file push -p "${work}/libnss_secreg.so.2" "secreg-nss${dir}/libnss_secreg.so.2"
    done

    # Listing, pulling and pushing all go through the helper.
    hyperve file pull -r secreg-nss/etc "${work}/out" > /dev/null
    hyperve file push "${work}/nsswitch.conf" secreg-nss/root/copy

    if hyperve file pull secreg-nss/secreg-nss-loaded "${work}/marker" 2> /dev/null; then
        echo "FAIL: the file API helper loaded an NSS module from the instance" >&2
        false
    fi

    hyperve delete secreg-nss
    rm -rf "${work}"
}

test_security_regression_hotplug_readonly_shifted() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: a read-only shifted disk hot-plugged into a running
    # container came from a mount whose read-only flag wasn't locked, so root
    # in the container could remount it read-write.
    hyperve storage volume create "${poolName}" secreg-hpro security.shifted=true
    hyperve launch testimage secreg-hp
    hyperve config device add secreg-hp ro disk pool="${poolName}" source=secreg-hpro path=/mnt/ro readonly=true

    # Sanity: the disk is there and read-only.
    hyperve exec secreg-hp -- grep -q ' /mnt/ro ' /proc/mounts
    ! hyperve exec secreg-hp -- touch /mnt/ro/before || false

    hyperve exec secreg-hp -- mount -o remount,bind,rw /mnt/ro || true
    if hyperve exec secreg-hp -- touch /mnt/ro/after; then
        echo "FAIL: container root remounted a hot-plugged read-only disk read-write" >&2
        false
    fi

    hyperve delete -f secreg-hp
    hyperve storage volume delete "${poolName}" secreg-hpro
}

test_security_regression_mount_fuse_descriptors() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local work fds

    work="${HYPERVE_DIR}/secreg-fuse"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA pending: the helper emulating an intercepted mount ran the
    # container's own mount.fuse with every descriptor and environment
    # variable it had inherited from the daemon.
    hyperve launch testimage secreg-fuse -c security.syscalls.intercept.mount=true -c security.syscalls.intercept.mount.fuse=ext4=secreg

    cat > "${work}/mount.fuse" << 'EOF'
#!/bin/sh
ls /proc/self/fd > /secreg-fds
env > /secreg-env
exit 1
EOF
    hyperve file push --mode 0755 "${work}/mount.fuse" secreg-fuse/sbin/mount.fuse
    hyperve exec secreg-fuse -- mount -t ext4 none /mnt || true

    # Sanity: the container's helper ran.
    hyperve exec secreg-fuse -- test -e /secreg-fds

    # Standard streams plus the descriptor of the listing itself.
    fds="$(hyperve exec secreg-fuse -- cat /secreg-fds | grep -c -v -E '^[0-3]$' || true)"
    if [ "${fds}" != "0" ]; then
        echo "FAIL: the container's mount.fuse inherited descriptors from the host" >&2
        hyperve exec secreg-fuse -- cat /secreg-fds >&2
        false
    fi

    if hyperve exec secreg-fuse -- grep -q '^HYPERVE_' /secreg-env; then
        echo "FAIL: the container's mount.fuse inherited the daemon's environment" >&2
        false
    fi

    hyperve delete -f secreg-fuse
    rm -rf "${work}"
}

test_security_regression_restricted_selinux_context() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: restricted projects could set the SELinux context their
    # containers run under.
    hyperve project create secreg-keys -c restricted=true -c features.images=false
    hyperve init testimage secreg-keys1 --project secreg-keys --no-profiles -s "${poolName}" < /dev/null

    secreg_expect_fail "volatile.selinux.context" \
        hyperve config set secreg-keys1 volatile.selinux.context=system_u:system_r:container_t:s0:c0.c1023 --project secreg-keys

    hyperve delete secreg-keys1 --project secreg-keys
    hyperve project delete secreg-keys
}

test_security_regression_restricted_cpu_allowance() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: restricted projects could give an instance a CPU allowance
    # above every other instance's share.
    hyperve project create secreg-keys -c restricted=true -c features.images=false
    hyperve init testimage secreg-keys1 --project secreg-keys --no-profiles -s "${poolName}" < /dev/null

    secreg_expect_fail "above 100%" \
        hyperve config set secreg-keys1 limits.cpu.allowance=10000% --project secreg-keys

    # Sanity: a regular allowance is accepted.
    hyperve config set secreg-keys1 limits.cpu.allowance=50% --project secreg-keys

    hyperve delete secreg-keys1 --project secreg-keys
    hyperve project delete secreg-keys
}

test_security_regression_import_root_pool_override() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName work

    poolName=$(hyperve profile device get default root pool)
    work="${HYPERVE_DIR}/secreg-imp"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA pending: a root disk device override on backup import made the
    # restriction checks look at the pool named by the override while the
    # instance was created on the pool named by the import, getting around
    # restricted.storage-pools.access.
    hyperve storage create secreg-imp-reserved dir
    hyperve project create secreg-imp -c restricted=true -c restricted.backups=allow -c features.images=false -c restricted.storage-pools.access="${poolName}"
    hyperve init testimage secreg-imp1 --project secreg-imp --no-profiles -s "${poolName}" < /dev/null
    hyperve export secreg-imp1 "${work}/backup.tar.gz" --project secreg-imp
    hyperve delete secreg-imp1 --project secreg-imp

    # Sanity: the reserved pool is refused without the override.
    ! hyperve import "${work}/backup.tar.gz" --project secreg-imp --storage secreg-imp-reserved || false

    if hyperve import "${work}/backup.tar.gz" --project secreg-imp --storage secreg-imp-reserved --device root,pool="${poolName}"; then
        echo "FAIL: a device override imported an instance onto a pool the project can't use" >&2
        false
    fi

    if [ -n "$(hyperve storage volume list secreg-imp-reserved --all-projects --format csv)" ]; then
        echo "FAIL: a refused import left a volume on the reserved pool" >&2
        false
    fi

    # Sanity: the import works on the allowed pool.
    hyperve import "${work}/backup.tar.gz" --project secreg-imp --storage "${poolName}"

    hyperve delete secreg-imp1 --project secreg-imp
    hyperve project delete secreg-imp
    hyperve storage delete secreg-imp-reserved
    rm -rf "${work}"
}

test_security_regression_restricted_snapshot_config() {
    ensure_import_testimage
    # shellcheck disable=SC2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: the configuration of snapshots received through a copy
    # or migration wasn't checked against the target project's restrictions,
    # so a snapshot could carry forbidden settings in and be restored there.
    hyperve project create secreg-sncf -c restricted=true -c restricted.snapshots=allow
    hyperve init testimage secreg-sncfsrc --no-profiles -s "${poolName}" < /dev/null
    hyperve config set secreg-sncfsrc security.privileged=true
    hyperve snapshot create secreg-sncfsrc snap0
    hyperve config unset secreg-sncfsrc security.privileged

    # A restricted project can only be the target of a migration in relay mode.
    secreg_expect_fail "security.privileged" hyperve copy secreg-sncfsrc secreg-sncf1 --target-project secreg-sncf
    secreg_expect_fail "security.privileged" hyperve copy secreg-sncfsrc localhost:secreg-sncf2 --target-project secreg-sncf --mode relay

    if [ -n "$(hyperve list --project secreg-sncf --format csv --columns n)" ]; then
        echo "FAIL: a refused instance was left behind in the restricted project" >&2
        hyperve list --project secreg-sncf >&2
        false
    fi

    # Sanity: both work without the snapshot.
    hyperve copy secreg-sncfsrc secreg-sncf1 --target-project secreg-sncf --instance-only
    hyperve copy secreg-sncfsrc localhost:secreg-sncf2 --target-project secreg-sncf --instance-only --mode relay

    hyperve delete secreg-sncf1 secreg-sncf2 --project secreg-sncf
    hyperve delete secreg-sncfsrc
    hyperve project delete secreg-sncf
}

test_security_regression_restricted_stateful_containers() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local poolName

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: restricted projects could mark containers as stateful
    # and so receive runtime state through a live migration or a backup, which
    # is then restored on the host as root.
    hyperve project create secreg-crst -c restricted=true -c features.images=false
    hyperve init testimage secreg-crst1 --project secreg-crst --no-profiles -s "${poolName}" < /dev/null

    secreg_expect_fail "Stateful containers are forbidden" \
        hyperve config set secreg-crst1 migration.stateful=true --project secreg-crst
    secreg_expect_fail "Stateful containers are forbidden" \
        hyperve init testimage secreg-crst2 --project secreg-crst --no-profiles -s "${poolName}" -c migration.stateful=true

    # Sanity: allowed along with the other low-level container options.
    hyperve project set secreg-crst restricted.containers.lowlevel=allow
    hyperve config set secreg-crst1 migration.stateful=true --project secreg-crst

    hyperve delete secreg-crst1 --project secreg-crst
    hyperve project delete secreg-crst
}

# secreg_api METHOD PATH [JSON]
# Issues an administrator request on the unix socket, waits for the operation
# if one was created and prints the final response.
secreg_api() {
    # shellcheck disable=SC2039,3043
    local out

    if [ -n "${3:-}" ]; then
        out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X "${1}" -d "${3}" "hyperve${2}")"
    else
        out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" -X "${1}" "hyperve${2}")"
    fi

    if printf '%s\n' "${out}" | grep -q '"type":"async"'; then
        if printf '%s\n' "${out}" | grep -q '"class":"task"'; then
            out="$(curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve/1.0/operations/$(printf '%s\n' "${out}" | jq -r '.metadata.id')/wait")"
        fi
    fi

    printf '%s\n' "${out}"
}

test_security_regression_backup_record_scope() {
    # shellcheck disable=SC2039,3043
    local out

    # GHSA pending: backup records were looked up by their full name alone, so
    # a same-named instance in another project shared its backup records, and
    # backup names weren't validated.
    hyperve init --empty secreg-bkrec
    secreg_api POST /1.0/instances/secreg-bkrec/backups '{"name":"b0","instance_only":true}' >/dev/null

    hyperve project create secreg-bkrecp -c features.images=false -c features.profiles=false
    hyperve init --empty secreg-bkrec --project secreg-bkrecp

    # The other project's instance has its own backup namespace.
    out="$(secreg_api POST "/1.0/instances/secreg-bkrec/backups?project=secreg-bkrecp" '{"name":"b0","instance_only":true}')"
    if ! hyperve query "/1.0/instances/secreg-bkrec/backups/b0?project=secreg-bkrecp" >/dev/null 2>&1; then
        echo "FAIL: a backup name used in another project couldn't be used" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    secreg_api DELETE "/1.0/instances/secreg-bkrec/backups/b0?project=secreg-bkrecp" >/dev/null

    # Deleting it left the default project's backup alone.
    if ! hyperve query /1.0/instances/secreg-bkrec/backups/b0 >/dev/null 2>&1; then
        echo "FAIL: deleting a backup removed the same-named backup of another project" >&2
        false
    fi

    # Backup names are API names.
    out="$(secreg_api POST /1.0/instances/secreg-bkrec/backups '{"name":"..","instance_only":true}')"
    if hyperve query /1.0/instances/secreg-bkrec/backups | grep -q -F '/backups/..'; then
        echo "FAIL: an instance backup named \"..\" was created" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve delete -f secreg-bkrec --project secreg-bkrecp
    hyperve project delete secreg-bkrecp
    hyperve delete -f secreg-bkrec
}

test_security_regression_dependent_disk_project() {
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName out

    poolName=$(hyperve profile device get default root pool)

    # GHSA pending: a restricted project using the default project's volumes
    # could attach one of them as a dependent disk, which then got deleted
    # with the instance.
    hyperve storage volume create "${poolName}" secreg-depvol
    hyperve project create secreg-depp -c restricted=true -c features.storage.volumes=false -c features.images=false
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-depp
    secreg_trust_restricted secreg-dep secreg-depp

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-dep.crt" --key "${HYPERVE_CONF}/secreg-dep.key" -X POST \
        -d '{"name":"secreg-depc","type":"container","source":{"type":"none"},"devices":{"data":{"type":"disk","pool":"'"${poolName}"'","source":"secreg-depvol","path":"/data","dependent":"true"}}}' \
        "https://${HYPERVE_ADDR}/1.0/instances?project=secreg-depp")"
    if printf '%s\n' "${out}" | grep -q '"type":"async"'; then
        curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve$(printf '%s\n' "${out}" | jq -r '.operation')/wait" >/dev/null
    fi

    if hyperve info secreg-depc --project secreg-depp >/dev/null 2>&1; then
        hyperve delete -f secreg-depc --project secreg-depp
    fi

    if ! hyperve storage volume show "${poolName}" secreg-depvol >/dev/null 2>&1; then
        echo "FAIL: a restricted project deleted a default project volume by claiming it as a dependent disk" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-dep.crt")"
    rm -f "${HYPERVE_CONF}/secreg-dep.crt" "${HYPERVE_CONF}/secreg-dep.key"
    hyperve profile device remove default root --project secreg-depp
    hyperve project delete secreg-depp
    hyperve storage volume delete "${poolName}" secreg-depvol
}

test_security_regression_restore_foreign_snapshot() {
    # shellcheck disable=SC2039,3043
    local out

    # GHSA pending: the restore field of an instance update accepted the
    # snapshot of any instance in the project, so edit access on one instance
    # was enough to load another instance's configuration and data into it.
    hyperve init --empty secreg-rsa
    hyperve snapshot create secreg-rsa snap0
    hyperve init --empty secreg-rsb
    hyperve config set secreg-rsb user.secreg=other
    hyperve snapshot create secreg-rsb snap0

    out="$(secreg_api PUT /1.0/instances/secreg-rsa '{"restore":"secreg-rsb/snap0"}')"
    if [ "$(hyperve config get secreg-rsa user.secreg)" = "other" ]; then
        echo "FAIL: an instance was restored from another instance's snapshot" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Its own snapshots still restore.
    hyperve config set secreg-rsa user.secreg=own
    hyperve snapshot create secreg-rsa snap1
    hyperve config unset secreg-rsa user.secreg
    hyperve snapshot restore secreg-rsa snap1
    [ "$(hyperve config get secreg-rsa user.secreg)" = "own" ]

    hyperve delete -f secreg-rsa secreg-rsb
}

test_security_regression_image_tokens() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp out secret code

    fp="$(hyperve image info testimage | awk '/^Fingerprint:/ {print $2}')"

    # GHSA pending: the token handed out for a push mode image upload was
    # accepted as the download secret of an existing private image with that
    # fingerprint.
    out="$(secreg_api POST /1.0/images '{"source":{"type":"image","mode":"push","fingerprint":"'"${fp}"'"}}')"
    secret="$(printf '%s\n' "${out}" | jq -r '.metadata.metadata.secret // empty')"
    [ -n "${secret}" ]

    code="$(curl -k -s -o /dev/null -w '%{http_code}' "https://${HYPERVE_ADDR}/1.0/images/${fp}/export?secret=${secret}")"
    if [ "${code}" = "200" ]; then
        echo "FAIL: an image upload token gave an unauthenticated client the private image" >&2
        false
    fi

    hyperve operation delete "$(printf '%s\n' "${out}" | jq -r '.metadata.id')" >/dev/null 2>&1 || true
}

test_security_regression_image_token_scope() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp out secret code

    fp="$(hyperve image info testimage | awk '/^Fingerprint:/ {print $2}')"

    # GHSA pending: an image upload token authenticated requests other than the upload.
    out="$(secreg_api POST /1.0/images '{"source":{"type":"image","mode":"push","fingerprint":"'"${fp}"'"}}')"
    secret="$(printf '%s\n' "${out}" | jq -r '.metadata.metadata.secret // empty')"
    [ -n "${secret}" ]

    code="$(curl -k -s -o /dev/null -w '%{http_code}' -X POST -H "X-HyperVE-secret: ${secret}" -H "X-HyperVE-fingerprint: ${fp}" \
        -d '{"source":{"type":"image","mode":"push","fingerprint":"'"${fp}"'"}}' "https://${HYPERVE_ADDR}/1.0/images")"
    if [ "${code}" != "403" ]; then
        echo "FAIL: an image upload token admitted a request other than the raw upload (HTTP ${code})" >&2
        false
    fi

    hyperve operation delete "$(printf '%s\n' "${out}" | jq -r '.metadata.id')" >/dev/null 2>&1 || true
}

test_security_regression_image_token_limit() {
    # shellcheck disable=SC2039,3043
    local out code i ops

    # GHSA pending: image tokens never expired and could pile up without bound.
    hyperve project create secreg-imgtok -c features.profiles=false
    ops=""
    code=""
    for i in $(seq 70); do
        out="$(secreg_api POST "/1.0/images?project=secreg-imgtok" '{"source":{"type":"image","mode":"push","fingerprint":"'"$(printf '%064d' "${i}")"'"}}')"
        if ! printf '%s\n' "${out}" | jq -e '.metadata.id' >/dev/null 2>&1; then
            code="refused"
            break
        fi

        ops="${ops} $(printf '%s\n' "${out}" | jq -r '.metadata.id')"
    done

    for i in ${ops}; do
        hyperve operation delete "${i}" >/dev/null 2>&1 || true
    done

    hyperve project delete secreg-imgtok

    if [ "${code}" != "refused" ]; then
        echo "FAIL: a project could hold an unbounded number of pending image tokens" >&2
        false
    fi
}

test_security_regression_image_upload_replace() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local fp work out

    fp="$(hyperve image info testimage | awk '/^Fingerprint:/ {print $2}')"
    work="${HYPERVE_DIR}/secreg-imgrep"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA pending: uploading an existing image again in a different layout
    # rewrote the files stored for it, breaking or altering the image for every
    # project using it.
    hyperve image export testimage "${work}/img"
    : > "${work}/empty"

    hyperve project create secreg-imgrep -c features.profiles=false
    secreg_trust_restricted secreg-imgrep secreg-imgrep

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-imgrep.crt" --key "${HYPERVE_CONF}/secreg-imgrep.key" -X POST \
        -F "metadata=@$(find "${work}" -name 'img*' | head -n 1)" -F "rootfs=@${work}/empty;filename=rootfs" \
        "https://${HYPERVE_ADDR}/1.0/images?project=secreg-imgrep")"
    if printf '%s\n' "${out}" | grep -q '"type":"async"'; then
        curl -s --unix-socket "${HYPERVE_DIR}/unix.socket" "hyperve$(printf '%s\n' "${out}" | jq -r '.operation')/wait" >/dev/null
    fi

    if [ -e "${HYPERVE_DIR}/images/${fp}.rootfs" ]; then
        echo "FAIL: an upload from another project replaced the stored files of an existing image" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # The image is still usable.
    hyperve init testimage secreg-imgrepc
    hyperve delete -f secreg-imgrepc

    hyperve image delete "${fp}" --project secreg-imgrep 2>/dev/null || true
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-imgrep.crt")"
    rm -f "${HYPERVE_CONF}/secreg-imgrep.crt" "${HYPERVE_CONF}/secreg-imgrep.key"
    hyperve project delete secreg-imgrep
    rm -rf "${work}"
}

test_security_regression_export_pool_config() {
    # shellcheck disable=SC2039,3043
    local poolName work src

    poolName=$(hyperve profile device get default root pool)
    src="$(hyperve storage get "${poolName}" source)"
    [ -n "${src}" ]

    work="${HYPERVE_DIR}/secreg-expcfg"
    rm -rf "${work}"
    mkdir -p "${work}"

    # GHSA pending: instance backups carried the full configuration of the
    # storage pool, credentials included, to anyone allowed to export.
    hyperve init --empty secreg-expcfg
    hyperve export secreg-expcfg "${work}/backup.tar.gz" --instance-only
    tar -xzf "${work}/backup.tar.gz" -C "${work}"

    if grep -r -q -F "${src}" "${work}/backup"; then
        echo "FAIL: an instance backup contains the storage pool's configuration" >&2
        grep -r -l -F "${src}" "${work}/backup" >&2
        false
    fi

    # The instance's own backup file keeps it for disaster recovery.
    hyperve delete -f secreg-expcfg
    rm -rf "${work}"
}

test_security_regression_exec_environment() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local marker pid

    marker="secreg-env-$$"

    # GHSA pending: the environment of an exec session was passed on the
    # command line of a helper process, readable by every user on the host.
    hyperve launch testimage secreg-execenv
    hyperve exec secreg-execenv --env "SECREG_TOKEN=${marker}" -- sleep 30 &
    pid=$!
    sleep 3

    if pgrep -f "forkexec.*${marker}" >/dev/null; then
        kill "${pid}" 2>/dev/null || true
        hyperve delete -f secreg-execenv
        echo "FAIL: the exec environment is visible on the forkexec command line" >&2
        false
    fi

    # The value still reaches the command.
    hyperve exec secreg-execenv --env "SECREG_TOKEN=${marker}" -- env | grep -q -F "SECREG_TOKEN=${marker}"

    kill "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
    hyperve delete -f secreg-execenv
}

test_security_regression_bucket_key_names() {
    # shellcheck disable=SC2039,3043
    local poolName buckets_addr out

    poolName=$(hyperve profile device get default root pool)
    buckets_addr="127.0.0.1:$(local_tcp_port)"
    hyperve config set core.storage_buckets_address "${buckets_addr}"

    # GHSA pending: bucket key names and credentials weren't validated, and are
    # passed as command line arguments on some storage drivers.
    hyperve storage bucket create "${poolName}" secreg-bktkey

    out="$(secreg_api POST "/1.0/storage-pools/${poolName}/buckets/secreg-bktkey/keys" '{"name":"--secreg-opt=1","role":"read-only"}')"
    if hyperve query "/1.0/storage-pools/${poolName}/buckets/secreg-bktkey/keys" | grep -q -F -- '--secreg-opt'; then
        echo "FAIL: a bucket key named like a command line option was created" >&2
        printf '  got: %s\n' "${out}" >&2
        hyperve storage bucket delete "${poolName}" secreg-bktkey
        hyperve config unset core.storage_buckets_address
        false
    fi

    out="$(secreg_api POST "/1.0/storage-pools/${poolName}/buckets/secreg-bktkey/keys" '{"name":"secreg-k1","role":"read-only","access-key":"--secreg-opt=1"}')"
    if hyperve query "/1.0/storage-pools/${poolName}/buckets/secreg-bktkey/keys?recursion=1" | grep -q -F -- '--secreg-opt'; then
        echo "FAIL: a bucket access key shaped like a command line option was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        hyperve storage bucket delete "${poolName}" secreg-bktkey
        hyperve config unset core.storage_buckets_address
        false
    fi

    # Ordinary keys still work.
    hyperve storage bucket key create "${poolName}" secreg-bktkey secreg-ok --role=read-only >/dev/null

    hyperve storage bucket delete "${poolName}" secreg-bktkey
    hyperve config unset core.storage_buckets_address
}

test_security_regression_nic_host_name() {
    # shellcheck disable=SC2039,3043
    local brName poolName victim

    brName="secreghn$$"
    victim="secreghv$$"
    poolName="$(hyperve profile device get default root pool)"

    # GHSA pending: the host_name option of a NIC was taken as is. An instance
    # in a restricted project could name an existing host interface, which was
    # then deleted when the instance started, and the name was also written
    # unquoted into the firewall rules.
    ip link add "${victim}" type dummy
    hyperve network create "${brName}" ipv4.address=10.239.51.1/24 ipv4.nat=false ipv6.address=none
    hyperve project create secreg-hn -c restricted=true -c features.images=false
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-hn
    hyperve init --empty secreg-hn1 --project secreg-hn

    # A restricted project can't pick the host-side interface name.
    secreg_expect_fail "Setting the host interface name is forbidden" hyperve config device add secreg-hn1 eth0 nic network="${brName}" host_name="${victim}" --project secreg-hn
    secreg_expect_fail "Setting the host interface name is forbidden" hyperve init --empty secreg-hn2 --project secreg-hn --network "${brName}" -d eth0,host_name="${victim}"

    # The option is still available without the name.
    hyperve config device add secreg-hn1 eth0 nic network="${brName}" --project secreg-hn

    # Outside of restricted projects the value must be an interface name.
    hyperve init --empty secreg-hn3
    secreg_expect_fail "host_name" secreg_hyperve config device add secreg-hn3 eth1 nic network="${brName}" 'host_name=a";drop;"'
    secreg_expect_fail "host_name" secreg_hyperve config device add secreg-hn3 eth1 nic network="${brName}" host_name=averyveryverylongname
    hyperve config device add secreg-hn3 eth1 nic network="${brName}" host_name="secreghx$$"

    # The host interface is untouched.
    ip link show "${victim}" >/dev/null

    hyperve delete secreg-hn3
    hyperve delete secreg-hn1 --project secreg-hn
    hyperve project delete secreg-hn
    hyperve network delete "${brName}"
    ip link delete "${victim}"
}

test_security_regression_acl_parent_nic() {
    # shellcheck disable=SC2039,3043
    local brName

    brName="secregap$$"

    # GHSA pending: a bridged NIC naming its bridge through "parent" rather
    # than "network" wasn't recorded as a user of its ACLs, so an ACL in use
    # could be deleted or renamed, leaving the NIC without its rules.
    hyperve network create "${brName}" ipv4.address=10.239.52.1/24 ipv4.nat=false ipv6.address=none
    hyperve network acl create secreg-aclp
    hyperve init --empty secreg-aclp1
    hyperve config device add secreg-aclp1 eth1 nic nictype=bridged parent="${brName}" security.acls=secreg-aclp

    if ! hyperve network acl show secreg-aclp | grep -q "/1.0/instances/secreg-aclp1"; then
        echo "FAIL: a bridged NIC using its bridge as parent isn't listed as using its ACL" >&2
        false
    fi

    secreg_expect_fail "in use" hyperve network acl delete secreg-aclp
    secreg_expect_fail "in use" hyperve network acl rename secreg-aclp secreg-aclp2

    # Once the NIC is gone the ACL can be removed.
    hyperve delete secreg-aclp1
    hyperve network acl delete secreg-aclp
    hyperve network delete "${brName}"
}

test_security_regression_zone_file_lines() {
    # shellcheck disable=SC2039,3043
    local zone

    zone="secreg-zl.example.net"

    # GHSA pending: zone record entries and the zone contact were written to
    # the generated zone file as is, so a line break in one of them added
    # records of the client's choice to the zone.
    hyperve network zone create "${zone}"

    secreg_query_reject "line breaks aren't allowed" POST "/1.0/network-zones/${zone}/records" \
        '{"name":"a","entries":[{"type":"TXT","value":"x\nevil 300 IN A 192.0.2.1"}]}'
    secreg_query_reject "line breaks aren't allowed" POST "/1.0/network-zones/${zone}/records" \
        '{"name":"b","entries":[{"type":"A 192.0.2.1\nevil 300 IN A","value":"192.0.2.2"}]}'
    secreg_query_reject "Invalid DNS name" PATCH "/1.0/network-zones/${zone}" \
        '{"config":{"dns.contact":"admin.example.net.\nevil 300 IN A 192.0.2.1"}}'
    secreg_query_reject "Invalid DNS name" PATCH "/1.0/network-zones/${zone}" \
        '{"config":{"dns.nameservers":"ns1.example.net.\nevil 300 IN A 192.0.2.1"}}'

    if hyperve network zone record list "${zone}" --format csv | grep -q .; then
        echo "FAIL: a refused zone record was stored" >&2
        false
    fi

    # Regular values are still accepted.
    hyperve network zone set "${zone}" dns.contact=admin@example.net dns.nameservers=ns1.example.net
    hyperve network zone record create "${zone}" ok
    hyperve network zone record entry add "${zone}" ok TXT "hello world"

    hyperve network zone record delete "${zone}" ok
    hyperve network zone delete "${zone}"
}

test_security_regression_project_limits() {
    # shellcheck disable=SC2039,3043
    local poolName

    poolName="$(hyperve profile device get default root pool)"

    # GHSA pending: the aggregate project limits could be sidestepped with
    # values the checks mishandled: a negative limits.processes lowered the
    # project total while lifting the instance's own limit and a huge value
    # wrapped the total around.
    hyperve project create secreg-lim -c features.images=false -c limits.processes=100 -c limits.memory=1GiB
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-lim

    secreg_expect_fail 'Failed parsing "limits.processes"' hyperve init --empty secreg-lim1 --project secreg-lim -c limits.processes=-1 -c limits.memory=64MiB
    hyperve init --empty secreg-lim1 --project secreg-lim -c limits.processes=10 -c limits.memory=64MiB
    hyperve init --empty secreg-lim2 --project secreg-lim -c limits.processes=10 -c limits.memory=64MiB
    secreg_expect_fail 'Failed parsing "limits.processes"' hyperve config set secreg-lim2 limits.processes=-1 --project secreg-lim
    secreg_expect_fail "Value too large" hyperve config set secreg-lim2 limits.processes=9223372036854775807 --project secreg-lim
    secreg_expect_fail "Value too large" hyperve config set secreg-lim2 limits.memory=9223372036854775807 --project secreg-lim

    # Regular values within the limits still work.
    hyperve config set secreg-lim2 limits.processes=90 --project secreg-lim
    secreg_expect_fail "" hyperve config set secreg-lim2 limits.processes=91 --project secreg-lim

    hyperve delete secreg-lim1 secreg-lim2 --project secreg-lim
    hyperve project delete secreg-lim
}

test_security_regression_project_limits_zero_size() {
    # shellcheck disable=SC2039,3043
    local poolName

    poolName="$(hyperve profile device get default root pool)"

    # GHSA pending: a zero disk size counted as nothing toward limits.disk while
    # the storage layer treats it as unlimited.
    hyperve project create secreg-limd -c features.images=false -c limits.disk=1GiB
    hyperve profile device add default root disk pool="${poolName}" path=/ size=64MiB --project secreg-limd
    secreg_expect_fail 'has no "size" config set' hyperve storage volume create "${poolName}" secreg-limv0 size=0 --project secreg-limd
    hyperve storage volume create "${poolName}" secreg-limv1 size=64MiB --project secreg-limd
    secreg_expect_fail 'has no "size" config set' hyperve storage volume set "${poolName}" secreg-limv1 size=0 --project secreg-limd
    hyperve init --empty secreg-limd1 --project secreg-limd
    secreg_expect_fail 'has no "size" config set' hyperve config device override secreg-limd1 root size=0 --project secreg-limd

    hyperve delete secreg-limd1 --project secreg-limd
    hyperve storage volume delete "${poolName}" secreg-limv1 --project secreg-limd
    hyperve project delete secreg-limd
}

test_security_regression_project_limits_pool() {
    # shellcheck disable=SC2039,3043
    local poolName

    poolName="$(hyperve profile device get default root pool)"

    # GHSA pending: volume updates skipped the limit check when only a
    # pool-specific disk limit was set.
    hyperve project create secreg-limp -c features.images=false -c "limits.disk.pool.${poolName}=1GiB"
    hyperve storage volume create "${poolName}" secreg-limv2 size=100MiB --project secreg-limp
    secreg_expect_fail "" hyperve storage volume set "${poolName}" secreg-limv2 size=5GiB --project secreg-limp
    hyperve storage volume set "${poolName}" secreg-limv2 size=200MiB --project secreg-limp

    hyperve storage volume delete "${poolName}" secreg-limv2 --project secreg-limp
    hyperve project delete secreg-limp
}

test_security_regression_profile_update_validation() {
    # shellcheck disable=SC2039,3043
    local poolName

    ensure_import_testimage

    poolName="$(hyperve profile device get default root pool)"

    # GHSA pending: a profile update was saved before its devices were
    # checked against the instances using the profile, so an update the
    # instances refused still ended up in the profile and applied to them
    # later.
    hyperve profile create secreg-pv
    hyperve launch testimage secreg-pv1 --profile default --profile secreg-pv

    secreg_expect_fail "" hyperve profile device add secreg-pv secreg-ghost disk pool="${poolName}" source=secreg-missing path=/mnt/ghost

    if hyperve profile show secreg-pv | grep -q secreg-ghost; then
        echo "FAIL: a profile update refused by an instance was saved anyway" >&2
        false
    fi

    # A valid update still goes through.
    hyperve profile set secreg-pv user.secreg=ok

    hyperve delete -f secreg-pv1
    hyperve profile delete secreg-pv
}

test_security_regression_network_allocations() {
    # shellcheck disable=SC2039,3043
    local brName poolName out

    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    brName="secregna$$"
    poolName="$(hyperve profile device get default root pool)"

    # GHSA-3c9p-936j-gv99: the network allocations of a project using the
    # networks of default listed the leases of the default project's
    # instances rather than those of the project's own.
    hyperve network create "${brName}" ipv4.address=10.239.54.1/24 ipv4.nat=false ipv6.address=none
    hyperve project create secreg-nat -c restricted=true -c features.networks=false -c features.images=false
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-nat
    secreg_trust_restricted secreg-na secreg-nat

    hyperve init --empty secreg-na-secret
    hyperve config device add secreg-na-secret eth1 nic network="${brName}" ipv4.address=10.239.54.50
    hyperve init --empty secreg-na-own --project secreg-nat
    hyperve config device add secreg-na-own eth0 nic network="${brName}" ipv4.address=10.239.54.60 --project secreg-nat

    out="$(secreg_cert_get secreg-na "/1.0/network-allocations?project=secreg-nat")"
    if printf '%s\n' "${out}" | grep -q -e "secreg-na-secret" -e "10.239.54.50"; then
        echo "FAIL: the network allocations of a restricted project list another project's instance" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    if ! printf '%s\n' "${out}" | grep -q "secreg-na-own"; then
        echo "FAIL: the network allocations of a project don't list its own instance" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    out="$(secreg_cert_get secreg-na "/1.0/network-allocations?all-projects=true")"
    if printf '%s\n' "${out}" | grep -q -e "secreg-na-secret" -e "10.239.54.50"; then
        echo "FAIL: the all-projects network allocations list an instance the certificate can't view" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # The administrator still sees each project's own.
    out="$(hyperve network list-allocations --format csv; hyperve network list-allocations --project secreg-nat --format csv)"
    if ! printf '%s\n' "${out}" | grep -q "secreg-na-secret" || ! printf '%s\n' "${out}" | grep -q "secreg-na-own"; then
        echo "FAIL: the administrator's network allocations are incomplete" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    hyperve delete secreg-na-own --project secreg-nat
    hyperve delete secreg-na-secret
    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-na.crt")"
    rm -f "${HYPERVE_CONF}/secreg-na.crt" "${HYPERVE_CONF}/secreg-na.key"
    hyperve project delete secreg-nat
    hyperve network delete "${brName}"
}

# secreg_big_regexp
# Prints a URL-encoded filter value of just under 4KiB made of counted repetitions.
secreg_big_regexp() {
    # shellcheck disable=SC2039,3043
    local i out
    out=""
    i=0
    while [ "${i}" -lt 550 ]; do
        out="${out}a%7B1000%7D"
        i=$((i + 1))
    done

    printf '%s' "${out}"
}

test_security_regression_filter_regexp() {
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local work value out elapsed i rc
    rc=0

    # GHSA pending: a filter value is compiled as a regular expression for every
    # listed object. Counted repetitions made a few kilobytes of filter compile
    # to hundreds of thousands of instructions, costing the daemon CPU time and
    # memory for each object. With public images in the default project this
    # was reachable without authenticating.
    value="$(secreg_big_regexp)"

    # A set of tiny public images to list.
    work="${TEST_DIR}/secreg-flt"
    rm -rf "${work}"
    mkdir -p "${work}/img/rootfs"
    i=0
    while [ "${i}" -lt 40 ]; do
        printf 'architecture: x86_64\ncreation_date: %d\n' "$((1700000000 + i))" > "${work}/img/metadata.yaml"
        tar -C "${work}/img" -czf "${work}/img.tar.gz" metadata.yaml rootfs
        hyperve image import "${work}/img.tar.gz" --alias "secreg-flt-${i}" --public >/dev/null
        i=$((i + 1))
    done

    # Sanity: an ordinary unauthenticated filter lists the public images.
    out="$(curl -k -s "https://${HYPERVE_ADDR}/1.0/images?filter=architecture+eq+.%2A" | jq '.metadata | length')"
    if [ "${out}" != "40" ]; then
        echo "FAIL: an ordinary filter did not list the 40 public images (got ${out})" >&2
        rc=1
    fi

    # No client certificate. An oversized expression is not compiled, the value
    # is then compared as a plain string and the listing returns at once.
    elapsed="$(curl -k -s -o /dev/null -w '%{time_total}' --max-time 120 "https://${HYPERVE_ADDR}/1.0/images?filter=architecture+eq+${value}")"
    echo "==> filter_regexp: unauthenticated listing with an oversized expression took ${elapsed}s"
    if [ "${elapsed%%.*}" -ge 2 ]; then
        echo "FAIL: an unauthenticated listing with an oversized filter regular expression took ${elapsed}s" >&2
        rc=1
    fi

    # The filter string itself is bounded too, here for a client restricted to a project.
    hyperve project create secreg-flt -c restricted=true
    secreg_trust_restricted secreg-flt secreg-flt

    out="$(curl -k -s --max-time 120 --cert "${HYPERVE_CONF}/secreg-flt.crt" --key "${HYPERVE_CONF}/secreg-flt.key" \
        "https://${HYPERVE_ADDR}/1.0/profiles?project=secreg-flt&recursion=1&filter=name+eq+$(head -c 5000 /dev/zero | tr '\0' 'a')")"
    if ! printf '%s\n' "${out}" | grep -q 'Filter is too large'; then
        echo "FAIL: a 5KiB filter was accepted" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    secreg_assert_alive

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-flt.crt")"
    rm -f "${HYPERVE_CONF}/secreg-flt.crt" "${HYPERVE_CONF}/secreg-flt.key"
    hyperve project delete secreg-flt

    i=0
    while [ "${i}" -lt 40 ]; do
        hyperve image delete "secreg-flt-${i}"
        i=$((i + 1))
    done

    rm -rf "${work}"

    [ "${rc}" = "0" ]
}

test_security_regression_template_without_definition() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local meta out

    # GHSA pending: the metadata API accepted a template entry set to null, which
    # the next start dereferenced, taking the whole daemon down.
    hyperve init testimage secreg-ntpl

    meta="$(hyperve query /1.0/instances/secreg-ntpl/metadata | jq -c '.templates["/etc/secreg"] = null')"
    out="$(secreg_hyperve query -X PUT --data "${meta}" /1.0/instances/secreg-ntpl/metadata 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'has no definition'; then
        echo "FAIL: a template without a definition was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        hyperve delete -f secreg-ntpl
        false
    fi

    # The instance still starts and the daemon survives it.
    hyperve start secreg-ntpl
    secreg_assert_alive

    hyperve delete -f secreg-ntpl
}

test_security_regression_image_without_properties() {
    # shellcheck disable=SC2039,3043
    local work fp

    # GHSA pending: an uploaded image whose metadata.yaml has no properties got
    # the properties of the request written into a nil map, crashing the daemon.
    work="${TEST_DIR}/secreg-noprop"
    rm -rf "${work}"
    mkdir -p "${work}/img/rootfs"
    printf 'architecture: x86_64\ncreation_date: 1700000000\n' > "${work}/img/metadata.yaml"
    tar -C "${work}/img" -czf "${work}/img.tar.gz" metadata.yaml rootfs

    hyperve image import "${work}/img.tar.gz" --alias secreg-noprop release=1 >/dev/null 2>&1 || true

    if ! secreg_hyperve info >/dev/null 2>&1; then
        echo "FAIL: an image upload without metadata properties crashed the daemon" >&2
        false
    fi

    fp="$(hyperve image info secreg-noprop | awk '/^Fingerprint:/ {print $2}')"
    hyperve image show "${fp}" | grep -q 'release: "1"'

    hyperve image delete "${fp}"
    rm -rf "${work}"
}

test_security_regression_config_expansion() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out map i rc
    rc=0

    # GHSA pending: CPU sets, port ranges and ID maps were expanded entry by
    # entry before any bound was applied, so a single profile update decided how
    # much memory and CPU time the daemon spent on it.
    hyperve profile create secreg-exp

    out="$(hyperve profile set secreg-exp limits.cpu=0-8000000 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'Invalid'; then
        echo "FAIL: a CPU set expanding to millions of entries was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        rc=1
    fi

    out="$(hyperve profile device add secreg-exp p1 proxy listen=tcp:127.0.0.1:70000-70001 connect=tcp:127.0.0.1:70000-70001 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'Invalid port'; then
        echo "FAIL: a port range past 65535 was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        rc=1
    fi

    map=""
    i=0
    while [ "${i}" -lt 2000 ]; do
        map="${map}both $((100000 + i)) $((100000 + i))
"
        i=$((i + 1))
    done

    hyperve init testimage secreg-exp-c
    out="$(secreg_hyperve config set secreg-exp-c "raw.idmap=${map}" 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'Too many ID map entries'; then
        echo "FAIL: an ID map of 2000 entries was accepted" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    hyperve delete -f secreg-exp-c

    # Ordinary values are still fine.
    hyperve profile set secreg-exp limits.cpu=0-1
    secreg_hyperve profile set secreg-exp "raw.idmap=both 100000 100000"
    hyperve profile device add secreg-exp p2 proxy listen=tcp:127.0.0.1:8000-8001 connect=tcp:127.0.0.1:8000-8001

    secreg_assert_alive
    hyperve profile delete secreg-exp

    [ "${rc}" = "0" ]
}

test_security_regression_unreadable_dates() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out

    # GHSA pending: an expiry date whose UTC year is past 9999 was stored as
    # given but can't be read back, so every listing touching the row failed
    # and the expiry tasks stopped.
    hyperve init testimage secreg-date

    out="$(secreg_hyperve query -X POST --data '{"name":"s1","expires_at":"9999-12-31T23:59:59-23:59"}' /1.0/instances/secreg-date/snapshots 2>&1 || true)"
    if ! printf '%s\n' "${out}" | grep -q 'Dates must fall between'; then
        echo "FAIL: a snapshot expiry past year 9999 was accepted" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Listings still work and ordinary dates are accepted.
    secreg_hyperve query -X POST --wait --data '{"name":"s2","expires_at":"2999-12-31T23:59:59Z"}' /1.0/instances/secreg-date/snapshots >/dev/null
    hyperve query "/1.0/instances/secreg-date/snapshots?recursion=1" | grep -q '"/1.0/instances/secreg-date/snapshots/s2"\|"name": *"s2"'

    hyperve delete -f secreg-date
}

test_security_regression_restricted_targets() {
    ensure_import_testimage
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local poolName fp out rc
    rc=0
    poolName=$(hyperve profile device get default root pool)

    # GHSA-chhj-pwx6-9cx3: besides push mode migration, a client restricted to a
    # project could make the server connect to a URL of its choice through the
    # upload target of an instance or volume backup and through the target of an
    # image export.
    hyperve project create secreg-tgt -c restricted=true -c restricted.backups=allow
    hyperve profile device add default root disk pool="${poolName}" path=/ --project secreg-tgt
    hyperve image copy testimage local: --project default --target-project secreg-tgt --alias testimage
    hyperve init testimage secreg-tgt-c --project secreg-tgt
    hyperve project set secreg-tgt restricted.images.servers=images.example.org
    hyperve storage volume create "${poolName}" secreg-tgt-v --project secreg-tgt
    secreg_trust_restricted secreg-tgt secreg-tgt

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-tgt.crt" --key "${HYPERVE_CONF}/secreg-tgt.key" -X POST \
        -d '{"target":{"protocol":"s3","url":"http://127.0.0.1:1","bucket_name":"b","path":"p","access_key":"a","secret_key":"s"}}' \
        "https://${HYPERVE_ADDR}/1.0/instances/secreg-tgt-c/backups?project=secreg-tgt")"
    if ! printf '%s\n' "${out}" | grep -q '"error_code":403'; then
        echo "FAIL: a restricted client could set an instance backup upload target" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-tgt.crt" --key "${HYPERVE_CONF}/secreg-tgt.key" -X POST \
        -d '{"target":{"protocol":"s3","url":"http://127.0.0.1:1","bucket_name":"b","path":"p","access_key":"a","secret_key":"s"}}' \
        "https://${HYPERVE_ADDR}/1.0/storage-pools/${poolName}/volumes/custom/secreg-tgt-v/backups?project=secreg-tgt")"
    if ! printf '%s\n' "${out}" | grep -q '"error_code":403'; then
        echo "FAIL: a restricted client could set a volume backup upload target" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    fp="$(hyperve image info testimage --project secreg-tgt | awk '/^Fingerprint:/ {print $2}')"
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-tgt.crt" --key "${HYPERVE_CONF}/secreg-tgt.key" -X POST \
        -d '{"target":"https://127.0.0.1:1","aliases":[]}' \
        "https://${HYPERVE_ADDR}/1.0/images/${fp}/export?project=secreg-tgt")"
    if ! printf '%s\n' "${out}" | grep -q "isn't allowed in this project"; then
        echo "FAIL: a restricted client could push an image to a server outside restricted.images.servers" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    # Sanity: a backup without a target is still allowed in the restricted project.
    out="$(curl -k -s --cert "${HYPERVE_CONF}/secreg-tgt.crt" --key "${HYPERVE_CONF}/secreg-tgt.key" -X POST \
        -d '{"name":"b2"}' "https://${HYPERVE_ADDR}/1.0/instances/secreg-tgt-c/backups?project=secreg-tgt")"
    if ! printf '%s\n' "${out}" | grep -q '"type":"async"'; then
        echo "FAIL: a restricted client could no longer create a plain backup" >&2
        printf '  got: %s\n' "$(printf '%s' "${out}" | head -c 300)" >&2
        rc=1
    fi

    # Let any operation started above finish before cleaning up.
    sleep 3

    hyperve config trust remove "$(cert_fingerprint "${HYPERVE_CONF}/secreg-tgt.crt")"
    rm -f "${HYPERVE_CONF}/secreg-tgt.crt" "${HYPERVE_CONF}/secreg-tgt.key"
    hyperve delete -f secreg-tgt-c --project secreg-tgt
    hyperve storage volume delete "${poolName}" secreg-tgt-v --project secreg-tgt
    hyperve image delete "${fp}" --project secreg-tgt
    hyperve project delete secreg-tgt

    [ "${rc}" = "0" ]
}

test_security_regression_guestapi_body_size() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local out size

    # Guest side client, busybox can't speak HTTP over a unix socket.
    (
        cd secreg-guest || return
        CGO_ENABLED=0 go build -buildvcs=false ./...
    )

    # GHSA pending: the guest API decoded request bodies of any size, so a guest
    # could make the daemon buffer far more than the instance's own memory limit.
    hyperve launch testimage secreg-gbody -c security.guestapi=true
    hyperve file push --mode 0755 secreg-guest/secreg-guest secreg-gbody/bin/

    # Sanity: a small invalid state gets the usual answer.
    out="$(hyperve exec secreg-gbody -- secreg-guest big-patch 16)"
    if [ "${out%% *}" != "status=400" ]; then
        echo "FAIL: the guest API state update did not answer as expected" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    # Pre-fix the whole 4MiB value is decoded and echoed back in the error.
    out="$(hyperve exec secreg-gbody -- secreg-guest big-patch 4194304)"
    size="${out##*size=}"
    if [ "${size}" -gt 65536 ] 2>/dev/null || [ "${out#status=}" = "${out}" ]; then
        echo "FAIL: the guest API read a 4MiB request body" >&2
        printf '  got: %s\n' "${out}" >&2
        false
    fi

    secreg_assert_alive

    hyperve delete -f secreg-gbody
    rm -f secreg-guest/secreg-guest
}

test_security_regression_netns_address_count() {
    ensure_import_testimage

    # shellcheck disable=SC2039,3043
    local count

    # GHSA pending: the instance state reported every address found in the
    # instance's network namespace, so the guest decided how much memory each
    # state query cost the daemon.
    hyperve launch testimage secreg-addrs
    # shellcheck disable=SC2016
    secreg_hyperve exec secreg-addrs -- sh -c '
        i=0
        while [ "${i}" -lt 9000 ]; do
            ip addr add "10.$((100 + i / 62500)).$((i / 250 % 250)).$((i % 250 + 1))/32" dev lo
            i=$((i + 1))
        done'

    # Make sure the addresses are there.
    [ "$(hyperve exec secreg-addrs -- ip -4 addr show dev lo | grep -c "inet 10\.")" = "9000" ]

    count="$(hyperve query /1.0/instances/secreg-addrs/state | jq '[.network // {} | .[] | .addresses // [] | .[]] | length')"
    if [ "${count}" -gt 8192 ]; then
        echo "FAIL: the instance state reported ${count} guest addresses" >&2
        false
    fi

    secreg_assert_alive

    hyperve delete -f secreg-addrs
}

test_security_regression_image_server_replies() {
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # shellcheck disable=SC2039,3043
    local work port crt key ready server cert req out sent start elapsed rc i bin
    rc=0
    bin="$(unset -f hyperve hyperve_remote 2>/dev/null; command -v hyperve)"

    work="${TEST_DIR}/secreg-imgsrv"
    rm -rf "${work}"
    mkdir -p "${work}"
    crt="${work}/server.crt"
    key="${work}/server.key"
    ready="${work}/ready"
    port="$(local_tcp_port)"

    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -nodes \
        -keyout "${key}" -out "${crt}" -days 1 -subj "/CN=secreg-imgsrv" \
        -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1

    # GHSA pending: the image server of a download is chosen by the client. The
    # daemon read that server's index whole into memory whatever its size, and
    # a server that stopped sending during the image transfer held the image
    # lock and the operation forever.
    #
    # Hostile simplestreams server: under /big the index never ends (capped at
    # 256MiB, the count of bytes taken by the daemon is recorded), under /stall
    # the catalog is valid but the image file stops after its first byte.
    python3 - "${port}" "${crt}" "${key}" "${work}/sent" "${ready}" <<'EOF' &
import http.server, json, socketserver, ssl, sys, time
port, crt, key, sentfile, ready = sys.argv[1:6]
product = "secreg:1:amd64:default"
index = {"format": "index:1.0", "index": {"images": {
    "datatype": "image-downloads", "path": "streams/v1/images.json",
    "format": "products:1.0", "products": [product]}}}
images = {"content_id": "images", "datatype": "image-downloads", "format": "products:1.0",
          "products": {product: {
              "aliases": "secreg/stall", "arch": "amd64", "os": "secreg", "release": "1",
              "release_title": "1", "variant": "default",
              "versions": {"20260101_0000": {"items": {
                  "hyperve.tar.xz": {"ftype": "hyperve.tar.xz", "sha256": "a" * 64, "size": 1048576,
                                   "path": "images/meta.tar.xz",
                                   "combined_squashfs_sha256": "b" * 64},
                  "root.squashfs": {"ftype": "squashfs", "sha256": "c" * 64, "size": 1048576,
                                    "path": "images/root.squashfs"}}}}}}}

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _json(self, data):
        body = json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        p = self.path.split("?")[0]
        if p.startswith("/big/"):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            sent = 0
            chunk = b'{"a":"' + b"a" * (1024 * 1024)
            try:
                while sent < 256 * 1024 * 1024:
                    self.wfile.write(chunk if sent == 0 else b"a" * (1024 * 1024))
                    sent += 1024 * 1024
            except Exception:
                pass
            with open(sentfile, "w") as f:
                f.write(str(sent))
            self.close_connection = True
        elif p == "/stall/streams/v1/index.json":
            self._json(index)
        elif p == "/stall/streams/v1/images.json":
            self._json(images)
        elif p.startswith("/stall/images/"):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", "1048576")
            self.end_headers()
            self.wfile.write(b"x")
            self.wfile.flush()
            time.sleep(600)
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True

httpd = S(("127.0.0.1", int(port)), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(crt, key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
open(ready, "w").close()
httpd.serve_forever()
EOF
    server=$!

    i=0
    while [ ! -e "${ready}" ] && [ "${i}" -lt 100 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    cert="$(jq -Rs . < "${crt}")"

    # Endless index: the daemon must give up long before the server is done.
    req="{\"source\":{\"type\":\"image\",\"mode\":\"pull\",\"protocol\":\"simplestreams\",\"server\":\"https://127.0.0.1:${port}/big\",\"alias\":\"x\",\"certificate\":${cert}}}"
    secreg_hyperve query --wait -X POST --data "${req}" /1.0/images >/dev/null 2>&1 || true

    i=0
    while [ ! -e "${work}/sent" ] && [ "${i}" -lt 300 ]; do
        sleep 0.1
        i=$((i + 1))
    done

    sent="$(cat "${work}/sent" 2>/dev/null || echo 268435456)"
    echo "==> image_server_replies: the daemon took ${sent} bytes of index"
    if [ "${sent}" -gt 134217728 ]; then
        echo "FAIL: the daemon read ${sent} bytes of index from an image server" >&2
        rc=1
    fi

    # Stalled transfer: the download must be cancelled once it has been idle for a minute.
    req="{\"source\":{\"type\":\"image\",\"mode\":\"pull\",\"protocol\":\"simplestreams\",\"server\":\"https://127.0.0.1:${port}/stall\",\"alias\":\"secreg/stall\",\"certificate\":${cert}}}"
    start="$(date +%s)"
    out="$(timeout 110 "${bin}" --force-local query --wait -X POST --data "${req}" /1.0/images 2>&1 || true)"
    elapsed=$(($(date +%s) - start))
    echo "==> image_server_replies: stalled download returned after ${elapsed}s"
    if [ "${elapsed}" -lt 30 ]; then
        echo "FAIL: the stalled download test did not reach the image transfer" >&2
        printf '  got: %s\n' "${out}" >&2
        rc=1
    elif [ "${elapsed}" -ge 105 ]; then
        echo "FAIL: a stalled image download was still running after ${elapsed}s" >&2
        rc=1
    fi

    kill "${server}" 2>/dev/null || true
    wait "${server}" 2>/dev/null || true

    # Give the daemon a moment to notice the closed connection on the pre-fix path.
    sleep 2
    secreg_assert_alive

    rm -rf "${work}"

    [ "${rc}" = "0" ]
}
