test_oidc() {
    ensure_import_testimage

    # shellcheck disable=2153
    ensure_has_localhost_remote "${HYPERVE_ADDR}"

    # Setup OIDC
    spawn_oidc
    hyperve config set "oidc.issuer=http://127.0.0.1:$(cat "${TEST_DIR}/oidc.port")/"
    hyperve config set "oidc.client.id=device"

    BROWSER=curl hyperve remote add --accept-certificate oidc "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info oidc: | grep ^auth_user_name | sed "s/.*: //g")" = "unknown" ]
    hyperve remote remove oidc

    set_oidc test-user

    BROWSER=curl hyperve remote add --accept-certificate oidc "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info oidc: | grep ^auth_user_name | sed "s/.*: //g")" = "test-user" ]
    hyperve remote remove oidc

    # Opaque access tokens are validated through the ID token
    hyperve config set "oidc.client.id=device-opaque"
    BROWSER=curl hyperve remote add --accept-certificate oidc "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info oidc: | grep ^auth_user_name | sed "s/.*: //g")" = "test-user" ]
    hyperve remote remove oidc

    # Opaque access tokens are rejected when an audience is configured
    hyperve config set "oidc.audience=hyperve"
    ! BROWSER=curl hyperve remote add --accept-certificate oidc "${HYPERVE_ADDR}" --auth-type oidc || false
    hyperve remote remove oidc 2>/dev/null || true
    hyperve config unset "oidc.audience"

    # Cleanup OIDC
    kill_oidc
    hyperve config unset oidc.issuer
    hyperve config unset oidc.client.id
}
