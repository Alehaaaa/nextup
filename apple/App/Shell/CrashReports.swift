#if os(iOS)
import Foundation
import MetricKit
import NextupKit

/// Apple's own crash and hang reports (MetricKit). They arrive on a later launch, usually the next
/// one, and are saved next to the log as `crash-….json` with the full call stack.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReports()

    func start() {
        MXMetricManager.shared.add(self)
        save(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        save(payloads)
    }

    private func save(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let crashes = payload.crashDiagnostics ?? []
            let hangs = payload.hangDiagnostics ?? []
            guard !crashes.isEmpty || !hangs.isEmpty else { continue }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            let url = Log.folder.appendingPathComponent("crash-\(f.string(from: payload.timeStampEnd)).json")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? payload.jsonRepresentation().write(to: url)
            for crash in crashes {
                Log.error("Crash report saved (\(url.lastPathComponent)): \(crash.exceptionType.map { "exception \($0)" } ?? "") \(crash.signal.map { "signal \($0)" } ?? "") \(crash.terminationReason ?? "")", "crash")
            }
            if !hangs.isEmpty { Log.error("Hang report saved (\(url.lastPathComponent))", "crash") }
        }
    }
}
#endif
