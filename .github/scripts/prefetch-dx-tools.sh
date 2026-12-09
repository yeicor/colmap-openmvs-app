#!/usr/bin/env bash
#
# Pre-download the external bundling tools that `dx bundle --desktop` fetches
# from GitHub at build time (linuxdeploy on Linux, NSIS + the WebView2
# bootstrapper on Windows).
#
# dx's own downloads use a single plain HTTP request with no retries, so one
# dropped connection fails the whole job.  Fetching them here (with retries)
# into dx's tools cache lets dx skip its download.  If this script fails to
# place a file exactly where dx expects it, dx simply downloads it itself, so
# the step is safe to keep best-effort.

set -euo pipefail

CURL=(curl -fsSL --retry 6 --retry-all-errors --retry-delay 5 --connect-timeout 30 --max-time 300)

case "$(uname -s)" in
    Linux*)
        DX_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/.dx"
        TOOLS_DIR="$DX_DATA/tools"
        mkdir -p "$TOOLS_DIR"

        case "$(uname -m)" in
            x86_64 | amd64)   ARCH="x86_64" ;;
            aarch64 | arm64)  ARCH="aarch64" ;;
            armv7l | armhf)   ARCH="armhf" ;;
            i686 | i386)      ARCH="i386" ;;
            *)
                echo "Unsupported architecture for linuxdeploy: $(uname -m); skipping prefetch"
                exit 0
                ;;
        esac

        TARGET="$TOOLS_DIR/linuxdeploy-${ARCH}.AppImage"
        if [ -x "$TARGET" ]; then
            echo "linuxdeploy already cached at $TARGET"
            exit 0
        fi

        echo "Prefetching linuxdeploy for $ARCH"
        "${CURL[@]}" -o "$TARGET.tmp" \
            "https://github.com/tauri-apps/binary-releases/releases/download/linuxdeploy/linuxdeploy-${ARCH}.AppImage"
        chmod +x "$TARGET.tmp"
        mv "$TARGET.tmp" "$TARGET"
        ;;

    MINGW* | MSYS* | CYGWIN*)
        TOOLS_DIR="$HOME/.dx/tools"
        mkdir -p "$TOOLS_DIR"

        if [ ! -f "$TOOLS_DIR/nsis-3.11/makensis.exe" ]; then
            echo "Prefetching NSIS 3.11"
            NSIS_ZIP="$TOOLS_DIR/nsis-3.11.zip"
            "${CURL[@]}" -o "$NSIS_ZIP" \
                "https://github.com/tauri-apps/binary-releases/releases/download/nsis-3.11/nsis-3.11.zip"
            EXPECTED_SHA1="EF7FF767E5CBD9EDD22ADD3A32C9B8F4500BB10D"
            if command -v sha1sum >/dev/null 2>&1; then
                ACTUAL_SHA1="$(sha1sum "$NSIS_ZIP" | awk '{ print toupper($1) }')"
            elif command -v shasum >/dev/null 2>&1; then
                ACTUAL_SHA1="$(shasum -a 1 "$NSIS_ZIP" | awk '{ print toupper($1) }')"
            else
                # Minimal Windows runners may have neither; Python is present.
                if command -v python3 >/dev/null 2>&1; then
                    PYTHON=python3
                else
                    PYTHON=python
                fi
                ACTUAL_SHA1="$("$PYTHON" -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1], "rb").read()).hexdigest().upper())' "$NSIS_ZIP")"
            fi
            if [ "$EXPECTED_SHA1" != "$ACTUAL_SHA1" ]; then
                echo "::error::NSIS checksum mismatch: expected $EXPECTED_SHA1, got $ACTUAL_SHA1"
                rm -f "$NSIS_ZIP"
                exit 1
            fi
            if command -v python3 >/dev/null 2>&1; then
                PYTHON=python3
            else
                PYTHON=python
            fi
            "$PYTHON" - "$NSIS_ZIP" "$TOOLS_DIR" <<'PY'
import sys
import zipfile

zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])
PY
            rm -f "$NSIS_ZIP"
        fi

        if [ ! -s "$TOOLS_DIR/MicrosoftEdgeWebview2Setup.exe" ]; then
            echo "Prefetching WebView2 bootstrapper"
            "${CURL[@]}" -o "$TOOLS_DIR/MicrosoftEdgeWebview2Setup.exe" \
                "https://go.microsoft.com/fwlink/p/?LinkId=2124703"
        fi
        ;;

    *)
        echo "No external bundling tools to prefetch on $(uname -s)"
        ;;
esac
