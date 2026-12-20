import Foundation
import Testing

@testable import Trio

@MainActor private final class Taken {
    var urls: [URL] = []
}

@MainActor
@Suite("Tessera link inbox") struct TesseraLinkInboxTests {
    private func inbox(_ schemes: [String] = ["trio"]) -> TesseraLinkInbox {
        TesseraLinkInbox(schemes: { schemes })
    }

    @Test("A scheme no device answers is left alone") func testOtherScheme() {
        let inbox = inbox()
        #expect(inbox.offer(URL(string: "https://example.org")!) == false)
        #expect(inbox.hasPending == false)
    }

    @Test("A link with no listener waits") func testHeld() {
        let inbox = inbox()
        #expect(inbox.offer(URL(string: "trio://pump-session")!))
        #expect(inbox.hasPending)
    }

    @Test("A listener takes the link that waited") func testListenerTakesHeld() {
        let inbox = inbox()
        let taken = Taken()
        inbox.offer(URL(string: "trio://pump-session")!)

        inbox.listen { taken.urls.append($0) }

        #expect(taken.urls.map(\.absoluteString) == ["trio://pump-session"])
        #expect(inbox.hasPending == false)
    }

    @Test("A link reaches the listener once, not twice") func testOnce() {
        let inbox = inbox()
        let taken = Taken()
        inbox.listen { taken.urls.append($0) }

        inbox.offer(URL(string: "trio://pump-session")!)
        inbox.stopListening()
        inbox.listen { taken.urls.append($0) }

        #expect(taken.urls.count == 1)
    }

    @Test("The scheme is read without case") func testCase() {
        let inbox = inbox(["trio"])
        #expect(inbox.offer(URL(string: "TRIO://pump-session")!))
    }

    @Test("A discarded link is gone") func testDiscard() {
        let inbox = inbox()
        inbox.offer(URL(string: "trio://pump-session")!)

        inbox.discard()

        #expect(inbox.hasPending == false)
    }
}
