//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing
import UIKit

/// The floating window's card: what it says, who is on it, and that its Aura never stands still in the middle of a wave.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeCallWindowCardTests {
    private typealias Fixture = NativeCallScreen_Previews
    
    private let start = Date(timeIntervalSinceReferenceDate: 1000)
    
    // MARK: - What it shows
    
    @Test
    func aCallOfTwoShowsThePersonAndTheTime() {
        let card = card()
        
        #expect(card.person.userID == "@bob:matrix.org")
        #expect(card.person.name == "Mira Testova")
        #expect(card.line == .time(since: start))
        #expect(card.link == .live)
        #expect(!card.isMuted && !card.isRecording && card.others.isEmpty)
    }
    
    /// The assistant is on its card as anybody is: its name, its Peek and the ring of its voice.
    @Test
    func anAssistantHasItsNameItsPeekAndItsRing() {
        let assistant = "@assistant-olena:matrix.org"
        let content = card { state in
            state.scope = .assistant
            state.roomName = "Olena's assistant"
            state.party = .init(agents: [assistant], areOwn: true)
            state.participants = [Fixture.participant("@alice:matrix.org", isLocal: true),
                                  .init(id: "\(assistant):AGENT", userID: assistant, role: .agent, mediaState: .connected,
                                        isSpeaking: true, isAudioEnabled: false, isLocal: false, isVideoEnabled: false)]
        }
        
        #expect(content.person == .init(userID: assistant, name: "Olena's assistant"))
        #expect(AgentAvatar.fallback(contentID: assistant) == .peek)
        #expect(!content.isMuted && content.others.isEmpty)
        let drawn = NativeCallWindowCard(content: content, now: start, mediaProvider: nil)
        #expect(drawn.aura == .voice(userID: assistant))
    }
    
    @Test
    func beforeAnybodyAnswersTheRoomStandsForThem() {
        let card = card { state in
            state.callState = .ringing
            state.roomName = "Mira Testova"
            state.participants = [Fixture.participant("@alice:matrix.org", isLocal: true)]
        }
        
        #expect(card.person == .init(name: "Mira Testova"))
        #expect(card.line == .words(UntranslatedL10n.screenNativeCallStatusRinging))
    }
    
    /// A one-to-one call bears their name before their profile is read.
    @Test
    func aPersonIsNeverAMatrixID() {
        let direct = card { state in
            state.roomName = "Mira"
            state.memberProfiles = [:]
        }
        #expect(direct.person.name == "Mira")
        
        let group = card { state in
            group(&state, people: 3)
            state.memberProfiles = [:]
        }
        #expect(group.person.name == "Person1")
    }
    
    @Test(arguments: [true, false])
    func aLostConnectionIsSaidWhoseverItIs(isOurs: Bool) {
        let card = card { state in
            if isOurs {
                state.callState = .reconnecting
            } else {
                state.participants[1].isReconnecting = true
            }
        }
        
        #expect(card.link == .reconnecting)
        #expect(card.line == .words(isOurs ? UntranslatedL10n.screenNativeCallStatusReconnecting : UntranslatedL10n.screenNativeCallParticipantReconnecting))
    }
    
    @Test(arguments: [true, false])
    func aHoldIsSaidWhoseverItIs(isOurs: Bool) {
        let card = card { state in
            if isOurs {
                state.callState = .onHold
            } else {
                // Held, their microphone is off underneath: the hold says it.
                state.participants[1] = Fixture.participant("@bob:matrix.org", isMuted: true)
                state.participants[1].isOnHold = true
            }
        }
        
        #expect(card.link == .onHold)
        #expect(card.line == .words(UntranslatedL10n.screenNativeCallStatusOnHold))
        #expect(!card.isMuted)
    }
    
    @Test
    func theirMicrophoneAndTheRecordingAreShown() {
        let card = card { state in
            state.participants[1] = Fixture.participant("@bob:matrix.org", isMuted: true)
            state.isRecording = true
        }
        
        #expect(card.isMuted)
        #expect(card.isRecording)
        #expect(card.line == .time(since: start))
    }
    
    /// Until their media is here, a microphone that isn't on says nothing about them; an assistant's says nothing at all.
    @Test
    func onlySomebodyOnTheCallCanBeMuted() {
        func muted(role: NativeCallParticipant.Role, _ mediaState: NativeCallParticipant.MediaState) -> NativeCallWindowCard.Content {
            card { state in
                state.participants[1] = .init(id: "@bob:matrix.org:DEVICE", userID: "@bob:matrix.org", role: role, mediaState: mediaState,
                                              isSpeaking: false, isAudioEnabled: false, isLocal: false)
                if role == .agent {
                    state.scope = .assistant
                    state.party = .init(agents: ["@bob:matrix.org"], areOwn: true)
                }
            }
        }
        #expect(muted(role: .human, .connected).isMuted)
        
        let connecting = muted(role: .human, .connecting)
        #expect(!connecting.isMuted)
        #expect(connecting.line == .words(UntranslatedL10n.screenNativeCallParticipantConnecting))
        #expect(!muted(role: .human, .waitingForKeys).isMuted)
        
        let assistant = muted(role: .agent, .connected)
        #expect(assistant.person.userID == "@bob:matrix.org")
        #expect(!assistant.isMuted)
    }
    
    @Test
    func aloneInAGroupOneWaits() {
        let card = card { state in
            group(&state, people: 1)
            state.roomName = "Design team"
        }
        
        #expect(card.person == .init(name: "Design team"))
        #expect(card.line == .words(UntranslatedL10n.screenNativeCallStatusWaiting))
        #expect(!card.showsFaces)
    }
    
    @Test
    func aGroupShowsWhoeverHoldsTheStageAndTheRest() {
        let card = card { state in
            group(&state, people: 7)
            state.groupFocusUserID = "@person3:matrix.org"
        }
        
        #expect(card.person.userID == "@person3:matrix.org")
        #expect(card.others.map(\.userID) == [1, 2, 4, 5, 6].map { "@person\($0):matrix.org" }, "neither the stage nor oneself")
        #expect(card.faces.shown.count == 3)
        #expect(card.faces.more == 2)
        #expect(card.showsFaces)
    }
    
    @Test
    func aGroupWithOneOtherPersonShowsTheTime() {
        let card = card { group(&$0, people: 2) }
        
        #expect(card.person.userID == "@person1:matrix.org")
        #expect(!card.showsFaces)
        #expect(card.line == .time(since: start))
    }
    
    @Test
    func aGroupsConnectionOutranksItsFaces() {
        let card = card { state in
            group(&state, people: 4)
            state.callState = .reconnecting
        }
        
        #expect(!card.others.isEmpty)
        #expect(!card.showsFaces)
    }
    
    /// Under a picture lies the card of the person in it, so a camera that goes off doesn't change who is shown.
    @Test
    func theCardIsOfThePersonInThePicture() {
        let source = Fixture.videoSource(frame: 2)
        var state = state { state in
            group(&state, people: 4)
            state.groupFocusUserID = "@person1:matrix.org"
        }
        state.videoTiles = state.participants.map { .init(participant: $0, source: $0.userID == "@person2:matrix.org" ? source : nil) }
        
        #expect(state.windowContent.source == source)
        #expect(state.windowContent.card.person.userID == "@person2:matrix.org")
    }
    
    @Test(arguments: [(5.0, "0:05"), (724, "12:04"), (3723, "1:02:03"), (-3, "0:00")])
    func theTimeReadsAsTheCallScreensTimer(seconds: Double, text: String) {
        #expect(NativeCallWindowCard.time(since: start, now: start + seconds).filter { !$0.isWhitespace } == text)
    }
    
    /// A name gets smaller only where it is then whole; cut anyway, it keeps its size.
    @Test
    func aNameIsSmallerOnlyWhereItIsThenWhole() {
        func size(_ name: String, lines: Int = 1, smallest: CGFloat = 13) -> CGFloat {
            NativeCallWindowCard.nameSize(name, size: 17, smallest: smallest, lines: lines, into: 132)
        }
        #expect(size("Mira Testova") == 17)
        
        let shrunk = size("Oleksandra Koval")
        #expect(shrunk < 17 && shrunk >= 13)
        #expect(width("Oleksandra Koval", shrunk, .semibold) <= 132)
        
        #expect(size("Oleksandra Kovalenko-Dovhopola") == 17, "too long at any size")
        #expect(size("Oleksandra Kovalenko-Dovhopola", lines: 2) == 17, "a line may break after the hyphen, too")
    }
    
    /// On two lines no word is broken, though the name is cut.
    @Test
    func noWordOfANameIsBroken() {
        let size = NativeCallWindowCard.nameSize("Myroslava Volodymyrivna Kovalenko Hrytsenko", size: 23, smallest: 15, lines: 2, into: 132)
        #expect(size < 23)
        #expect(width("Volodymyrivna", size, .semibold) <= 132)
    }
    
    /// Every state the call can say, in every language, fits the smallest window and large text whole.
    @Test
    func aStatesWordsAlwaysFit() {
        let keys = ["screen_native_call_status_connecting", "screen_native_call_status_ringing", "screen_native_call_status_on_hold",
                    "screen_native_call_status_reconnecting", "screen_native_call_status_waiting", "screen_native_call_participant_connecting",
                    "screen_native_call_participant_waiting_for_keys", "screen_native_call_participant_reconnecting"]
        let languages = Bundle.main.localizations.compactMap { language in
            Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)).map { (language, $0) }
        }
        #expect(languages.count > 30)
        var cut = [String]()
        for (language, bundle) in languages {
            for key in keys {
                let words = bundle.localizedString(forKey: key, value: nil, table: "Untranslated")
                guard words != key else { continue }
                // The usual window, with large text, the smallest one.
                let windows: [(size: CGFloat, smallest: CGFloat, widths: [CGFloat])] = [(13, 10, [132, 140]), (17, 13, [132, 140]), (11, 10, [98, 102]), (15, 10, [98, 102])]
                for (size, smallest, widths) in windows {
                    let fitting = NativeCallWindowCard.stateSize(words, size: size, smallest: smallest, into: widths)
                    if fitting == nil { cut.append("\(language): \(words) at \(size)") }
                }
            }
        }
        #expect(cut.isEmpty)
    }
    
    @Test
    func aLongStateTakesASecondLineAndNoWordIsBroken() {
        func lines(_ text: String) -> Int? {
            NativeCallWindowCard.lines(of: text, font: .systemFont(ofSize: 13), into: 130)
        }
        #expect(lines("On hold") == 1)
        #expect(lines("Verbindung wird wiederhergestellt …") == 2)
        #expect(lines("Verbindungswiederherstellung …") == nil, "a word that would break")
    }
    
    private func width(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width
    }
    
    // MARK: - Kept up to date by itself
    
    @Test
    func aNewSpeakersCardTakesTheLastOnesPlace() async throws {
        let levels = VoiceLevels()
        let controller = NativeCallWindowCardController(content: card(), mediaProvider: nil, levels: levels)
        let window = UIWindow(frame: .init(origin: .zero, size: NativeCallWindowCard.drawnSize))
        window.rootViewController = controller
        window.isHidden = false
        controller.isShowing = true
        #expect(controller.cardCount == 1)
        
        for index in 1...3 {
            controller.show(card { state in
                group(&state, people: 5)
                state.groupFocusUserID = "@person\(index):matrix.org"
            })
            #expect(controller.cardCount == 2, "one fades in over one, however quickly they follow")
        }
        #expect(controller.content.person.userID == "@person3:matrix.org")
        
        try await Task.sleep(for: .seconds(1))
        #expect(controller.cardCount == 1)
        window.isHidden = true
    }
    
    @Test
    func theSamePersonsCardIsKept() {
        let controller = NativeCallWindowCardController(content: card(), mediaProvider: nil, levels: nil)
        controller.loadViewIfNeeded()
        controller.isShowing = true
        let first = controller.children.first
        
        controller.show(card { $0.callState = .reconnecting })
        
        #expect(drawn(controller)?.content.link == .reconnecting, "drawn, not only known")
        #expect(controller.children.first === first)
        #expect(controller.cardCount == 1)
    }

    /// The time goes on by the card's own clock while it is seen, and costs nothing under a picture.
    @Test
    func theTimeRunsOnlyWhileTheCardIsSeen() async throws {
        let controller = NativeCallWindowCardController(content: card { $0.callConnectedAt = .now }, mediaProvider: nil, levels: nil)
        controller.loadViewIfNeeded()
        controller.isShowing = true
        let opened = try #require(drawn(controller)?.now)

        try await Task.sleep(for: .seconds(1.3))
        let later = try #require(drawn(controller)?.now)
        #expect(later.timeIntervalSince(opened) > 0.9)

        controller.isShowing = false
        let covered = try #require(drawn(controller)?.now)
        try await Task.sleep(for: .seconds(1.3))
        #expect(drawn(controller)?.now == covered)
    }
    
    // MARK: - The Aura
    
    @Test
    func theAuraDrawsOnlyWhileThereIsAVoice() {
        let levels = VoiceLevels()
        let aura = makeAura(levels)
        aura.beat(at: 0)
        #expect(aura.drive == .resting, "silence draws nothing")
        
        levels.level = 0.1
        aura.beat(at: 0.1)
        #expect(aura.drive == .frames)
        aura.stop()
        #expect(aura.drive == .resting)
    }
    
    /// Where the screen gives no frames, the wave would stand still as it was. It becomes a circle, and goes on with the voice.
    @Test
    func withoutFramesTheAuraIsACircleThatBrightens() throws {
        let levels = VoiceLevels(level: 0.1)
        let aura = makeAura(levels)
        aura.beat(at: 0)
        for frame in 1...6 {
            aura.frame(at: Double(frame) / 30)
        }
        #expect(try !isCircle(aura), "a voice bends it")
        
        aura.beat(at: 0.4)
        #expect(aura.drive == .frames, "one late frame is no reason")
        aura.beat(at: 0.8)
        #expect(aura.drive == .steps)
        aura.beat(at: 0.9)
        #expect(try isCircle(aura))
        let loud = try brightness(aura)
        
        levels.level = 0
        for step in 10...16 {
            aura.beat(at: Double(step) / 10)
        }
        #expect(try brightness(aura) < loud, "it follows the voice down")
        #expect(try isCircle(aura))
        
        levels.level = 0.1
        aura.frame(at: 1.7)
        #expect(aura.drive == .frames, "the frames are back")
        aura.stop()
    }
    
    @Test
    func aCoveredCardsAuraRests() {
        let levels = VoiceLevels(level: 0.1)
        let aura = makeAura(levels)
        aura.beat(at: 0)
        #expect(aura.drive == .frames)
        
        aura.update(look: .voice(userID: "@bob:matrix.org"), diameter: 83, levels: levels, isShowing: false, isStill: false, stillFrame: .init(energy: 0, time: 0, travel: 0))
        #expect(aura.drive == .resting)
    }
    
    @Test(arguments: [true, false])
    func theArcTurnsUnlessMotionIsReduced(isStill: Bool) async throws {
        let aura = NativeCallWindowAuraView()
        aura.update(look: .arc, diameter: 83, levels: nil, isShowing: true, isStill: isStill, stillFrame: .init(energy: 0, time: 0, travel: 0))
        try await Task.sleep(for: .milliseconds(50))
        
        #expect(aura.drive == (isStill ? .resting : .frames))
        #expect(aura.layer.sublayers?.compactMap { ($0 as? CAShapeLayer)?.path }.count == 2, "the arc and its track are there either way")
        aura.stop()
    }
    
    // MARK: - Helpers

    private func drawn(_ controller: NativeCallWindowCardController) -> NativeCallWindowCard? {
        (controller.children.last as? UIHostingController<NativeCallWindowCard>)?.rootView
    }
    
    private func card(change: (inout NativeCallScreenViewState) -> Void = { _ in }) -> NativeCallWindowCard.Content {
        state(change: change).windowContent.card
    }
    
    private func state(change: (inout NativeCallScreenViewState) -> Void) -> NativeCallScreenViewState {
        var state = Fixture.makeNoAgentViewModel().state
        state.callConnectedAt = start
        change(&state)
        return state
    }
    
    private func group(_ state: inout NativeCallScreenViewState, people count: Int) {
        state.scope = .group
        state.participants = (0..<count).map { Fixture.participant("@person\($0):matrix.org", isLocal: $0 == 0) }
    }
    
    private func makeAura(_ levels: VoiceLevels) -> NativeCallWindowAuraView {
        let aura = NativeCallWindowAuraView(frame: .init(x: 0, y: 0, width: 83, height: 83))
        aura.update(look: .voice(userID: "@bob:matrix.org"), diameter: 83, levels: levels, isShowing: true, isStill: false, stillFrame: .init(energy: 0, time: 0, travel: 0))
        return aura
    }
    
    private func front(_ aura: NativeCallWindowAuraView) throws -> CAShapeLayer {
        try #require(aura.layer.sublayers?.last as? CAShapeLayer)
    }
    
    /// The front line keeps one distance from the centre all the way round.
    private func isCircle(_ aura: NativeCallWindowAuraView) throws -> Bool {
        let path = try #require(front(aura).path)
        var distances: [CGFloat] = []
        path.applyWithBlock { element in
            guard element.pointee.type != .closeSubpath else { return }
            let last = element.pointee.type == .addCurveToPoint ? 2 : 0
            let point = element.pointee.points[last]
            distances.append(hypot(point.x - aura.bounds.midX, point.y - aura.bounds.midY))
        }
        return try #require(distances.max()) - #require(distances.min()) < 0.01
    }
    
    private func brightness(_ aura: NativeCallWindowAuraView) throws -> CGFloat {
        try #require(front(aura).strokeColor).alpha
    }
}

@MainActor
private final class VoiceLevels: NativeCallVoiceLevelReading {
    var level: Double
    
    init(level: Double = 0) {
        self.level = level
    }
    
    func voiceLevel(forUserID userID: String) -> Double {
        level
    }
    
    var loudestVoiceLevel: Double {
        level
    }
}
