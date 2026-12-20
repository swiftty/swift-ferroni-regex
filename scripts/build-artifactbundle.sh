#!/usr/bin/env bash
#
# Builds the Rust C ABI library for each requested target and packages the
# results as a SwiftPM artifact bundle that Swift links against.
#
#   TARGETS="aarch64-apple-darwin x86_64-unknown-linux-gnu" \
#       VERSION=1.2.3 scripts/build-artifactbundle.sh
#
# TARGETS defaults to macOS (arm64), iOS (device + simulator, arm64) and
# Linux (x86_64 + arm64). The Rust standard library for each target must be
# installed (rustup target add); the script tries to add it when rustup is
# available.
#
# Unlike an XCFramework, an artifact bundle can carry non-Apple platforms
# (SE-0482), so this works from a Linux host without lipo or xcodebuild.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE_DIR="$ROOT/rust/ferroni-ffi"
HEADERS_DIR="$CRATE_DIR/include"
OUTPUT="$ROOT/Artifacts/CFerroni.artifactbundle"
VERSION="${VERSION:-0.0.0}"

if command -v cargo >/dev/null 2>&1; then
    CARGO=(cargo)
elif command -v mise >/dev/null 2>&1; then
    CARGO=(mise exec rust -- cargo)
else
    echo "error: cargo not found. Install Rust (https://rustup.rs) or mise." >&2
    exit 1
fi

if command -v rustup >/dev/null 2>&1; then
    RUSTUP=(rustup)
elif command -v mise >/dev/null 2>&1; then
    RUSTUP=(mise exec rust -- rustup)
else
    RUSTUP=()
fi

if ! command -v jq >/dev/null 2>&1; then
    echo "error: jq not found. Install jq (https://jqlang.github.io/jq/)." >&2
    exit 1
fi

TARGETS="${TARGETS:-aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu}"

# SwiftPM matches variants against Swift target triples, which spell some
# architectures differently from Rust (arm64 vs aarch64).
swift_triple_for() {
    case "$1" in
        aarch64-apple-darwin) echo arm64-apple-macosx ;;
        x86_64-apple-darwin) echo x86_64-apple-macosx ;;
        aarch64-apple-ios) echo arm64-apple-ios ;;
        aarch64-apple-ios-sim) echo arm64-apple-ios-simulator ;;
        x86_64-apple-ios) echo x86_64-apple-ios-simulator ;;
        # Linux and other targets already use Swift's spelling.
        *) echo "$1" ;;
    esac
}

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT/include" "$OUTPUT/lib"
cp "$HEADERS_DIR/ferroni_ffi.h" "$OUTPUT/include/"
cp "$HEADERS_DIR/module.modulemap" "$OUTPUT/include/"

variants=()
for target in $TARGETS; do
    if [ "${#RUSTUP[@]}" -gt 0 ]; then
        "${RUSTUP[@]}" target add "$target" >/dev/null 2>&1 || true
    fi
    echo "==> cargo build ($target)"
    "${CARGO[@]}" build --release --manifest-path "$CRATE_DIR/Cargo.toml" --target "$target"

    library="$CRATE_DIR/target/$target/release/libferroni_ffi.a"
    if [ ! -f "$library" ]; then
        echo "error: $library was not built" >&2
        exit 1
    fi
    name="libferroni_ffi-$target.a"
    cp "$library" "$OUTPUT/lib/$name"
    variants+=("$name|$(swift_triple_for "$target")")
done

echo "==> info.json"

variants_json="$(
    if [ "${#variants[@]}" -gt 0 ]; then
        printf '%s\n' "${variants[@]}"
    fi | jq -R -s '
        split("\n")
        | map(select(length > 0))
        | map(split("|") | {
            path: ("lib/" + .[0]),
            supportedTriples: [.[1]],
            staticLibraryMetadata: {
                headerPaths: ["include"],
                moduleMapPath: "include/module.modulemap"
            }
        })
    '
)"

jq -n --indent 4 --arg version "$VERSION" --argjson variants "$variants_json" '{
    schemaVersion: "1.2",
    artifacts: {
        CFerroni: {
            type: "staticLibrary",
            version: $version,
            variants: $variants
        }
    }
}' > "$OUTPUT/info.json"

echo "created $OUTPUT (version $VERSION)"
