#!/bin/sh
# Run on a macOS host with Xcode and an iPhoneOS SDK. No signing or installation.
set -eu
if [ "$(uname -s)" != Darwin ]; then
  echo 'Requires macOS with Xcode; no compatible local compiler is configured.' >&2
  exit 2
fi
command -v xcrun >/dev/null 2>&1
: "${TMPDIR:?}"
check_dir="$(mktemp -d "${TMPDIR:?}sra-delegate-check.XXXXXX")"
trap 'rm -rf -- "${check_dir:?}"' EXIT
xcrun --sdk macosx clang -fobjc-arc -fblocks -fobjc-exceptions -std=gnu11 -Wall -Wextra -Werror -framework Foundation tools/delegate-observer-tests.m -o "$check_dir/host-tests"
"$check_dir/host-tests"
xcrun --sdk macosx clang -std=gnu11 -Wall -Wextra -Werror tools/utun-boundary-tests.c -o "$check_dir/utun-boundary-tests"
"$check_dir/utun-boundary-tests"
xcrun --sdk macosx clang -std=gnu11 -Wall -Wextra -Werror tools/utun-boundary-adapter-tests.m -o "$check_dir/utun-adapter-tests"
"$check_dir/utun-adapter-tests"
for arch in arm64 arm64e; do
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -fobjc-arc -fblocks -std=gnu11 -Wall -Wextra -Werror '-DAPELIN_BUILD_ID="compile-check"' -c tools/utun-boundary-snapshot-entry.m -o "$check_dir/utun-snapshot-$arch.o"
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -std=gnu11 -Wall -Wextra -Werror -c tools/utun-boundary-scan.m -o "$check_dir/utun-scan-$arch.o"
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -std=gnu11 -Wall -Wextra -Werror -c tools/utun-boundary-adapter.m -o "$check_dir/utun-boundary-$arch.o"
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -fobjc-arc -fblocks -fobjc-exceptions -std=gnu11 -Wall -Wextra -Werror '-DAPELIN_BUILD_ID="compile-check"' -c Sources/SRALockdownDiagnostic.m -o "$check_dir/diagnostic-$arch.o"
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -fobjc-arc -fblocks -fobjc-exceptions -std=gnu11 -Wall -Wextra -Werror -c tools/delegate-observer-adapter.m -o "$check_dir/adapter-$arch.o"
  xcrun --sdk iphoneos clang -arch "$arch" -miphoneos-version-min=16.0 -fobjc-arc -fblocks -fobjc-exceptions -std=gnu11 -Wall -Wextra -Werror -framework Foundation tools/delegate-observer-tests.m -o "$check_dir/ios-tests-$arch"
done
