#!/bin/sh
set -eu
: "${APELIN_PACKAGE_DIR:?}" "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}" "${APELIN_BUILD_ID:?}" "${TMPDIR:?}"
: "${APELIN_PREFIX?}"
[ "$APELIN_BOOTSTRAP" = roothide ] || { echo 'Only the reviewed roothide library is available' >&2; exit 1; }
[ "$APELIN_ARCHITECTURE" = iphoneos-arm64e ]
(cd tools/cloud-vpn-observer && shasum -a 256 -c SHA256SUMS)
cloud_id="$(cat tools/cloud-vpn-observer/build-id.txt)"
[ -n "$cloud_id" ]
stage="$(mktemp -d "${TMPDIR:?}vpnobserver.XXXXXX")"
trap 'rm -rf -- "${stage:?}"' EXIT
library="$stage$APELIN_PREFIX/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "$library" "$stage/DEBIAN"
cp tools/cloud-vpn-observer/SRALockdownDiagnostic.dylib "${library:?}/SRALockdownDiagnostic.dylib"
ldid -S "${library:?}/SRALockdownDiagnostic.dylib"
cat > "${library:?}/SRALockdownDiagnostic.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Filter</key><dict><key>Executables</key><array><string>nesessionmanager</string></array></dict></dict></plist>
PLIST
cat > "${stage:?}/DEBIAN/control" <<CONTROL
Package: com.xx.autosidestore.lockdiag
Name: SideStore VPN Delegate Observer (Temporary)
Version: 0.2.0
Architecture: $APELIN_ARCHITECTURE
Description: Temporary bounded read-only VPN delegate observation; does not change results.
Maintainer: xx
Author: xx
Section: Development
Depends: firmware (>= 16.0), mobilesubstrate
CONTROL
find "$stage" -type d -exec chmod 0755 {} \;
find "$stage" -type f -exec chmod 0644 {} \;
chmod 0755 "${library:?}/SRALockdownDiagnostic.dylib"
printf 'Cloud marker: %s\nLocal packaging build: %s\nNo daemon restart is performed.\n' "$cloud_id" "$APELIN_BUILD_ID"
dpkg-deb -b --root-owner-group "$stage" "$APELIN_PACKAGE_DIR/"
