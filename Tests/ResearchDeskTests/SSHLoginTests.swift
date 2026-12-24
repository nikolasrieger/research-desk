import XCTest
@testable import ResearchDesk

final class SSHLoginTests: XCTestCase {
    func testRealOpenSSHAskpassUnlocksEncryptedKey() {
        let result = runBridgeTest("key")
        XCTAssertEqual(result.2, 0, result.1 + result.0)
        XCTAssertTrue(result.0.contains("verified 1"), result.0)
    }

    func testEachChallengeReceivesExactlyOneUnmodifiedResponse() {
        let result = runBridgeTest("multiple")
        XCTAssertEqual(result.2, 0, result.1 + result.0)
        XCTAssertTrue(result.0.contains("verified 2"), result.0)
    }

    private func runBridgeTest(_ mode: String) -> (String, String, Int32) {
        Command.run("/usr/bin/python3", ["-c", Self.harness, SSHAuthentication.bridge, mode], timeout: 25)
    }

    private static let harness = #"""
import json, os, select, subprocess, sys, tempfile
with tempfile.TemporaryDirectory(prefix='research-desk-auth-test-') as directory:
    if sys.argv[2] == 'key':
        key = os.path.join(directory, 'key')
        subprocess.run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', 'fixture passphrase', '-f', key], check=True)
        config = {'executable': '/usr/bin/ssh-keygen', 'arguments': ['-y', '-f', key]}
        responses = ['fixture passphrase']
    else:
        fixture = '''import os, subprocess
for prompt, expected in [('TOTP:', '001234'), ('Password:', ' päss word ')]:
    response = subprocess.check_output([os.environ['SSH_ASKPASS'], prompt]).decode('utf-8')
    if response != expected + '\\n':
        raise SystemExit(4)
'''
        config = {'executable': '/usr/bin/python3', 'arguments': ['-c', fixture]}
        responses = ['001234', ' päss word ']
    process = subprocess.Popen(['/usr/bin/python3', '-u', '-c', sys.argv[1], json.dumps(config)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    count = 0
    try:
        while True:
            ready, _, _ = select.select([process.stdout], [], [], 15)
            if not ready:
                raise RuntimeError('Authentication bridge timed out')
            line = process.stdout.readline()
            if not line:
                raise RuntimeError('Authentication bridge closed unexpectedly')
            event = json.loads(line)
            if event['type'] == 'prompt':
                assert event['prompt']
                process.stdin.write((json.dumps({'id': event['id'], 'response': responses[count]}) + '\n').encode())
                process.stdin.flush()
                count += 1
            elif event['type'] == 'exit':
                assert event['code'] == 0, 'Authentication failed: ' + str(event['code'])
                assert count == len(responses)
                print('verified', count)
                break
        process.wait(timeout=3)
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=3)
"""#
}
