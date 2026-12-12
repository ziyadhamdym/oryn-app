#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="${1:-$root/.build/oryn-rust}"
requested_arches="${2:-$(uname -m)}"
read -r -a arches <<< "$requested_arches"

cargo="${ORYN_CARGO:-}"
if [[ -z "$cargo" ]]; then
    cargo="$(command -v cargo || true)"
fi
if [[ -z "$cargo" ]]; then
    cargo="${CARGO_HOME:-$HOME/.cargo}/bin/cargo"
fi
if [[ ! -x "$cargo" ]]; then
    for tmp_rust in /private/tmp/oryn-rust* /tmp/oryn-rust*; do
        if [[ -x "$tmp_rust/cargo/bin/cargo" ]]; then
            cargo="$tmp_rust/cargo/bin/cargo"
            export CARGO_HOME="$tmp_rust/cargo"
            export RUSTUP_HOME="$tmp_rust/rustup"
            export PATH="$tmp_rust/cargo/bin:$PATH"
            break
        fi
    done
fi
if [[ ! -x "$cargo" ]]; then
    if [[ -f "$root/.build/oryn-rust/liboryn_recording_core.a" ]]; then
        mkdir -p "$output_dir"
        if [[ "$root/.build/oryn-rust/liboryn_recording_core.a" != "$output_dir/liboryn_recording_core.a" ]]; then
            cp -f "$root/.build/oryn-rust/liboryn_recording_core.a" "$output_dir/liboryn_recording_core.a"
        fi
        exit 0
    fi
    echo "error: Install Rust with rustup (https://rust-lang.org/tools/install/) or set ORYN_CARGO to the Cargo executable." >&2
    exit 1
fi

mkdir -p "$output_dir"
target_dir="$output_dir/cargo-target"
archives=()
for arch in "${arches[@]}"; do
    case "$arch" in
        arm64) target=aarch64-apple-darwin ;;
        x86_64) target=x86_64-apple-darwin ;;
        *)
            echo "error: Unsupported Oryn architecture: $arch" >&2
            exit 1
            ;;
    esac

    "$cargo" build --manifest-path "$root/Core/Cargo.toml" --locked --offline --release \
        --target "$target" --target-dir "$target_dir"
    archives+=("$target_dir/$target/release/liboryn_recording_core.a")
done

# Publish the completed archive atomically so a concurrent build never sees a partial file.
archive="$output_dir/liboryn_recording_core.a"
temporary_archive="$(mktemp "$archive.XXXXXX")"
trap 'rm -f "$temporary_archive"' EXIT
if [[ "${#archives[@]}" -eq 1 ]]; then
    cp "${archives[0]}" "$temporary_archive"
else
    xcrun lipo -create "${archives[@]}" -output "$temporary_archive"
fi
mv -f "$temporary_archive" "$archive"
