#!/usr/bin/env bash
# Builds the Go module (github.com/Rohith295/waylingo-go) from this checkout.
#
#   go/build.sh bindings <out dir>            Go source, header and the module files
#   go/build.sh lib <rust target> <out dir>   the static library for one platform
#
# The Go generator (uniffi-bindgen-go) targets UniFFI 0.31 while the other bindings
# use 0.32, so the Go build pins 0.31 for the length of the build only; Cargo.toml
# and Cargo.lock are restored afterwards. Waylingo's own code builds on both.
set -euo pipefail

UNIFFI_GO=0.31.0
BINDGEN_GO_TAG=v0.7.1+v0.31.0

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

# Go's name for a Rust target: lib/<GOOS>_<GOARCH>.
go_platform() {
  case "$1" in
    aarch64-apple-darwin) echo darwin_arm64 ;;
    x86_64-apple-darwin) echo darwin_amd64 ;;
    x86_64-unknown-linux-gnu) echo linux_amd64 ;;
    aarch64-unknown-linux-gnu) echo linux_arm64 ;;
    *) echo "unsupported target: $1" >&2; exit 2 ;;
  esac
}

pin_uniffi() {
  backup=$(mktemp -d)
  cp Cargo.lock crates/waylingo-ffi/Cargo.toml "$backup/"
  trap 'cp "$backup/Cargo.lock" Cargo.lock; cp "$backup/Cargo.toml" crates/waylingo-ffi/Cargo.toml' EXIT
  sed -i.bak -E "s/^uniffi = \{ version = \"[^\"]+\"/uniffi = { version = \"=$UNIFFI_GO\"/" \
    crates/waylingo-ffi/Cargo.toml
  rm crates/waylingo-ffi/Cargo.toml.bak
  grep -q "^uniffi = { version = \"=$UNIFFI_GO\"" crates/waylingo-ffi/Cargo.toml
}

# One crate type per build: with "lib" alongside "staticlib", rustc skips LTO and
# keeps LLVM bitcode in every object, which makes the archive five times larger.
build() {
  cargo rustc -p waylingo-ffi --release --crate-type "$1" ${2:+--target "$2"}
}

case "${1:-}" in
  bindings)
    out=${2:?out dir}
    mkdir -p "$out"
    pin_uniffi
    command -v uniffi-bindgen-go >/dev/null || cargo install uniffi-bindgen-go --locked \
      --git https://github.com/NordSecurity/uniffi-bindgen-go --tag "$BINDGEN_GO_TAG"
    # The generator reads the binding metadata from a shared library.
    build cdylib
    for lib in target/release/libwaylingo_ffi.so target/release/libwaylingo_ffi.dylib; do
      [ -f "$lib" ] && break
    done
    gen=$(mktemp -d)
    uniffi-bindgen-go "$lib" --out-dir "$gen"
    cp "$gen/waylingo/waylingo.go" "$gen/waylingo/waylingo.h" "$out/"
    cp go/module/* LICENSE-MIT LICENSE-APACHE "$out/"
    ;;
  lib)
    target=${2:?rust target}
    out=${3:?out dir}
    pin_uniffi
    build staticlib "$target"
    dest="$out/lib/$(go_platform "$target")"
    mkdir -p "$dest"
    cp "target/$target/release/libwaylingo_ffi.a" "$dest/"
    # Rust's prebuilt standard library carries LLVM bitcode sections, and cgo
    # refuses ELF archives that contain them ("disallowed LTO section .llvmbc").
    # The machine code is all there; only the bitcode goes.
    case "$target" in
      *-linux-*) objcopy --remove-section=.llvmbc --remove-section=.llvmcmd "$dest/libwaylingo_ffi.a" ;;
    esac
    ;;
  *)
    sed -n '2,6p' "$0"
    exit 2
    ;;
esac
