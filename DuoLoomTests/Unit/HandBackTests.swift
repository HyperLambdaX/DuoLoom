import Testing
@testable import DuoLoom

@Suite("Wait after giving up the foreground")
struct HandBackTests {
    private let start = ContinuousClock.now

    private func readyAfter(_ handBack: HandBack) -> Duration {
        handBack.ready - start
    }

    @Test("The wait counts from the switch to the next app, not from hiding DuoLoom", arguments: [0, 5, 44, 120])
    func countsFromSwitch(milliseconds: Int) {
        var handBack = HandBack(start: start)
        let movedOn = handBack.appDidActivate(1, at: start + .milliseconds(milliseconds))
        #expect(!movedOn)
        #expect(readyAfter(handBack) == .milliseconds(milliseconds) + HandBack.settling)
    }

    @Test("Without a switch, or with a late one, the panel is shown at the limit")
    func limit() {
        var handBack = HandBack(start: start)
        #expect(readyAfter(handBack) == HandBack.limit)
        _ = handBack.appDidActivate(1, at: start + .milliseconds(190))
        #expect(readyAfter(handBack) == HandBack.limit)
    }

    @Test("Another app after the system's choice means the user moved on; the same app again does not")
    func movingOn() {
        var handBack = HandBack(start: start)
        let first = handBack.appDidActivate(1, at: start + .milliseconds(10))
        let repeated = handBack.appDidActivate(1, at: start + .milliseconds(30))
        #expect(!first)
        #expect(!repeated)
        #expect(readyAfter(handBack) == .milliseconds(10) + HandBack.settling)

        let second = handBack.appDidActivate(2, at: start + .milliseconds(40))
        #expect(second)
        #expect(readyAfter(handBack) == .milliseconds(40) + HandBack.settling)
    }
}
