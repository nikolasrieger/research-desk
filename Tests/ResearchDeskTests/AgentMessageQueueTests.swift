import XCTest
@testable import ResearchDesk

final class AgentMessageQueueTests: XCTestCase {
    private func fixture(_ source: String) throws -> (URL, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("agent")
        try ("#!/usr/bin/python3\n" + source).write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (root, executable.path)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Agent did not reach expected state")
    }

    @MainActor
    func testQueueRunsInOrderWithAttachmentsAndPreservesDraft() async throws {
        let (root, executable) = try fixture(#"""
import json,sys,time
def emit(e): print(json.dumps(e),flush=True)
for raw in sys.stdin:
    e=json.loads(raw)
    if e.get('type')=='control_request':
        emit({'type':'control_response','response':{'request_id':e['request_id'],'subtype':'success','response':{}}})
        emit({'type':'system','subtype':'init'})
    elif e.get('type')=='user':
        text=e['message']['content']
        time.sleep(0.1)
        emit({'type':'result','result':text.split('\n')[0]})
        with open('received.jsonl','a') as f: f.write(json.dumps(text)+'\n')
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Queue", path: root.path), executableOverride: executable)
        defer { chat.stop() }
        chat.instruction = "First"; chat.send()
        chat.instruction = "Second"; chat.attachments = [.init(label: "reference.txt", text: "Selected context")]; chat.send()
        chat.instruction = "Third"; chat.send()
        XCTAssertEqual(chat.queuedInstructions.map(\.text), ["Second", "Third"])
        XCTAssertEqual(chat.queuedInstructions.first?.attachments.count, 1)
        chat.instruction = "Unsent draft"
        chat.attachments = [.init(label: "draft.txt", text: "Keep me")]
        try await waitUntil { chat.replies.count == 3 && !chat.running }
        XCTAssertEqual(chat.replies.map(\.markdown), ["First", "Second", "Third"])
        XCTAssertTrue(chat.queuedInstructions.isEmpty)
        XCTAssertEqual(chat.instruction, "Unsent draft")
        XCTAssertEqual(chat.attachments.first?.label, "draft.txt")
        let received = try String(contentsOf: root.appendingPathComponent("received.jsonl"), encoding: .utf8)
        XCTAssertTrue(received.contains("Selected context"))
    }

    @MainActor
    func testFailedTurnPausesQueueUntilExplicitlyResumed() async throws {
        let (root, executable) = try fixture(#"""
import json,sys
def emit(e): print(json.dumps(e),flush=True)
for raw in sys.stdin:
    e=json.loads(raw)
    if e.get('type')=='control_request':
        emit({'type':'control_response','response':{'request_id':e['request_id'],'subtype':'success','response':{}}})
    elif e.get('type')=='user':
        text=e['message']['content']
        if text.startswith('Fail'): emit({'type':'result','is_error':True,'errors':['Test failure']})
        else: emit({'type':'result','result':'Recovered'})
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Queue", path: root.path), executableOverride: executable)
        defer { chat.stop() }
        chat.instruction = "Fail"; chat.send()
        chat.instruction = "Next"; chat.send()
        try await waitUntil { !chat.running }
        await Task.yield()
        XCTAssertEqual(chat.queuedInstructions.map(\.text), ["Next"])
        XCTAssertTrue(chat.interrupted)
        chat.sendNextQueuedInstruction()
        try await waitUntil { !chat.running && chat.replies.count == 1 }
        XCTAssertEqual(chat.current?.markdown, "Recovered")
        XCTAssertTrue(chat.queuedInstructions.isEmpty)
    }

    @MainActor
    func testCodexSteersActiveTurnAndQueueRunsAfterward() async throws {
        let (root, executable) = try fixture(#"""
import json,sys
def emit(e): print(json.dumps(e),flush=True)
turn=0
for raw in sys.stdin:
    e=json.loads(raw); m=e.get('method'); rid=e.get('id')
    if m=='initialize': emit({'id':rid,'result':{}})
    elif m=='model/list': emit({'id':rid,'result':{'data':[]}})
    elif m=='thread/start': emit({'id':rid,'result':{'thread':{'id':'queue-thread'}}})
    elif m=='turn/start':
        turn+=1
        emit({'id':rid,'result':{'turn':{'id':'turn-'+str(turn)}}})
        if turn>1: emit({'method':'turn/completed','params':{'threadId':'queue-thread','turn':{'status':'completed','items':[{'type':'agentMessage','text':'Queued answer'}]}}})
    elif m=='turn/steer':
        assert e['params']['expectedTurnId']=='turn-1'
        assert e['params']['input'][0]['text']=='Use this correction'
        emit({'id':rid,'result':{'turnId':'turn-1'}})
        emit({'method':'turn/completed','params':{'threadId':'queue-thread','turn':{'status':'completed','items':[{'type':'agentMessage','text':'Steered answer'}]}}})
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Steer", path: root.path), executableOverride: executable, agent: "codex", geminiTranscriptRoot: root.appendingPathComponent("archive"))
        defer { chat.stop() }
        chat.instruction = "Original request"; chat.send()
        chat.instruction = "Later request"; chat.send()
        try await waitUntil { chat.canSteer }
        chat.instruction = "Use this correction"; chat.steerCurrentTurn()
        chat.instruction = "Keep draft"
        try await waitUntil { !chat.running && chat.replies.count == 2 }
        XCTAssertEqual(chat.replies.map(\.markdown), ["Steered answer", "Queued answer"])
        XCTAssertTrue(chat.replies[0].instruction.contains("Use this correction"))
        XCTAssertEqual(chat.instruction, "Keep draft")
        XCTAssertTrue(chat.queuedInstructions.isEmpty)
    }

    @MainActor
    func testClaudeSteeringWaitsForInterruptedResultBeforeResuming() async throws {
        let (root, executable) = try fixture(#"""
import json,sys
def emit(e): print(json.dumps(e),flush=True)
for raw in sys.stdin:
    e=json.loads(raw)
    if e.get('type')=='control_request':
        subtype=e['request']['subtype']
        emit({'type':'control_response','response':{'request_id':e['request_id'],'subtype':'success','response':{}}})
        if subtype=='initialize': emit({'type':'system','subtype':'init'})
        elif subtype=='interrupt': emit({'type':'result','is_error':True,'errors':['Interrupted']})
    elif e.get('type')=='user':
        if e['message']['content'].startswith('Continue the current request with this steering update:'):
            assert 'Focus on tests' in e['message']['content']
            emit({'type':'result','result':'Steered Claude answer'})
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Steer", path: root.path), executableOverride: executable)
        defer { chat.stop() }
        chat.instruction = "Original request"; chat.send()
        try await waitUntil { chat.canSteer }
        chat.instruction = "Focus on tests"; chat.steerCurrentTurn()
        try await waitUntil { !chat.running && chat.replies.count == 1 }
        XCTAssertEqual(chat.current?.markdown, "Steered Claude answer")
        XCTAssertFalse(chat.interrupted)
        XCTAssertTrue(chat.error.isEmpty)
    }

    @MainActor
    func testGeminiSteeringCancelsThenResumesSameSession() async throws {
        let (root, executable) = try fixture(#"""
import json,sys
pending=None
def emit(e): print(json.dumps(dict(jsonrpc='2.0',**e)),flush=True)
for raw in sys.stdin:
    e=json.loads(raw); m=e.get('method'); rid=e.get('id'); p=e.get('params',{})
    if m=='initialize': emit({'id':rid,'result':{'protocolVersion':1,'agentCapabilities':{}}})
    elif m=='session/new': emit({'id':rid,'result':{'sessionId':'gemini-steer'}})
    elif m=='session/prompt':
        if p['prompt'][0]['text'].startswith('Continue the current request with this steering update:'):
            emit({'method':'session/update','params':{'sessionId':'gemini-steer','update':{'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'Steered Gemini answer'}}}})
            emit({'id':rid,'result':{'stopReason':'end_turn'}})
        else: pending=rid
    elif m=='session/cancel':
        assert p['sessionId']=='gemini-steer'
        emit({'id':pending,'result':{'stopReason':'cancelled'}})
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Steer", path: root.path), executableOverride: executable, agent: "gemini", geminiTranscriptRoot: root.appendingPathComponent("archive"))
        defer { chat.stop() }
        chat.instruction = "Original request"; chat.send()
        try await waitUntil { chat.canSteer }
        chat.instruction = "Focus on results"; chat.steerCurrentTurn()
        try await waitUntil { !chat.running && chat.replies.count == 1 }
        XCTAssertEqual(chat.current?.markdown, "Steered Gemini answer")
        XCTAssertEqual(chat.sessionID, "gemini-steer")
        XCTAssertTrue(chat.instruction.isEmpty)
        XCTAssertTrue(chat.error.isEmpty)
    }

    @MainActor
    func testRejectedCodexSteeringQueuesWithoutDisconnecting() async throws {
        let (root, executable) = try fixture(#"""
import json,sys
turn=0
def emit(e): print(json.dumps(e),flush=True)
def finish(text): emit({'method':'turn/completed','params':{'threadId':'reject-thread','turn':{'status':'completed','items':[{'type':'agentMessage','text':text}]}}})
for raw in sys.stdin:
    e=json.loads(raw); m=e.get('method'); rid=e.get('id')
    if m=='initialize': emit({'id':rid,'result':{}})
    elif m=='model/list': emit({'id':rid,'result':{'data':[]}})
    elif m=='thread/start': emit({'id':rid,'result':{'thread':{'id':'reject-thread'}}})
    elif m=='turn/start':
        turn+=1
        emit({'id':rid,'result':{'turn':{'id':'turn-'+str(turn)}}})
        if turn>1:
            assert e['params']['input'][0]['text']=='Correction'
            finish('Queued correction applied')
    elif m=='turn/steer':
        emit({'id':rid,'error':{'code':-32601,'message':'Unsupported method'}})
        finish('Original answer')
"""#)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = BriefAgentModel(project: Project(name: "Steer", path: root.path), executableOverride: executable, agent: "codex", geminiTranscriptRoot: root.appendingPathComponent("archive"))
        defer { chat.stop() }
        chat.instruction = "Original"; chat.send()
        try await waitUntil { chat.canSteer }
        chat.instruction = "Correction"; chat.steerCurrentTurn()
        try await waitUntil { !chat.running && chat.replies.count == 2 }
        XCTAssertEqual(chat.replies.map(\.markdown), ["Original answer", "Queued correction applied"])
        XCTAssertTrue(chat.queuedInstructions.isEmpty)
        XCTAssertTrue(chat.error.isEmpty)
        XCTAssertTrue(chat.steeringNotice.contains("queued instead"))
    }

    @MainActor
    func testLateSteeringErrorDoesNotEndTheCurrentTurn() {
        let chat = BriefAgentModel(project: Project(name: "Steer", path: "/tmp"), agent: "codex")
        chat.running = true
        chat.consumeCodex(["id": "rd-steer-expired", "error": ["code": -32601, "message": "Steering rejected"]])
        XCTAssertTrue(chat.running)
        XCTAssertTrue(chat.error.isEmpty)
    }

    @MainActor
    func testQueuedMessageCanBeRemovedWithoutChangingRunningTurn() {
        let chat = BriefAgentModel(project: Project(name: "Queue", path: "/tmp"))
        chat.running = true
        chat.instruction = "Queued"; chat.send()
        XCTAssertEqual(chat.queuedInstructions.count, 1)
        if let message = chat.queuedInstructions.first { chat.removeQueuedInstruction(message.id) }
        XCTAssertTrue(chat.queuedInstructions.isEmpty)
        XCTAssertTrue(chat.running)
    }
}
