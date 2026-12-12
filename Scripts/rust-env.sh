# Sourced by build.sh and test.sh to use a system Rust or the local development cache.
# GUI launches do not inherit the user's interactive shell path.
if ! command -v cargo >/dev/null 2>&1; then
    export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
fi
if ! command -v cargo >/dev/null 2>&1 && test -x "$HOME/Library/Caches/XToolsBuild/rust/bin/cargo"; then
    export PATH="$HOME/Library/Caches/XToolsBuild/rust/bin:$PATH"
fi
if ! command -v "${CARGO:-cargo}" >/dev/null 2>&1; then
    echo "构建手势识别器需要 Rust 1.85 或更高版本及 Cargo。" >&2
    exit 1
fi
