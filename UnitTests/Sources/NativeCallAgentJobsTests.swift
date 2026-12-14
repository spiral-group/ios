//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0085, question 403): an own assistant's four jobs, and how someone
// else's assistant is named.

struct NativeCallAgentJobsTests {
    @Test(arguments: NativeCallAssistantJob.allCases)
    func aTapOnAJobBringsTheAssistantForThatJobAlone(job: NativeCallAssistantJob) {
        let params = job.attachParams(translation: .forLanguage("uk"))
        #expect((params.translation != nil) == (job == .translation))
        #expect(params.summary == (job == .summary))
        #expect(params.recording == (job == .recording))
        #expect(params.conversation == (job == .conversation))
    }

    /// review, 2026-11-30: the latest tap wins. A switch busy with its write still takes a tap, which replaces the write;
    /// translation doesn't, nor any job while its assistant is still being added.
    @Test
    func aBusySwitchStillTakesATap() {
        var facts = NativeCallAssistantDockState.Facts()
        facts.busy = Set(NativeCallAssistantJob.allCases)
        facts.busyTakesTaps = true
        let tappable = NativeCallAssistantDockState(facts).buttons.filter { $0.takesTaps(isInteractive: true) }.map(\.job)
        #expect(tappable == [.summary, .recording, .conversation])

        facts.busyTakesTaps = false
        #expect(NativeCallAssistantDockState(facts).buttons.allSatisfy { !$0.takesTaps(isInteractive: true) })
        facts.busy = []
        #expect(NativeCallAssistantDockState(facts).buttons.allSatisfy { $0.takesTaps(isInteractive: true) })
        #expect(NativeCallAssistantDockState(facts).buttons.allSatisfy { !$0.takesTaps(isInteractive: false) })
    }

    /// review round 2: a busy button tells VoiceOver it is in progress; the covered recording keeps its own value.
    @Test
    func aBusyButtonSaysItIsInProgress() {
        var facts = NativeCallAssistantDockState.Facts()
        facts.busy = [.summary]
        facts.busyTakesTaps = true
        let buttons = NativeCallAssistantDockState(facts).buttons
        #expect(buttons.first { $0.job == .summary }?.accessibilityValue == L10n.commonPleaseWait)
        #expect(buttons.first { $0.job == .recording }?.accessibilityValue == "")
    }

    @Test
    func anotherPersonsAssistantIsNamedAfterItsOwner() {
        let people = ["@mira:x.org": "Mira Testova", "@alex:x.org": "Alex Sample"]
        #expect(NativeCallForeignAssistantName(agentMxid: "@assistant-mira:x.org", displayName: "Mira Testova · асистент", people: people)
            == .personal(owner: "Mira Testova"))
        #expect(NativeCallForeignAssistantName(agentMxid: "@assistant-mira-2:x.org", displayName: "Book helper", people: people)
            == .custom(name: "Book helper", owner: "Mira Testova"))
        #expect(NativeCallForeignAssistantName(agentMxid: "@agent-shop:x.org", displayName: "Shop", people: people)
            == .custom(name: "Shop", owner: nil))
    }
}
