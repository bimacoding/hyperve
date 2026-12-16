#!/bin/bash
# Build a universal HyperVE client PKG installer.
set -eu

VERSION="${VERSION:?VERSION must be set}"
here="$(dirname "$0")"
out="installers"
root="pkgroot"
res="pkgresources"

mkdir -p "${out}" "${root}/usr/local/bin" "${res}"
cp COPYING "${res}/LICENSE.txt"

go run ./cmd/generate-catalogs po po/catalogs
CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 go build -o hyperve.amd64 ./cmd/hyperve
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -o hyperve.arm64 ./cmd/hyperve
lipo -create -output "${root}/usr/local/bin/hyperve" hyperve.amd64 hyperve.arm64
chmod 0755 "${root}/usr/local/bin/hyperve"

pkgbuild --root "${root}" \
    --identifier org.linuxcontainers.hyperve \
    --version "${VERSION}" \
    --install-location / \
    hyperve-component.pkg

productbuild --distribution "${here}/distribution.xml" \
    --package-path . \
    --resources "${res}" \
    "${out}/hyperve.macos.pkg"

rm -rf hyperve.amd64 hyperve.arm64 hyperve-component.pkg "${root}" "${res}"
