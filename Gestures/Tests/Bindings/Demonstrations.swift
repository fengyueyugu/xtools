import Foundation

/// Sample exactly the contacts and timing drawn on screen, then pass those frames through
/// the production C decoder and Rust recognizer. This never sends input to macOS.
func checkDemonstrationCadence() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("lessons.frames")
    var frames = ""
    var frameNumber = 0
    for (index, target) in TrackpadGesture.selectable.enumerated() {
        let duration = GestureLesson.demonstrationDuration
        let frameCount = Int(ceil(duration * 120))
        var previous = Set<Int>()
        for frame in 0...frameCount {
            let fraction = Double(frame) / Double(frameCount)
            let stamp = Double(index) * (duration + 1.5) + duration * fraction
            let down = target.demoTouches(at: fraction).enumerated().filter { $0.element.strength > 0 }
            let samples = down.map { id, touch in
                "\(id + 1),\(previous.contains(id) ? 4 : 3),\(id + 1),\(touch.position.x),\(touch.position.y)"
            }
            previous = Set(down.map(\.offset))
            frames += (["R", String(stamp), String(stamp), "0", String(frameNumber), String(samples.count)] + samples).joined(separator: " ") + "\n"
            frameNumber += 1
        }
    }
    try Data(frames.utf8).write(to: source)
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let run = Process()
    run.executableURL = URL(fileURLWithPath: "build/gesture-replay")
    run.arguments = ["--actions", "--patterns", String(TrackpadGesture.previewMask)]
    run.standardInput = input
    let output = Pipe()
    run.standardOutput = output
    try run.run()
    let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    run.waitUntilExit()
    let gestures = result.split(separator: "\n").compactMap { line -> TrackpadGesture? in
        let fields = line.split(separator: " ")
        guard fields.count >= 3, fields[0] == "F", let value = Int(fields[2]),
              let gesture = TrackpadGesture(rawValue: value), gesture.isFinal else { return nil }
        return gesture
    }
    let expected = TrackpadGesture.selectable.flatMap { gesture in
        gesture.singleTap.map { [$0, gesture] } ?? [gesture]
    }
    precondition(run.terminationStatus == 0 && gestures == expected,
                 "Demonstration velocities and contact durations must reproduce their intended gestures; decoded \(gestures)")
    print("All 25 demonstrations produce their advertised gesture through the hardware decoder and Rust recognizer")
}
