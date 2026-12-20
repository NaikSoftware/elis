import ElisBridge
import Foundation
import Testing

private func status(_ input: String) -> NSObject? {
    guard let pointer = elisCodexTerminalStatus(input) else { return nil }
    defer { free(pointer) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: pointer).utf8), options: .fragmentsAllowed)) as? NSObject
}

private func json(_ text: String) -> NSObject? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) as? NSObject
}

@Suite struct CodexTerminalBridgeTests {
    @Test func programReports() {
        #expect(status(#"{"restoredScreen":"• Working (4s • esc to interrupt)"}"#)
            == json(#"{"state":"working","status":{"status":"active","blink":true,"autoReset":false}}"#))
        #expect(status(#"{"restoredScreen":"› Ask Codex to do anything"}"#) == json("null"))
        #expect(status(#"{"programStatus":"state=working:app=codex"}"#)
            == json(#"{"state":"working","status":{"status":"active","blink":true,"autoReset":false}}"#))
        #expect(status(#"{"programStatus":"state=done:app=codex"}"#)
            == json(#"{"state":"done","status":{"status":"completed","blink":false,"autoReset":true}}"#))
        #expect(status(#"{"programStatus":"state=done:app=codex:id=worker"}"#) == json("null"))
        #expect(status(#"{"programStatus":"?"}"#) == json("null"))
    }

    @Test func transitions() {
        #expect(status(#"{"title":"⠋ work","previous":"ready"}"#)
            == json(#"{"state":"working","status":{"status":"active","blink":true,"autoReset":false}}"#))
        #expect(status(#"{"title":"[ ! ] Action Required | work","previous":"working"}"#)
            == json(#"{"state":"blocked","status":{"status":"blocked","blink":false,"autoReset":false}}"#))
        #expect(status(#"{"title":"work","previous":"working"}"#)
            == json(#"{"state":"ready","status":{"status":"completed","blink":false,"autoReset":true}}"#))
        #expect(status(#"{"title":"work"}"#) == json(#"{"state":"ready","status":null}"#))
        #expect(status(#"{"title":"⠙ work","previous":"working"}"#) == json(#"{"state":"working","status":null}"#))
        #expect(status("nonsense") == json("null"))
    }
}
