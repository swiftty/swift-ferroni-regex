#!/usr/bin/env bash
#
# Rewrites the CFerroni binary target in Package.swift.
#
#   scripts/set-binary-target-url.sh <url> <checksum> [Package.swift]
#   scripts/set-binary-target-url.sh --local [Package.swift]
#   scripts/set-binary-target-url.sh --path <artifact> [Package.swift]
#
# The first form points the binary target at an artifact hosted on GitHub
# Releases (release-artifactbundle.yml does this automatically). --local
# switches back to the checked-in Artifacts/CFerroni.xcframework; --path takes
# any local XCFramework or artifact bundle, such as
# Artifacts/CFerroni.artifactbundle.

set -euo pipefail

usage() {
    cat >&2 <<'EOF'
usage: scripts/set-binary-target-url.sh <url> <checksum> [Package.swift]
       scripts/set-binary-target-url.sh --local [Package.swift]
       scripts/set-binary-target-url.sh --path <artifact> [Package.swift]

  <url>       https URL of the released artifact zip
  <checksum>  SwiftPM checksum (SHA-256 of the zip, 64 lowercase hex chars)
  --local     use Artifacts/CFerroni.xcframework instead of a release
  --path      use the given local XCFramework or artifact bundle
EOF
    exit "${1:-0}"
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage 0
fi

if [ "${1:-}" = "--local" ]; then
    MODE=path
    ARTIFACT="Artifacts/CFerroni.xcframework"
    PACKAGE="${2:-Package.swift}"
elif [ "${1:-}" = "--path" ]; then
    if [ $# -lt 2 ]; then
        usage 1
    fi
    MODE=path
    ARTIFACT="$2"
    PACKAGE="${3:-Package.swift}"
elif [ $# -ge 2 ]; then
    MODE=url
    URL="$1"
    CHECKSUM="$2"
    PACKAGE="${3:-Package.swift}"
else
    usage 1
fi

if [ "$MODE" = url ]; then
    case "$URL" in
        https://*) ;;
        *)
            echo "error: url must start with https:// (got '$URL')" >&2
            exit 1
            ;;
    esac
    if ! printf '%s' "$CHECKSUM" | grep -Eq '^[0-9a-f]{64}$'; then
        echo "error: checksum must be 64 lowercase hex characters (got '$CHECKSUM')" >&2
        exit 1
    fi
fi

if [ ! -f "$PACKAGE" ]; then
    echo "error: $PACKAGE not found" >&2
    exit 1
fi

tmp="$(mktemp "${TMPDIR:-/tmp}/set-binary-target.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

# Rewrites the first CFerroni .binaryTarget(...) block. Lines are buffered
# only long enough to confirm the block belongs to CFerroni, so everything
# else is copied through unchanged.
if ! awk -v mode="$MODE" -v artifact="${ARTIFACT:-}" -v url="${URL:-}" -v checksum="${CHECKSUM:-}" '
    function flush_buffer(   i) {
        for (i = 1; i <= buffered; i++) print buffer[i]
        buffered = 0
    }
    function start_block(line) {
        indent = line
        sub(/[^ \t].*/, "", indent)
        buffer[++buffered] = line
        state = 1
    }
    BEGIN { state = 0; buffered = 0; found = 0 }
    {
        if (state == 2) {
            if (index($0, indent "),") == 1) {
                print indent ".binaryTarget("
                if (mode == "url") {
                    print indent "    name: \"CFerroni\","
                    print indent "    url: \"" url "\","
                    print indent "    checksum: \"" checksum "\""
                } else {
                    print indent "    name: \"CFerroni\","
                    print indent "    path: \"" artifact "\""
                }
                rest = substr($0, length(indent "),") + 1)
                printf "%s%s\n", indent "),", rest
                found = 1
                state = 0
            }
            next
        }
        if (state == 1) {
            if ($0 ~ /^[ \t]*name:[ \t]*"CFerroni",[ \t]*$/) {
                state = 2
                next
            }
            flush_buffer()
            state = 0
        }
        if (state == 0) {
            if (!found && $0 ~ /^[ \t]*\.binaryTarget\([ \t]*$/) {
                start_block($0)
            } else {
                print
            }
        }
    }
    END { if (state != 0 || !found) exit 1 }
' "$PACKAGE" > "$tmp"; then
    echo "error: CFerroni binaryTarget not found in $PACKAGE" >&2
    exit 1
fi

if cmp -s "$PACKAGE" "$tmp"; then
    echo "$PACKAGE is already up to date"
else
    # Overwrite in place to keep the file mode; mv would replace it.
    cat "$tmp" > "$PACKAGE"
    echo "updated $PACKAGE ($MODE)"
fi
