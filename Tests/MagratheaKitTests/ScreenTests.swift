#if os(macOS)
import Foundation
import Testing

@Test func screenLock() throws {
    // Give the real wrapper a private lock and no windows.
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Tools/screen.sh")
    let script = try String(contentsOf: source, encoding: .utf8)
    let isolated = script.replacing(#/(?m)^lock=.*$/#, with: "lock=$PWD/display.lock")
    try #require(isolated != script)
    try isolated.write(to: folder.appending(path: "screen.sh"), atomically: true, encoding: .utf8)
    let test = Process()
    test.currentDirectoryURL = folder
    test.executableURL = URL(filePath: "/bin/zsh")
    // It shows nothing, so a locked Mac mustn't hold it up.
    test.environment = ProcessInfo.processInfo.environment.merging(["LOCKED_OK": "1"]) { $1 }
    test.arguments = ["-c", """
        set -e
        mkdir display.lock
        touch -t 200001010000 display.lock
        zsh screen.sh zsh -c 'mkdir active && sleep 0.2 && rmdir active' & one=$!
        zsh screen.sh zsh -c 'mkdir active && sleep 0.2 && rmdir active' & two=$!
        ( sleep 8; kill $one $two 2>/dev/null ) & timer=$!
        trap 'kill $timer 2>/dev/null || true' EXIT
        wait $one
        wait $two
        [[ ! -d display.lock ]]
        mkdir display.lock
        echo 2000000000 > display.lock/pid
        result=0
        zsh screen.sh zsh -c 'echo 1 > display.lock/pid; exit 7' || result=$?
        [[ $result == 7 ]]
        [[ -f display.lock/pid && $(<display.lock/pid) == 1 ]]
        """]
    try test.run()
    test.waitUntilExit()
    #expect(test.terminationStatus == 0)
}
#endif
