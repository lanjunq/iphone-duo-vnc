import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore
import RFBMockServer
import DuoVNCKit

@MainActor
final class StubOwner: OwnerAuthenticator {
    var answer: OwnerCheck
    var reasons: [String] = []
    /// Runs while the "prompt" is up, before the answer.
    var duringCheck: (() async -> Void)?

    init(_ answer: OwnerCheck) { self.answer = answer }

    func checkOwner(reason: String) async -> OwnerCheck {
        reasons.append(reason)
        await duringCheck?()
        return answer
    }
}

@MainActor
@Suite(.serialized) struct SavedPasswordTests {
    static let user = "example"
    static let password = "Ex4mple-pw!"

    /// A session logged in to the mock with a Mac account (type 30), connected and showing a picture.
    func connectedMacAccountSession() async -> (SessionController, MockRFBServer) {
        let config = smallMock(security: .macAccount(username: Self.user, password: Self.password))
        let c = SessionController(endpoint: .inProcess(config, credential: .macAccount(username: Self.user, password: Self.password)),
                                  reconnectPolicy: ReconnectPolicy(schedule: [0.05], maxAttempts: 5))
        let d = RecordingDelegate()
        c.delegate = d
        c.start()
        #expect(await waitUntil { d.updates > 0 })
        return (c, c.testInProcessServer!)
    }

    func keystrokes(_ text: String) -> [KeyEvent] {
        (text.unicodeScalars.map { $0.value } + [0xff0d]).flatMap { k in
            [KeyEvent(keysym: k, down: true), KeyEvent(keysym: k, down: false)]
        }
    }

    @Test func confirmedTypesThePasswordThenReturn() async {
        let (c, s) = await connectedMacAccountSession()
        let owner = StubOwner(.confirmed)
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .typed)
        #expect(owner.reasons == ["Type the login password on “Example Mac”"])
        let expected = keystrokes(Self.password)
        #expect(await waitUntil { keyEvents(s).count >= expected.count })
        #expect(keyEvents(s) == expected)
        #expect(!s.receivedEvents.contains { if case .cutText = $0 { return true } else { return false } })
        c.close()
    }

    @Test func refusedSendsNothing() async {
        let (c, s) = await connectedMacAccountSession()
        let owner = StubOwner(.refused)
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .notConfirmed)
        #expect(owner.reasons.count == 1)
        #expect(c.pacer.pendingCount == 0)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(keyEvents(s).isEmpty)
        c.close()
    }

    @Test func ownerCheckUnavailableFallsBackToManualEntry() async {
        let (c, s) = await connectedMacAccountSession()
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: StubOwner(.unavailable)) == .manualEntry)
        #expect(c.pacer.pendingCount == 0)
        #expect(keyEvents(s).isEmpty)
        c.close()
    }

    @Test func lockedOrNotConnectedAsksNothing() async {
        let (c, _) = await connectedMacAccountSession()
        c.setInputLocked(true)
        let owner = StubOwner(.confirmed)
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .notSent)
        c.close()
        let idle = SessionController(endpoint: .inProcess(smallMock(), credential: .macAccount(username: Self.user, password: Self.password)))
        #expect(await idle.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .notSent)
        #expect(owner.reasons.isEmpty)
    }

    @Test func lockedWhileThePromptIsUpSendsNothing() async {
        let (c, s) = await connectedMacAccountSession()
        let owner = StubOwner(.confirmed)
        owner.duringCheck = { c.setInputLocked(true) }
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .notSent)
        #expect(c.pacer.pendingCount == 0)
        #expect(keyEvents(s).isEmpty)
        c.close()
    }

    @Test func aSecondPressWhileThePromptIsUpIsIgnored() async {
        let (c, s) = await connectedMacAccountSession()
        let owner = StubOwner(.confirmed)
        var second: SavedPasswordResult?
        owner.duringCheck = {
            owner.duringCheck = nil
            second = await c.typeSavedPassword(macName: "Example Mac", authenticator: owner)
        }
        #expect(await c.typeSavedPassword(macName: "Example Mac", authenticator: owner) == .typed)
        #expect(second == .notConfirmed)
        #expect(owner.reasons.count == 1)
        let expected = keystrokes(Self.password)
        #expect(await waitUntil { keyEvents(s).count >= expected.count })
        #expect(keyEvents(s) == expected)                 // typed once
        c.close()
    }

    @Test func onlyAMacAccountPasswordIsTyped() async {
        let owner = StubOwner(.confirmed)
        let demo = SessionController(endpoint: .demo)
        #expect(await demo.typeSavedPassword(macName: "Demo Mac", authenticator: owner) == .manualEntry)
        let vncHost = SavedHost(displayName: "Example", host: "mac.example.invalid", authKind: .vncPassword)
        let vnc = SessionController(endpoint: .remote(host: vncHost, credential: .vncPassword("vnc-pw")))
        #expect(await vnc.typeSavedPassword(macName: "Example", authenticator: owner) == .manualEntry)
        #expect(owner.reasons.isEmpty)

        let macHost = SavedHost(displayName: "Example", host: "mac.example.invalid", username: Self.user, authKind: .macAccount)
        #expect(SavedPassword.loginPassword(of: .remote(host: macHost, credential: .macAccount(username: Self.user, password: "pw"))) == "pw")
        #expect(SavedPassword.loginPassword(of: .remote(host: macHost, credential: .macAccount(username: Self.user, password: ""))) == nil)
        #expect(SavedPassword.loginPassword(of: .remote(host: vncHost, credential: .vncPassword("vnc-pw"))) == nil)
        #expect(SavedPassword.loginPassword(of: .demo) == nil)
    }
}
