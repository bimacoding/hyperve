#!/bin/bash
# Build per-architecture HyperVE client MSI installers.
set -eu

VERSION="${VERSION:?VERSION must be set}"
here="$(dirname "$0")"
out="installers"

mkdir -p "${out}"
bash "${here}/make-license-rtf.sh" COPYING "${out}/license.rtf"
go run ./cmd/generate-catalogs po po/catalogs

build_one() {
    goarch="$1"
    wixarch="$2"
    name="$3"

    CGO_ENABLED=0 GOOS=windows GOARCH="${goarch}" go build -o "${out}/hyperve.exe" ./cmd/hyperve
    wix build -arch "${wixarch}" \
        -ext WixToolset.UI.wixext \
        -d Version="${VERSION}" \
        -d BinPath="${out}/hyperve.exe" \
        -d LicenseRtf="${out}/license.rtf" \
        -o "${out}/hyperve.windows.${name}.msi" \
        "${here}/hyperve.wxs"
}

build_one amd64 x64 x86_64
build_one arm64 arm64 aarch64

rm -f "${out}/hyperve.exe" "${out}/license.rtf"
