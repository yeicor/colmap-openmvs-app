#!/usr/bin/env bash
#
# Install the Dioxus CLI (`dx`) version that matches the `dioxus` crate in
# Cargo.lock.
#
# `curl https://dioxus.dev/install.sh | bash` installs *whatever is latest* on
# every run.  That means a new dx release can silently break the build even
# though nothing changed in this repository, and the download is not retried.
# This script instead downloads the matching release asset from GitHub, verifies
# its checksum and retries transient network failures.  It only falls back to
# `install.sh` when the pinned release has no asset yet (e.g. Renovate landed a
# Cargo.lock bump before the corresponding dx release was published).
#
# Usage: .github/scripts/install-dx.sh [version]
#   version defaults to the `dioxus` crate version in Cargo.lock (no leading v).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VERSION="${1:-}"

if [ -z "$VERSION" ]; then
    VERSION="$(awk '
        /^name = "dioxus"$/ { in_dioxus = 1; next }
        in_dioxus && /^version = / {
            gsub(/[",]/, "", $3)
            print $3
            exit
        }
    ' "$REPO_ROOT/Cargo.lock")"
fi

if [ -z "$VERSION" ]; then
    echo "::error::Could not determine the dioxus version from Cargo.lock"
    exit 1
fi

TAG="v$VERSION"

case "$(uname -s)" in
    Linux*)                        PLATFORM="unknown-linux-gnu" ;;
    Darwin*)                       PLATFORM="apple-darwin" ;;
    MINGW* | MSYS* | CYGWIN*)      PLATFORM="pc-windows-msvc" ;;
    *)
        echo "::error::Unsupported operating system: $(uname -s)"
        exit 1
        ;;
esac

case "$(uname -m)" in
    x86_64 | amd64)   ARCH="x86_64" ;;
    aarch64 | arm64)  ARCH="aarch64" ;;
    *)
        echo "::error::Unsupported architecture: $(uname -m)"
        exit 1
        ;;
esac

ASSET="dx-${ARCH}-${PLATFORM}.zip"
BASE_URL="https://github.com/DioxusLabs/dioxus/releases/download/${TAG}"
CHECKSUM_URL="${BASE_URL}/dx-${ARCH}-${PLATFORM}.sha256"

CURL_RETRY=(
    --fail
    --silent
    --show-error
    --location
    --retry 6
    --retry-all-errors
    --retry-delay 5
    --connect-timeout 30
    --max-time 600
)

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/install-dx_XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

install_latest() {
    echo "::warning::No dx release asset for ${TAG}; falling back to the latest dx"
    local script="$TMP_DIR/install.sh"
    local attempt
    for attempt in 1 2 3; do
        if curl "${CURL_RETRY[@]}" -o "$script" https://dioxus.dev/install.sh; then
            DX_INSTALL="$HOME/.dx" bash "$script" && return 0
        fi
        echo "dx install.sh attempt ${attempt} failed; retrying..."
        sleep $((attempt * 10))
    done
    echo "::error::Could not install dx"
    return 1
}

echo "Installing dx ${TAG} (${ASSET})"
if ! curl "${CURL_RETRY[@]}" -o "$TMP_DIR/dx.zip" "${BASE_URL}/${ASSET}"; then
    install_latest
    "$HOME/.dx/bin/dx" --version || true
    exit 0
fi

if curl "${CURL_RETRY[@]}" -o "$TMP_DIR/dx.sha256" "$CHECKSUM_URL"; then
    # Some published checksum files use sha256sum's binary marker ("*asset").
    # Match the asset name with the marker and any CR stripped.
    EXPECTED="$(awk -v asset="$ASSET" '
        {
            name = $2
            sub(/^\*/, "", name)
            sub(/\r$/, "", name)
            if (name == asset) { print $1 }
        }
    ' "$TMP_DIR/dx.sha256")"
    if [ -z "$EXPECTED" ]; then
        echo "::error::Could not find ${ASSET} in the published checksum file"
        exit 1
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        ACTUAL="$(sha256sum "$TMP_DIR/dx.zip" | awk '{ print $1 }')"
    elif command -v shasum >/dev/null 2>&1; then
        ACTUAL="$(shasum -a 256 "$TMP_DIR/dx.zip" | awk '{ print $1 }')"
    else
        # Minimal Windows runners may have neither; Python is always present.
        if command -v python3 >/dev/null 2>&1; then
            PYTHON=python3
        else
            PYTHON=python
        fi
        ACTUAL="$("$PYTHON" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$TMP_DIR/dx.zip")"
    fi
    if [ "$EXPECTED" != "$ACTUAL" ]; then
        echo "::error::Checksum mismatch for ${ASSET}: expected ${EXPECTED}, got ${ACTUAL}"
        exit 1
    fi
    echo "Checksum verified"
else
    echo "::warning::Could not download the checksum for ${ASSET}; continuing without verification"
fi

if command -v unzip >/dev/null 2>&1; then
    unzip -oq "$TMP_DIR/dx.zip" -d "$TMP_DIR/extracted"
else
    # Windows runners and some minimal images have no unzip; fall back to Python.
    if command -v python3 >/dev/null 2>&1; then
        PYTHON=python3
    else
        PYTHON=python
    fi
    "$PYTHON" - "$TMP_DIR/dx.zip" "$TMP_DIR/extracted" <<'PY'
import sys
import zipfile

zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])
PY
fi

BIN="$(find "$TMP_DIR/extracted" -type f \( -name dx -o -name dx.exe \) | head -n 1)"
if [ -z "$BIN" ]; then
    echo "::error::The dx archive did not contain a dx binary"
    exit 1
fi

INSTALL_DIR="$HOME/.dx/bin"
mkdir -p "$INSTALL_DIR"
if [ "$PLATFORM" = "pc-windows-msvc" ]; then
    BIN_NAME="dx.exe"
else
    BIN_NAME="dx"
fi
cp "$BIN" "$INSTALL_DIR/$BIN_NAME"
chmod +x "$INSTALL_DIR/$BIN_NAME"

# The workflow invokes $HOME/.dx/bin/dx directly; also expose dx on PATH for
# anything that shells out to it.
if [ -n "${GITHUB_PATH:-}" ]; then
    if command -v cygpath >/dev/null 2>&1; then
        cygpath -w "$INSTALL_DIR" >> "$GITHUB_PATH"
    else
        echo "$INSTALL_DIR" >> "$GITHUB_PATH"
    fi
fi

# Ubuntu 22.04 ships glibc 2.35, but recent dx releases are built against
# 2.39. The binary only uses symbols available in 2.35, so lower the version
# recorded in the ELF headers. This is a no-op on binaries that do not need it.
if [ "$PLATFORM" = "unknown-linux-gnu" ]; then
    python3 - "$INSTALL_DIR/$BIN_NAME" <<'PY'
import sys

path = sys.argv[1]
with open(path, "rb") as f:
    data = bytearray(f.read())

old = bytes([0xB9, 0x91, 0x96, 0x06])  # GLIBC_2.39
new = bytes([0xB5, 0x91, 0x96, 0x06])  # GLIBC_2.35
idx = data.find(old)
if idx != -1:
    data[idx:idx + 4] = new
    marker = b"GLIBC_2.39\x00"
    idx2 = data.find(marker)
    if idx2 != -1:
        data[idx2:idx2 + len(marker)] = b"GLIBC_2.35\x00"
        with open(path, "wb") as f:
            f.write(data)
        print("Patched dx for glibc 2.35 compatibility")
PY
fi

"$INSTALL_DIR/$BIN_NAME" --version
