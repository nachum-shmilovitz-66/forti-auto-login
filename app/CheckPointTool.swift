// Runs trac, Check Point's own command line tool, for the state of the VPN and for
// Connect and Disconnect in the menu, and reads Check Point's log. Kept apart from CheckPoint.swift on purpose: the
// code that reads the password starts no program (tests/run-tests.sh checks that).

import Foundation

enum CheckPointTool {
    // Check Point's own log; history() reads its end
    private static let historyPath = "/Library/Application Support/Checkpoint/Endpoint Connect/helpdesk.log"

    static var historyChanged: Date? {
        try? FileManager.default.attributesOfItem(atPath: historyPath)[.modificationDate] as? Date
    }

    static func history() -> String {
        guard let h = FileHandle(forReadingAtPath: historyPath) else { return "" }
        defer { h.closeFile() }
        let size = h.seekToEndOfFile()
        h.seek(toFileOffset: size > 32768 ? size - 32768 : 0)
        return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    }

    // stopped after `limit` seconds, so a stuck service cannot hang it forever; then the
    // output is empty
    static func run(_ args: [String], limit: TimeInterval = 20, done: @escaping (Bool, String) -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/Library/Application Support/Checkpoint/Endpoint Connect/trac")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        DispatchQueue.global(qos: .userInitiated).async {
            var out = "", ok = false
            do {
                try p.run()
                let stop = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
                out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                stop.cancel()
                if p.terminationReason == .uncaughtSignal { out = "" } else { ok = p.terminationStatus == 0 }
            } catch { out = error.localizedDescription }
            DispatchQueue.main.async { done(ok, out.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }
}
