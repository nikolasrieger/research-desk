import Foundation

/// Askpass gives each SSH challenge its own response, without terminal focus or line discipline.
@MainActor final class SSHAuthentication: ObservableObject {
    @Published private(set) var prompt = ""
    @Published private(set) var waiting = false
    @Published private(set) var ended = false
    @Published private(set) var exitCode: Int32?
    @Published private(set) var output = ""
    private var process: Process?
    private var input: Pipe?
    private var reader: Task<Void, Never>?
    private var promptID: String?

    func start(host: String) {
        guard process == nil else { return }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let configuration: [String: Any] = ["executable": "/usr/bin/ssh", "arguments": Command.sshLoginArguments(host: host)]
        guard let data = try? JSONSerialization.data(withJSONObject: configuration), let config = String(data: data, encoding: .utf8) else { return }
        process.arguments = ["-u", "-c", Self.bridge, config]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        self.process = process; self.input = input
        do { try process.run() }
        catch { self.output = "Could not start SSH authentication."; ended = true; exitCode = -1; return }
        reader = Task { [weak self] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled else { return }
                    self?.receive(line)
                }
            } catch { }
            guard let self, !Task.isCancelled, !self.ended else { return }
            self.waiting = false; self.ended = true; self.exitCode = -1
            if self.output.isEmpty { self.output = "SSH authentication ended unexpectedly." }
        }
    }

    @discardableResult func send(_ response: String) -> Bool {
        guard waiting, let promptID, !response.isEmpty,
              !response.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let data = try? JSONSerialization.data(withJSONObject: ["id": promptID, "response": response]) else { return false }
        do { try input?.fileHandleForWriting.write(contentsOf: data + Data([10])) }
        catch { return false }
        waiting = false; self.promptID = nil
        return true
    }

    func stop() {
        reader?.cancel(); reader = nil
        try? input?.fileHandleForWriting.close()
        input = nil
        if process?.isRunning == true { process?.terminate() }
    }

    private func receive(_ line: String) {
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch event["type"] as? String {
        case "prompt":
            prompt = event["prompt"] as? String ?? "Password or verification code"
            promptID = event["id"] as? String
            waiting = true
        case "output":
            output = String((output + (event["text"] as? String ?? "")).suffix(8_000))
        case "exit":
            exitCode = (event["code"] as? NSNumber)?.int32Value ?? -1
            waiting = false; ended = true
        default: break
        }
    }

    // Private Unix socket and stdin carry responses only in memory. The helper file contains no credentials.
    nonisolated static let bridge = #"""
import json, os, signal, socket, subprocess, sys, tempfile, threading, uuid
config = json.loads(sys.argv[1])
lock = threading.Lock()
def emit(event):
    with lock:
        print(json.dumps(event), flush=True)
helper = '''#!/usr/bin/python3
import json, os, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.environ['RESEARCH_DESK_ASKPASS_SOCKET'])
s.sendall((json.dumps({'prompt': sys.argv[1] if len(sys.argv) > 1 else 'Password'}) + '\\n').encode())
f = s.makefile('rb')
line = f.readline(65536)
if not line:
    sys.exit(1)
response = json.loads(line)
sys.stdout.write(response['response'] + '\\n')
sys.stdout.flush()
'''
with tempfile.TemporaryDirectory(prefix='research-desk-auth-') as directory:
    os.chmod(directory, 0o700)
    path = os.path.join(directory, 'askpass')
    with open(path, 'w') as f:
        f.write(helper)
    os.chmod(path, 0o700)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(os.path.join(directory, 'socket'))
    os.chmod(os.path.join(directory, 'socket'), 0o600)
    server.listen(1)
    def challenges():
        while True:
            try:
                connection, _ = server.accept()
                with connection:
                    request = json.loads(connection.makefile('rb').readline(65536))
                    request_id = str(uuid.uuid4())
                    emit({'type': 'prompt', 'id': request_id, 'prompt': request['prompt']})
                    line = sys.stdin.readline()
                    if not line:
                        return
                    response = json.loads(line)
                    if response.get('id') != request_id:
                        return
                    connection.sendall((json.dumps({'response': response['response']}) + '\n').encode())
            except (OSError, ValueError, KeyError):
                return
    threading.Thread(target=challenges, daemon=True).start()
    environment = dict(os.environ, SSH_ASKPASS=path, SSH_ASKPASS_REQUIRE='force', DISPLAY='research-desk', RESEARCH_DESK_ASKPASS_SOCKET=server.getsockname())
    child = subprocess.Popen([config['executable']] + config['arguments'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=environment, start_new_session=True)
    def cancel(signum, frame):
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        raise SystemExit(1)
    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGINT, cancel)
    def output():
        while True:
            chunk = os.read(child.stdout.fileno(), 4096)
            if not chunk:
                return
            emit({'type': 'output', 'text': chunk.decode('utf-8', errors='replace')})
    output_thread = threading.Thread(target=output, daemon=True)
    output_thread.start()
    try:
        code = child.wait()
        output_thread.join(timeout=1)
        emit({'type': 'exit', 'code': code})
    finally:
        if child.poll() is None:
            child.terminate()
            child.wait()
        server.close()
"""#
}
