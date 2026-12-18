#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

INSTALL_APP=false
SKIP_BUILD=false

for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL_APP=true
            ;;
        --skip-build)
            SKIP_BUILD=true
            ;;
        -h|--help)
            echo "Usage: $0 [--install] [--skip-build]"
            exit 0
            ;;
        *)
            echo "error: unknown option '$arg'" >&2
            exit 1
            ;;
    esac
done

cd "${REPO_ROOT}"

ICON_SCRIPT="${REPO_ROOT}/Scripts/generate-icon.swift"
ICON_FILE="${REPO_ROOT}/Resources/AppIcon.icns"
INFO_PLIST="${REPO_ROOT}/Resources/Info.plist"
APP_BUNDLE="${REPO_ROOT}/build/Vane.app"
APP_EXECUTABLE="${APP_BUNDLE}/Contents/MacOS/Vane"

# 1. Ensure AppIcon.icns exists and is up to date
if [[ ! -f "${ICON_FILE}" || "${ICON_SCRIPT}" -nt "${ICON_FILE}" ]]; then
    echo "==> Generating Resources/AppIcon.icns..."
    swift "${ICON_SCRIPT}" "${ICON_FILE}"
fi

# 2. Build optimized arm64 Release binary
if [[ "${SKIP_BUILD}" == false ]]; then
    echo "==> Building Release arm64 binary (WMO, -O)..."
    swift build \
        -c release \
        --arch arm64 \
        --product Vane \
        -Xswiftc -O \
        -Xswiftc -whole-module-optimization
fi

BIN_DIR="$(swift build --show-bin-path -c release --arch arm64)"
BUILT_BINARY=""
if [[ -f "${BIN_DIR}/Vane" ]]; then
    BUILT_BINARY="${BIN_DIR}/Vane"
elif [[ -f "${BIN_DIR}/VaneApp" ]]; then
    BUILT_BINARY="${BIN_DIR}/VaneApp"
else
    echo "error: Release binary not found in ${BIN_DIR}" >&2
    exit 1
fi

# 3. Assemble build/Vane.app bundle
echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BUILT_BINARY}" "${APP_EXECUTABLE}"
chmod 755 "${APP_EXECUTABLE}"
strip -x "${APP_EXECUTABLE}"

cp "${INFO_PLIST}" "${APP_BUNDLE}/Contents/Info.plist"
plutil -lint "${APP_BUNDLE}/Contents/Info.plist" >/dev/null

cp "${ICON_FILE}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

# 4. Ad-hoc codesign and verify
echo "==> Ad-hoc codesigning ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

# 5. Binary & dependency sanity audit
echo "==> Verifying binary architecture and linked frameworks..."
file "${APP_EXECUTABLE}"
BINARY_BYTES="$(stat -f%z "${APP_EXECUTABLE}")"
BINARY_KB="$(awk "BEGIN { printf \"%.1f\", ${BINARY_BYTES}/1024 }")"
echo "    Stripped binary size: ${BINARY_KB} KB (${BINARY_BYTES} bytes)"

LINKED_LIBS="$(otool -L "${APP_EXECUTABLE}")"
if echo "${LINKED_LIBS}" | grep -Eqi '(SwiftUI|Combine|WebKit|Electron|/opt/homebrew|/usr/local)'; then
    echo "error: Forbidden dependency detected in otool -L output:" >&2
    echo "${LINKED_LIBS}" >&2
    exit 1
fi
echo "    otool -L check passed (zero SwiftUI/Combine/WebKit/third-party dylibs)"

# 6. Optional install to /Applications/Vane.app
if [[ "${INSTALL_APP}" == true ]]; then
    DEST_APP="/Applications/Vane.app"
    echo "==> Installing to ${DEST_APP}..."
    rm -rf "${DEST_APP}"
    ditto "${APP_BUNDLE}" "${DEST_APP}"
    codesign --verify --deep --strict "${DEST_APP}"
    echo "==> Installed ${DEST_APP} successfully."
else
    echo "==> Built ${APP_BUNDLE} successfully."
fi
