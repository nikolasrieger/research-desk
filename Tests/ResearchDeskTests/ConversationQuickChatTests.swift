import XCTest
@testable import ResearchDesk

final class ConversationQuickChatTests: XCTestCase {
    @MainActor
    func testSideAnswerUsesIsolatedTextOnlySessionWithoutChangingMainChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("side-question-fixture")
        let fixture = #"""
#!/usr/bin/python3
import json,sys,os,pathlib
assert sys.argv[sys.argv.index('--tools')+1] == ''
assert '--no-session-persistence' in sys.argv
assert '--resume' not in sys.argv
assert sys.argv[sys.argv.index('--model')+1] == 'haiku'
e=json.loads(sys.stdin.readline())
payload=json.loads(e['message']['content'])
assert payload=={'question':'Why that choice?'}
path=sys.argv[sys.argv.index('--system-prompt-file')+1]
assert os.stat(path).st_mode & 0o777 == 0o600
context=open(path).read()
assert '__SYSTEM_PROMPT_DYNAMIC_BOUNDARY__' in context
assert 'Why that choice?' not in context
conversation=json.loads(next(line for line in context.splitlines() if line.startswith('{')))
assert conversation['turns'][0]['instruction']=='Use the small model'
assert conversation['turns'][0]['answer']=='It fits the budget'
pathlib.Path(sys.argv[0]+'.prompt-path').write_text(path)
print(json.dumps({'type':'assistant','message':{'usage':{'input_tokens':8,'cache_read_input_tokens':100,'cache_creation_input_tokens':5,'output_tokens':2}}}),flush=True)
print(json.dumps({'type':'result','result':'It keeps latency and cost low. 🦔','usage':{'input_tokens':2,'cache_read_input_tokens':11445,'cache_creation_input_tokens':561,'output_tokens':4}}),flush=True)
"""#
        try fixture.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let session = BriefAgentModel(project: Project(name: "Test", path: root.path))
        session.replies = [.init(instruction: "Use the small model", markdown: "It fits the budget")]
        session.instruction = "Keep this unsent draft"
        let id = session.sessionID
        let context = try await session.sideQuestionContext()
        let chat = NoteQuickChat()
        defer { chat.cancel() }
        chat.question = "Why that choice?"
        chat.ask(request: try context.request(question: chat.question), executable: executable.path)
        let deadline = Date().addingTimeInterval(5)
        while chat.running && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(chat.answer, "It keeps latency and cost low. 🦔")
        XCTAssertTrue(chat.error.isEmpty, chat.error)
        XCTAssertEqual(session.sessionID, id)
        XCTAssertEqual(session.instruction, "Keep this unsent draft")
        XCTAssertEqual(session.replies.count, 1)
        XCTAssertFalse(session.running)
        XCTAssertEqual(chat.tokenUsage, .init(freshInput: 2, cachedInput: 11445, cacheWrite: 561, output: 4))
        let promptPath = try String(contentsOf: URL(fileURLWithPath: executable.path + ".prompt-path"), encoding: .utf8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: promptPath), "Temporary context must be removed after the answer")
    }

    @MainActor
    func testCancellingRemovesTemporaryContextAndIgnoresLateAnswer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("delayed-side-question")
        let fixture = #"""
#!/usr/bin/python3
import json,sys,pathlib,time
sys.stdin.readline()
path=sys.argv[sys.argv.index('--system-prompt-file')+1]
pathlib.Path(sys.argv[0]+'.prompt-path').write_text(path)
time.sleep(0.5)
print(json.dumps({'type':'result','result':'Late answer'}),flush=True)
"""#
        try fixture.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let context = ConversationQuestionContext(project: "/workspace", host: "", title: "Chat", turns: [])
        let chat = NoteQuickChat()
        chat.ask(request: try context.request(question: "Why?"), executable: executable.path)
        let marker = executable.path + ".prompt-path"
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: marker) && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let path = try String(contentsOfFile: marker, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        chat.cancel()
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(chat.running)
        XCTAssertTrue(chat.answer.isEmpty)
    }

    func testPromptIncludesEveryTurnWithoutTheNoteSelectionLimit() throws {
        let turns = (0..<65).map { ConversationQuestionContext.Turn(instruction: "Question \($0)", answer: String(repeating: "answer \($0) ", count: 400), incomplete: false) }
        let context = ConversationQuestionContext(project: "/workspace", host: "server", title: "Research", turns: turns)
        let request = try context.request(question: "What did we decide at the beginning?")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(request.message.utf8)) as? [String: String])
        XCTAssertEqual(payload, ["question": "What did we decide at the beginning?"])
        let line = try XCTUnwrap(request.systemPrompt.split(separator: "\n").first { $0.hasPrefix("{") })
        let encoded = Data(line.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ConversationQuestionContext.self, from: encoded), context)
        XCTAssertGreaterThan(encoded.count, 100_000)
    }

    func testCachePrefixIsDeterministicAndIndependentOfQuestion() throws {
        let turn = ConversationQuestionContext.Turn(instruction: "Use a small model", answer: "Low latency", incomplete: false)
        let context = ConversationQuestionContext(project: "/workspace", host: "", title: "Models", turns: [turn])
        let first = try context.request(question: "Why?")
        let second = try context.request(question: "How much faster?")
        XCTAssertEqual(first.systemPrompt, second.systemPrompt)
        XCTAssertNotEqual(first.message, second.message)
        XCTAssertEqual(first.systemPrompt.components(separatedBy: ConversationSideQuestionRequest.cacheBoundary).count, 2)
        for _ in 0..<20 { XCTAssertEqual(try context.request(question: "Why?").systemPrompt, first.systemPrompt) }
        let changed = ConversationQuestionContext(project: context.project, host: context.host, title: context.title,
                                                  turns: [turn, .init(instruction: "New context", answer: "Updated", incomplete: false)])
        XCTAssertNotEqual(try changed.request(question: "Why?").systemPrompt, first.systemPrompt)
    }

    func testFullHistoryAndVisibleSuffixMergeWithoutRepeatingOrLosingText() {
        let history = (0..<60).map { ConversationQuestionContext.Turn(instruction: "Q\($0)", answer: "Answer \($0)", incomplete: false) }
        let latest = ConversationQuestionContext.Turn(instruction: "Latest", answer: "New answer", incomplete: false)
        XCTAssertEqual(ConversationQuestionContext.merge(history: history, live: Array(history.suffix(40)) + [latest], active: nil), history + [latest])
        let shortened = ConversationQuestionContext.Turn(instruction: "Q59", answer: "Answer", incomplete: false)
        XCTAssertEqual(ConversationQuestionContext.merge(history: history, live: [shortened], active: nil), history)
    }

    func testActiveTurnPreservesSavedPartialAnswer() {
        let completed = ConversationQuestionContext.Turn(instruction: "Earlier", answer: "Finished", incomplete: false)
        let partial = ConversationQuestionContext.Turn(instruction: "Now", answer: "Work so far", incomplete: true)
        let active = ConversationQuestionContext.Turn(instruction: "Now", answer: "", incomplete: true)
        XCTAssertEqual(ConversationQuestionContext.merge(history: [completed, partial], live: [completed], active: active), [completed, partial])
    }

    func testFullHistoryReaderKeepsOlderAndLongMessages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("projects/workspace"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        var events: [String] = []
        let long = String(repeating: "x", count: 160_001)
        for index in 0..<55 {
            let question = index == 0 ? long : "Question \(index)"
            let answer = index == 0 ? long : "Answer \(index)"
            for event: [String: Any] in [
                ["type": "user", "message": ["content": question]],
                ["type": "assistant", "message": ["id": "m\(index)", "stop_reason": "end_turn", "content": [["type": "text", "text": answer]]]]
            ] {
                events.append(String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self))
            }
            if index == 0 {
                // The first exchange must survive even beyond the display reader's 8 MB tail.
                let padding: [String: Any] = ["type": "system", "padding": String(repeating: " ", count: 8_100_000)]
                events.append(String(decoding: try JSONSerialization.data(withJSONObject: padding), as: UTF8.self))
            }
        }
        try events.joined(separator: "\n").write(to: root.appendingPathComponent("projects/workspace/\(id).jsonl"), atomically: true, encoding: .utf8)
        for full in [false, true] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", BriefHistory.script, id] + (full ? ["--full"] : [])
            var environment = ProcessInfo.processInfo.environment
            environment["CLAUDE_CONFIG_DIR"] = root.path
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            let records = try JSONDecoder().decode([BriefHistory.Record].self, from: data)
            XCTAssertEqual(records.count, full ? 55 : 40)
            if full { XCTAssertEqual(records.first?.instruction, long); XCTAssertEqual(records.first?.markdown, long) }
        }
    }
}
