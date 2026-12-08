#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source Scripts/rust-env.sh
target="${CARGO_TARGET_DIR:-$PWD/build/gesture-core}"
mkdir -p build
"${CARGO:-cargo}" build --locked --release --manifest-path Gestures/Core/Cargo.toml --target-dir "$target"
xcrun clang -std=gnu11 -O2 -Wall -Wextra -Werror -fblocks Gestures/Tests/replay.c \
  "$target/release/libgesture_recognizer.a" -framework CoreFoundation -framework IOKit -framework Security \
  -o build/gesture-replay
python3 - <<'PY'
from pathlib import Path
import subprocess

binary = 'build/gesture-replay'
sample = Path('Gestures/Tests/four-tap.frames').read_text()
def kinds(data, args=()):
    run = subprocess.run([binary, *args], input=data, text=True, capture_output=True, check=True)
    return [int(f[2]) for l in run.stdout.splitlines() if (f := l.split())[0] == 'F' and int(f[2])]

assert kinds(sample) == [4,3], 'recorded double tap must be recognized exactly once'
assert kinds(sample, ['--actions']) == [4,3], 'fresh gesture must work in action mode'
# Starting in the middle of a held stroke requires a clean release before arming.
midstroke = [line for line in sample.splitlines() if line.startswith('R ')]
begin = next(i for i,l in enumerate(midstroke) if sum(s.split(',')[1] == '4' for s in l.split()[6:]) == 4)
assert kinds('\n'.join(midstroke[begin:])+'\n', ['--actions']) == [4]
# The helper emits only opted-in extra gestures in action mode.
swipe = """R 0 1 0 1 3 1,3,1,0.2,0.4 2,3,2,0.4,0.5 3,3,3,0.6,0.4
R 0.16 1.16 0 2 3 1,4,1,0.38,0.4 2,4,2,0.58,0.5 3,4,3,0.78,0.4
R 0.20 1.20 0 3 0
"""
assert kinds(swipe, ['--actions']) == []
assert kinds(swipe, ['--actions','--patterns',str(1 << 8)]) == [8]
assert kinds(swipe, ['--actions','--patterns',str(1 << 7)]) == []
print('Hardware decoder + Rust replay passed: exact double tap and clean capture-mode boundary')
PY
xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/GestureContext.swift Gestures/Tests/Focus/main.swift -o build/check-gesture-focus
build/check-gesture-focus

xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
  Gestures/Tests/Bindings/main.swift -o build/check-gesture-bindings
build/check-gesture-bindings

xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Screenshots/CaptureHotKey.swift Gestures/Tests/Recording/main.swift -o build/check-priority-recorder
build/check-priority-recorder

bash Gestures/Tests/ClickLifecycle/run.sh
