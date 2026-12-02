#!/bin/sh
set -eu
: "${APELIN_PACKAGE_DIR:?}" "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}" "${APELIN_BUILD_ID:?}" "${TMPDIR:?}"
: "${APELIN_PREFIX?}"
[ "$APELIN_BOOTSTRAP" = roothide ]
[ "$APELIN_ARCHITECTURE" = iphoneos-arm64e ]
source_dir=tools/cloud-engine-host
expected="$(awk '{print $1}' "${source_dir:?}/utun-snapshot.sha256")"
actual="$(sha256sum "${source_dir:?}/utun-snapshot.dylib" | awk '{print $1}')"
[ -n "$expected" ] && [ "$expected" = "$actual" ]
cloud_id="$(cat "${source_dir:?}/utun-snapshot-build-id.txt")"
[ -n "$cloud_id" ]
stage="$(mktemp -d "${TMPDIR:?}utunsnapshot.XXXXXX")"
trap 'rm -rf -- "${stage:?}"' EXIT
library="$stage$APELIN_PREFIX/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "${library:?}" "${stage:?}/DEBIAN"
cp "${source_dir:?}/utun-snapshot.dylib" "${library:?}/SRALockdownDiagnostic.dylib"
ldid -S "${library:?}/SRALockdownDiagnostic.dylib"
cat > "${library:?}/SRALockdownDiagnostic.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Filter</key><dict><key>Executables</key><array><string>nesessionmanager</string></array></dict></dict></plist>
PLIST
cat > "${stage:?}/DEBIAN/control" <<CONTROL
Package: com.xx.autosidestore.lockdiag
Name: SideStore Utun Snapshot (Temporary)
Version: 0.3.4
Architecture: $APELIN_ARCHITECTURE
Description: Up to eight serialized read-only current-process utun GET snapshots; no hooks or interface writes.
Maintainer: xx
Author: xx
Section: Development
Depends: firmware (>= 16.0), mobilesubstrate
CONTROL
find "$stage" -type d -exec chmod 0755 {} \;
find "$stage" -type f -exec chmod 0644 {} \;
chmod 0755 "${library:?}/SRALockdownDiagnostic.dylib"
printf 'Cloud marker: %s\nLocal packaging build: %s\nNo daemon restart is performed.\n' "$cloud_id" "$APELIN_BUILD_ID"
dpkg-deb -b --root-owner-group "${stage:?}" "${APELIN_PACKAGE_DIR:?}/"
