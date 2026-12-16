test_container_oci() {
    if [ -n "${HYPERVE_OFFLINE:-}" ]; then
        echo "==> SKIP: Skipping OCI tests as running offline"
        return
    fi

    ensure_has_localhost_remote "${HYPERVE_ADDR}"
    hyperve network create inct$$

    hyperve remote add docker https://docker.io --protocol=oci
    hyperve launch docker:hello-world --console --ephemeral --network=inct$$

    hyperve launch docker:caddy caddy --network=inct$$
    hyperve info caddy | grep -q RUNNING

    # The OCI image labels are exposed as image properties.
    hyperve config get caddy image.oci.version | grep -q .

    # The image environment is exported without being copied into the instance config.
    [ "$(hyperve config get caddy environment.CADDY_VERSION)" = "" ]
    hyperve exec caddy -- printenv CADDY_VERSION | grep -q .

    # Instance config overrides the image environment.
    hyperve config set caddy environment.CADDY_VERSION=custom
    [ "$(hyperve exec caddy -- printenv CADDY_VERSION)" = "custom" ]

    # Rebuilding keeps the overrides and exports the rest from the image.
    hyperve stop -f caddy
    hyperve rebuild docker:caddy caddy
    [ "$(hyperve config get caddy environment.CADDY_VERSION)" = "custom" ]
    [ "$(hyperve config get caddy environment.XDG_CONFIG_HOME)" = "" ]
    hyperve start caddy
    [ "$(hyperve exec caddy -- printenv CADDY_VERSION)" = "custom" ]
    hyperve exec caddy -- printenv XDG_CONFIG_HOME | grep -q .
    hyperve delete -f caddy

    # The entry point keys are populated from the image and follow it across rebuilds unless overridden.
    hyperve init docker:caddy caddy3 --network=inct$$
    [ "$(hyperve config get caddy3 oci.entrypoint)" != "" ]
    [ "$(hyperve config get caddy3 oci.uid)" = "0" ]
    entrypoint="$(hyperve config get caddy3 oci.entrypoint)"
    hyperve config set caddy3 oci.cwd=/tmp
    hyperve rebuild docker:hello-world caddy3
    [ "$(hyperve config get caddy3 oci.entrypoint)" = "/hello" ]
    [ "$(hyperve config get caddy3 oci.cwd)" = "/tmp" ]
    hyperve rebuild docker:caddy caddy3
    [ "$(hyperve config get caddy3 oci.entrypoint)" = "${entrypoint}" ]
    [ "$(hyperve config get caddy3 oci.cwd)" = "/tmp" ]
    hyperve delete -f caddy3

    # Starting a rebuilt instance that was never started must not take the daemon down.
    hyperve init docker:caddy caddy2 --network=inct$$
    hyperve rebuild docker:caddy caddy2
    hyperve start caddy2 || true
    hyperve list caddy2 --format csv -c n | grep -xF caddy2
    hyperve delete -f caddy2

    hyperve network delete inct$$
    hyperve remote remove docker
}
