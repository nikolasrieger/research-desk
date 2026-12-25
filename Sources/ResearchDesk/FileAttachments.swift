import Foundation
import AppKit

/// Reads local or SSH files into prompt attachments.
enum FileAttachmentReader {
    static let perFileLimit = 200_000

    /// Returns an attachment, or a user-facing error.
    static func read(path: String, host: String?) -> Result<BriefAttachment, Error> {
        let data: Data
        let label: String
        if let host, !host.isEmpty {
            label = host + ":" + path
            let script = "import os,sys\np=os.path.abspath(os.path.expanduser(sys.argv[1]))\nlimit=int(sys.argv[2])\nif not os.path.isfile(p): sys.exit('Not a regular file: '+p)\nsys.stdout.buffer.write(open(p,'rb').read(limit+1))"
            let command = "python3 -c " + Command.shellQuote(script) + " " + Command.shellQuote(path) + " " + String(perFileLimit)
            let (output, error, status) = Command.sshData(host, command, maxOutput: perFileLimit + 1)
            guard status == 0 else { return .failure(ResearchError.message(error.isEmpty ? "Could not read \(path)" : error)) }
            data = output
        } else {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            label = url.path
            guard let handle = try? FileHandle(forReadingFrom: url),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                return .failure(ResearchError.message("Could not read \(url.path)"))
            }
            defer { try? handle.close() }
            data = (try? handle.read(upToCount: perFileLimit + 1)) ?? Data()
        }
        guard !data.contains(0) else { return .failure(ResearchError.message("\((label as NSString).lastPathComponent) looks binary; only text files can be attached.")) }
        let truncated = data.count > perFileLimit
        let body = String(decoding: data.prefix(perFileLimit), as: UTF8.self)
        let note = truncated ? "\n[Truncated to first \(perFileLimit / 1000) KB]" : ""
        return .success(BriefAttachment(label: label, text: body + note))
    }

    @MainActor static func chooseLocal(_ completion: @escaping @MainActor ([String]) -> Void) {
        let panel = DeskOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose files to attach as reference"
        panel.begin { response in completion(response == .OK ? panel.urls.map(\.path) : []) }
    }
}

extension Command {
    /// Like `ssh`, but returns raw bytes (no UTF-8 round trip or trimming).
    static func sshData(_ host: String, _ command: String, maxOutput: Int, timeout: TimeInterval = 30) -> (Data, String, Int32) {
        guard !host.hasPrefix("-"), host.range(of: #"^[a-zA-Z0-9._@-]+$"#, options: .regularExpression) != nil else {
            return (Data(), "Invalid SSH host", -1)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = sshArguments(host: host, command: command)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out; process.standardError = err
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return (Data(), error.localizedDescription, -1) }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let reader = DispatchQueue(label: "researchdesk.sshdata")
        let finished = DispatchSemaphore(value: 0)
        reader.async {
            while let chunk = try? out.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                if box.data.count < maxOutput { box.data.append(chunk) }
            }
            finished.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut { process.terminate(); return (Data(), "Timed out", -1) }
        finished.wait()
        let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile().prefix(20_000), encoding: .utf8) ?? ""
        return (box.data, stderr.trimmingCharacters(in: .whitespacesAndNewlines), process.terminationStatus)
    }
}
