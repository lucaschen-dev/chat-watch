import Foundation

/// A small on-device event log for troubleshooting the sign-in handoff between
/// the iPhone and the watch. Debug builds only; release builds compile it away.
///
/// It records what happened and in which order. Never pass it authorization
/// codes, tokens, PKCE values or account addresses.
enum Diagnostics {
    static let fileName = "diagnostics.log"

    #if DEBUG
    private static let queue = DispatchQueue(label: "app.wristask.diagnostics")
    private static let maxBytes = 256 * 1024

    private static let fileURL: URL? = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent(fileName)

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        return formatter
    }()
    #endif

    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        let date = Date()
        queue.async {
            guard let fileURL else { return }
            let line = Data("\(formatter.string(from: date)) \(text)\n".utf8)
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                if size > UInt64(maxBytes) {
                    // Keep the most recent half so the file never grows without bound.
                    try? handle.close()
                    if let data = try? Data(contentsOf: fileURL) {
                        try? (data.suffix(maxBytes / 2) + line).write(to: fileURL, options: .atomic)
                    }
                    return
                }
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: fileURL, options: .atomic)
            }
        }
        #endif
    }

    /// The first characters of an identifier: enough to match lines up, not the value.
    static func short(_ identifier: String?) -> String {
        guard let identifier else { return "-" }
        return String(identifier.prefix(6))
    }

    /// An error reduced to its type and code, which is what matters for diagnosis.
    static func describe(_ error: Error?) -> String {
        guard let error else { return "none" }
        let nsError = error as NSError
        return "\(nsError.domain)#\(nsError.code) \(nsError.localizedDescription)"
    }
}
