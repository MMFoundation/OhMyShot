#!/bin/sh
# Run with sh. Tests the CLI and still writer without starting the hardware encoder.
set -eu
source_file=$(cd "$(dirname "$0")/.." && pwd)/encode-bench.swift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
export BENCH_DIR="$work"
# Run the fixture at the app's deployment target even when built on a newer host.
target="$(uname -m)-apple-macos${MACOSX_DEPLOYMENT_TARGET:-15.0}"

xcrun swiftc -target "$target" -parse-as-library -enable-testing -module-name Encoder -emit-module -emit-library \
    -o "$work/libEncoder.dylib" "$source_file"
cat > checks.swift <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
@testable import Encoder

if CommandLine.arguments.dropFirst().first == "check-still" {
    let directory = URL(filePath: FileManager.default.currentDirectoryPath)
    let image = CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    let still = directory.appending(path: "still.png")
    try Data("old".utf8).write(to: still)
    try writeStill(image, to: still)
    let source = CGImageSourceCreateWithURL(still as CFURL, nil)!
    precondition(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 8)
    let blocked = directory.appending(path: "blocked.png")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
    do {
        try writeStill(image, to: blocked)
        fatalError("Expected an error for an unwritable still")
    } catch {
        let contents = try FileManager.default.contentsOfDirectory(atPath: blocked.path)
        precondition(contents.isEmpty)
    }
    precondition(EncodeBench.frameCount(nil, default: 240) == 240)
    precondition(EncodeBench.frameCount("3", default: 5, fps: 60) == 180)
} else {
    await EncodeBench.main()
}
SWIFT
xcrun swiftc -target "$target" -I "$work" -L "$work" -lEncoder -o checks checks.swift
./checks check-still
usage=$(./checks)
for command in probe keys limits matrix realtime textrealtime quality; do
    printf '%s\n' "$usage" | grep -q "$command"
done
for command in matrix realtime textrealtime; do
    for count in 0 -1 bad 9223372036854775807 999999999999999999999; do
        status=0
        ./checks "$command" "$count" 2>error.txt || status=$?
        test "$status" -eq 64
        grep -q 'usage:' error.txt
    done
done
