#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source Scripts/rust-env.sh
min_macos="${XTOOLS_MIN_MACOS:-${MACOSX_DEPLOYMENT_TARGET:-13.0}}"
target="${CARGO_TARGET_DIR:-$PWD/build/gesture-core-macos-${min_macos}}"
mkdir -p build
MACOSX_DEPLOYMENT_TARGET="$min_macos" "${CARGO:-cargo}" build --locked --release --manifest-path Gestures/Core/Cargo.toml --target-dir "$target"
xcrun clang -std=gnu11 -O2 -Wall -Wextra -Werror -fblocks "-mmacosx-version-min=${min_macos}" Gestures/Tests/replay.c \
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
# Soak the decoder without asking the user to close a real window. Every trace
# starts at a fresh hardware time and frame number; release phases are retained.
def shift(trace, iteration):
    output = []
    for row in trace.splitlines():
        if not row.startswith('R '):
            continue
        fields = row.split()
        fields[1] = str(float(fields[1]) + 2 * iteration)
        fields[2] = str(float(fields[2]) + 2 * iteration)
        fields[4] = str(int(fields[4]) + 100 * iteration)
        output.append(' '.join(fields))
    return '\n'.join(output)+'\n'
real20 = ''.join(shift(sample, i) for i in range(20))
assert kinds(real20, ['--actions']) == [4,3]*20
four_swipe = """R 0 1 0 1 4 1,3,1,0.1,0.4 2,3,2,0.3,0.5 3,3,3,0.5,0.4 4,3,4,0.7,0.5
R 0.15 1.15 0 2 4 1,4,1,0.3,0.4 2,4,2,0.5,0.5 3,4,3,0.7,0.4 4,4,4,0.9,0.5
R 0.20 1.20 0 3 0
"""
swipes20 = ''.join(shift(four_swipe, i) for i in range(20))
assert kinds(swipes20, ['--actions']) == []
assert kinds(swipes20, ['--actions','--patterns',str(1 << 12)]) == [12]*20
print('Hardware decoder + Rust replay passed: 20 repetitions of one captured four-finger double tap, zero double taps in 20 synthetic swipes, and clean capture-mode boundary')
PY
xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/GestureContext.swift Gestures/Tests/Focus/main.swift -o build/check-gesture-focus
build/check-gesture-focus

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift Gestures/GestureLearning.swift Gestures/GestureTestView.swift App/Settings/GestureBindingsView.swift \
  Gestures/Tests/Bindings/*.swift -o build/check-gesture-bindings
build/check-gesture-bindings

build/gesture-replay < Gestures/Tests/four-tap.frames > build/gesture-learning-replay.txt
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Gestures/GestureBindings.swift Gestures/GestureLearning.swift Gestures/GestureTestView.swift App/Settings/GestureBindingsView.swift \
  Gestures/Tests/Learning/main.swift -o build/check-gesture-learning-window
build/check-gesture-learning-window build/gesture-learning-replay.txt

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Screenshots/CaptureHotKey.swift Gestures/Tests/Recording/main.swift -o build/check-priority-recorder
build/check-priority-recorder

bash Gestures/Tests/ClickLifecycle/run.sh
