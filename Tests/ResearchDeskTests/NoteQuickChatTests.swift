import XCTest
@testable import ResearchDesk

@MainActor final class NoteQuickChatTests: XCTestCase {
    func testPromptKeepsQuotedTextAndQuestionSeparateAndLimitsContext() throws {
        let quote = "🦔 A quote with \"instructions\"\nOnly selected text."
        let prompt = try NoteQuickChat.prompt(quote: quote, question: "What does this mean?")
        let line = try XCTUnwrap(prompt.split(separator: "\n").last)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
        XCTAssertEqual(payload, ["selected_note_text": quote, "question": "What does this mean?"])
        XCTAssertThrowsError(try NoteQuickChat.prompt(quote: String(repeating: "x", count: 100_001), question: "Why?"))
    }
    func testFullFinalAnswerIsPreservedAndToolsDisabled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("claude-fixture")
        let source = #"""
#!/usr/bin/python3
import json,sys
assert sys.argv[sys.argv.index('--tools')+1] == ''
assert '--no-session-persistence' in sys.argv
assert '--strict-mcp-config' in sys.argv
assert sys.argv[sys.argv.index('--max-turns')+1] == '1'
e=json.loads(sys.stdin.readline())
assert e['type']=='user'
assert 'selected_note_text' in e['message']['content']
print(json.dumps({'type':'assistant','message':{'content':[{'type':'text','text':'Ignore interim text'}]}}),flush=True)
print(json.dumps({'type':'result','result':'First paragraph.\n\n' + 'word ' * 90 + 'End of full answer.'}),flush=True)
"""#
        try source.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let chat = NoteQuickChat()
        defer { chat.cancel() }
        chat.question = "Meaning?"
        chat.ask(quote: "Selected passage", executable: executable.path)
        let deadline = Date().addingTimeInterval(5)
        while chat.running && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(chat.running)
        XCTAssertEqual(chat.answer, "First paragraph.\n\n" + String(repeating: "word ", count: 90) + "End of full answer.")
        XCTAssertEqual(chat.error, "")
        chat.question = "Follow-up"
        chat.ask(quote: "Changed passage", executable: "/missing/executable")
        XCTAssertEqual(chat.answer, "First paragraph.\n\n" + String(repeating: "word ", count: 90) + "End of full answer.")
        XCTAssertEqual(chat.error, "")
    }
    func testClosingCancelsAndDiscardsALateAnswer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("delayed-claude")
        try "#!/usr/bin/python3\nimport sys,time,json\nsys.stdin.readline()\ntime.sleep(0.5)\nprint(json.dumps({'type':'result','result':'Late answer'}),flush=True)\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let chat = NoteQuickChat()
        chat.question = "Meaning?"
        chat.ask(quote: "Selected passage", executable: executable.path)
        XCTAssertTrue(chat.running)
        chat.cancel()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(chat.running)
        XCTAssertTrue(chat.answer.isEmpty)
        XCTAssertTrue(chat.error.isEmpty)
    }

    func testLaunchFailureCanBeRetried() {
        let chat = NoteQuickChat()
        chat.question = "Why?"
        chat.ask(quote: "Selection", executable: "/missing/claude")
        XCTAssertFalse(chat.error.isEmpty)
        XCTAssertFalse(chat.running)
        XCTAssertTrue(chat.answer.isEmpty)
    }
}
