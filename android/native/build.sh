#!/bin/bash
# Build from a pinned, dependency-free Apache-2.0 source tree. Skip the 1.3 GB of model blobs.
set -euo pipefail
cd "$(dirname "$0")/../.."
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
src="$PWD/build/tinyasr-$revision"
if [[ ! -d "$src" ]]; then
    mkdir -p build
    tmp=$(mktemp -d "$PWD/build/tiny.XXXXXX")
    git -C "$tmp" init -q
    git -C "$tmp" remote add origin https://github.com/dkaraush/tinyasr.git
    git -C "$tmp" fetch -q --filter=blob:none --depth=1 origin "$revision"
    git -C "$tmp" checkout -q "$revision" -- src include Cargo.toml LICENSE README.md
    mv "$tmp" "$src"
fi
# Verify the index and checkout, including files fetched on demand.
git -C "$src" diff --exit-code "$revision" -- src include Cargo.toml LICENSE README.md
test -z "$(git -C "$src" ls-files -o -- src include)"
test ! -e "$src/build.rs"
test ! -e "$src/.cargo"
# CI uses the same toolchain for the ordinary and isolated release jobs.
rust=1.101.0
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    export RUSTUP_TOOLCHAIN="$rust"
    rustup toolchain install "$rust" --profile minimal --no-self-update
fi
compiler=${RUSTC:-rustc}
"$compiler" --version
[[ $("$compiler" --version) == "rustc $rust "* ]] || { echo "Use Rust $rust" >&2; exit 1; }
compile() {
    cargo build --offline --release --features c-api --lib --manifest-path "$src/Cargo.toml" "$@"
}
case "$1" in
    macos)
        compile
        mkdir -p macos/.build/tiny
        cp "$src"/include/*.h "$src/target/release/libtinyasr.a" macos/.build/tiny/
        ;;
    android)
        target=aarch64-linux-android
        revision_ndk=29.0.14206865
        if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
            rustup target add --toolchain "$rust" "$target"
            ndk="$ANDROID_HOME/ndk/$revision_ndk"
        else
            ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$ANDROID_HOME/ndk/$revision_ndk}}
        fi
        version=$(awk -F' *= *' '/^Pkg.Revision/ { print $2 }' "$ndk/source.properties")
        [[ "$version" == "$revision_ndk" ]] || { echo "Use Android NDK $revision_ndk" >&2; exit 1; }
        case "$(uname)" in Darwin) host=darwin-x86_64;; Linux) host=linux-x86_64;; *) exit 2;; esac
        bin="$ndk/toolchains/llvm/prebuilt/$host/bin"
        cc="$bin/${target}26-clang"
        echo "Android NDK $version • ARM64 API 26"
        "$cc" --version
        compile --target "$target"
        out=android/app/build/tiny/arm64-v8a
        mkdir -p "$out"
        "$cc" \
          -shared -fPIC -O2 -fvisibility=hidden -Wl,-z,max-page-size=16384 -Wl,--no-undefined \
          -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-soname,libvoice_tiny.so -Wl,-s \
          -I"$src/include" -Iandroid/native/Sources/CTiny/include android/native/Sources/CTiny/CTiny.c android/native/jni.c \
          "$src/target/$target/release/libtinyasr.a" -ldl -lm -llog -o "$out/libvoice_tiny.so"
        so="$out/libvoice_tiny.so"
        "$bin/llvm-readelf" -h "$so" | grep -E 'Machine:.*AArch64'
        "$bin/llvm-readelf" -lW "$so" | awk '/ LOAD / { if ($NF != "0x4000") exit 1; found=1 } END { if (!found) exit 1 }'
        exports=$("$bin/llvm-nm" -D --defined-only "$so")
        for symbol in open decode close; do
            grep -q " T Java_io_github_ilyasyoy_voicedictation_offline_TinyNative_$symbol$" <<<"$exports"
        done
        shasum -a 256 "$so"
        ;;
    *) exit 2;;
esac
