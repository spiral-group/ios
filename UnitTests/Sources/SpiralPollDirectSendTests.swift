//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a poll's vote and end go out directly, never through the room's send queue, with one
// bounded try again; a newer vote drops the older vote's try again.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct SpiralPollDirectSendTests {
    // MARK: - The timeline's send

    @Test("A vote and a poll's end go out directly, never through the room's send queue")
    func pollSendsAreDirect() async {
        let timeline = TimelineSDKMock()
        let proxy = TimelineProxy(timeline: timeline, kind: .live)

        let vote = await proxy.sendPollResponse(pollStartID: "$poll", answers: ["a"])
        let end = await proxy.endPoll(pollStartID: "$poll", text: "ended")

        #expect(failure(of: vote) == nil)
        #expect(failure(of: end) == nil)
        #expect(timeline.spiralSendPollResponsePollStartEventIdAnswersCallsCount == 1)
        #expect(timeline.spiralEndPollPollStartEventIdTextCallsCount == 1)
        #expect(!timeline.sendPollResponsePollStartEventIdAnswersCalled)
        #expect(!timeline.endPollPollStartEventIdTextCalled)
    }

    @Test("A refused vote comes back typed, the devices it names included")
    func refusedVoteIsTyped() async {
        let timeline = TimelineSDKMock()
        timeline.spiralSendPollResponsePollStartEventIdAnswersThrowableError = SpiralDirectSendError.InsecureDevices(userDeviceMap: ["@bob:matrix.org": ["DEVICE"]])
        let proxy = TimelineProxy(timeline: timeline, kind: .live)

        let vote = await proxy.sendPollResponse(pollStartID: "$poll", answers: ["a"])

        #expect(failure(of: vote) == .verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]])))
    }

    @Test("A refused vote or poll's end is logged by its kind, naming no user or device")
    func refusedPollSendsLogNoOne() async throws {
        let timeline = TimelineSDKMock()
        timeline.spiralSendPollResponsePollStartEventIdAnswersThrowableError = SpiralDirectSendError.InsecureDevices(userDeviceMap: ["@bob:matrix.org": ["BOBDEVICE"]])
        timeline.spiralEndPollPollStartEventIdTextThrowableError = SpiralDirectSendError.IdentityViolations(users: ["@carol:matrix.org"])
        let proxy = TimelineProxy(timeline: timeline, kind: .live)

        let log = try await LogCapture.text {
            _ = await proxy.sendPollResponse(pollStartID: "$poll", answers: ["a"])
            _ = await proxy.endPoll(pollStartID: "$poll", text: "ended")
        }

        #expect(log.contains("unsigned devices of 1 verified user(s)"))
        #expect(log.contains("a new identity of 1 verified user(s)"))
        #expect(!log.contains("@bob") && !log.contains("@carol"))
        #expect(!log.contains("BOBDEVICE"))
    }

    // MARK: - The try again

    @Test("A vote that failed for now is sent once more, then fails")
    func transientVoteRetriedOnce() async {
        let timelineController = TimelineControllerMock(.init())
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .failure(.transient) }
        let handler = makeHandler(timelineController)

        let result = await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["a"])

        #expect(failure(of: result) == .transient)
        #expect(timelineController.sendPollResponsePollStartIDAnswersCallsCount == 2)
    }

    @Test("A poll's end that failed for now is sent once more")
    func transientEndRetriedOnce() async {
        let timelineController = TimelineControllerMock(.init())
        timelineController.endPollPollStartIDTextClosure = { _, _ in
            timelineController.endPollPollStartIDTextCallsCount == 1 ? .failure(.transient) : .success(())
        }
        let handler = makeHandler(timelineController)

        let result = await handler.endPoll(pollStartID: "$poll")

        #expect(failure(of: result) == nil)
        #expect(timelineController.endPollPollStartIDTextCallsCount == 2)
    }

    @Test("A refused vote is not sent again")
    func refusedVoteNotRetried() async {
        let timelineController = TimelineControllerMock(.init())
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .failure(.crossVerificationRequired) }
        let handler = makeHandler(timelineController)

        let result = await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["a"])

        #expect(failure(of: result) == .crossVerificationRequired)
        #expect(timelineController.sendPollResponsePollStartIDAnswersCallsCount == 1)
    }

    @Test("Voting again drops the older vote's pending try again")
    func newerVoteDropsOlderRetry() async {
        let timelineController = TimelineControllerMock(.init())
        var sentAnswers: [[String]] = []
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, answers in
            sentAnswers.append(answers)
            return answers == ["old"] ? .failure(.transient) : .success(())
        }
        let (waiting, waitingContinuation) = AsyncStream<Void>.makeStream()
        var release: CheckedContinuation<Void, Never>?
        let handler = PollInteractionHandler(analyticsService: AnalyticsServiceMock(.init()),
                                             timelineController: timelineController,
                                             votes: .init(),
                                             retrySleep: { _ in
                                                 await withCheckedContinuation { continuation in
                                                     release = continuation
                                                     waitingContinuation.yield()
                                                 }
                                             })

        let older = Task { await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["old"]) }
        var waits = waiting.makeAsyncIterator()
        _ = await waits.next() // the older vote waits to be tried again
        let newer = await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["new"])
        release?.resume()
        let olderResult = await older.value

        #expect(failure(of: newer) == nil)
        #expect(failure(of: olderResult) == .superseded)
        #expect(sentAnswers == [["old"], ["new"]], "the older vote isn't sent again after the newer one")
    }

    // MARK: - What the person sees

    @Test("A vote refused for a verified user opens the resolve sheet, and no error toast")
    func refusedVoteAsksInTheTimeline() async throws {
        let timelineController = TimelineControllerMock(.init())
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .failure(.verifiedUser(.changedIdentity(users: ["@bob:matrix.org"]))) }
        let handler = makeInteractionHandler(timelineController)
        var toasts: [String] = []
        var asked: VerifiedUserSendFailureResolver?
        let cancellable = handler.actions.sink { action in
            switch action {
            case .displayErrorToast(let message): toasts.append(message)
            case .displayResolveSendFailure(let failure, let resolver):
                #expect(failure == .changedIdentity(users: ["@bob:matrix.org"]))
                asked = resolver
            default: break
            }
        }
        defer { cancellable.cancel() }

        let vote = Task { await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["a"]) }
        try await waitFor { asked != nil }
        asked?.finished() // «Not now»

        #expect(await vote.value == .notNow)
        #expect(toasts.isEmpty)
        #expect(timelineController.sendPollResponsePollStartIDAnswersCallsCount == 1)
    }

    @Test("A vote refused until this session is verified says so in the toast")
    func unverifiedSessionSaysSo() async throws {
        let timelineController = TimelineControllerMock(.init())
        timelineController.endPollPollStartIDTextClosure = { _, _ in .failure(.crossVerificationRequired) }
        let handler = makeInteractionHandler(timelineController)
        var toasts: [String] = []
        let cancellable = handler.actions.sink { action in
            if case .displayErrorToast(let message) = action { toasts.append(message) }
        }
        defer { cancellable.cancel() }

        let end = await handler.endPoll(pollStartID: "$poll")

        #expect(end == .failed(message: L10n.errorSendingFailureSendingFromUnverifiedDevice))
        #expect(toasts == [L10n.errorSendingFailureSendingFromUnverifiedDevice])
    }

    @Test("A vote refused in the polls list opens the resolve sheet there")
    func refusedVoteAsksInThePollsList() async throws {
        let interactionHandler = PollInteractionHandlerMock()
        let userIndicatorController = UserIndicatorControllerMock()
        interactionHandler.sendPollResponsePollStartIDAnswerIDsReturnValue = .failure(.verifiedUser(.changedIdentity(users: ["@bob:matrix.org"])))
        let viewModel = RoomPollsHistoryScreenViewModel(pollInteractionHandler: interactionHandler,
                                                        roomProxy: JoinedRoomProxyMock(.init()),
                                                        timelineController: TimelineControllerMock(.init()),
                                                        userIndicatorController: userIndicatorController)
        var asked: VerifiedUserSendFailureResolver?
        let cancellable = viewModel.actions.sink { action in
            if case .presentResolveSendFailure(_, let resolver) = action { asked = resolver }
        }
        defer { cancellable.cancel() }

        viewModel.context.send(viewAction: .sendPollResponse(pollStartID: "$poll", answerIDs: ["a"]))
        try await waitFor { asked != nil }
        asked?.finished()
        try await Task.sleep(for: .milliseconds(50))

        #expect(!userIndicatorController.submitIndicatorDelayCalled, "the sheet asks; no error on top of it")
    }

    // MARK: - One vote at a time, counted when sent

    @Test("A vote waits for the one being sent, and one replaced meanwhile is never sent")
    func votesGoOneAtATime() async throws {
        let timelineController = TimelineControllerMock(.init())
        var sentAnswers: [[String]] = []
        var inFlight = 0
        var mostInFlight = 0
        var release: CheckedContinuation<Void, Never>?
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, answers in
            sentAnswers.append(answers)
            inFlight += 1
            mostInFlight = max(mostInFlight, inFlight)
            if answers == ["first"] {
                await withCheckedContinuation { release = $0 } // the SDK still trying the first vote
            }
            inFlight -= 1
            return .success(())
        }
        let analytics = AnalyticsServiceMock(.init())
        let handler = PollInteractionHandler(analyticsService: analytics, timelineController: timelineController, votes: .init(), retrySleep: { _ in })

        let first = Task { await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["first"]) }
        try await waitFor { release != nil }
        let second = Task { await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["second"]) }
        await Task.yield()
        let third = Task { await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["third"]) }
        await Task.yield()
        #expect(sentAnswers == [["first"]], "nothing else goes while the first is being sent")
        release?.resume()

        #expect(failure(of: await first.value) == nil)
        #expect(failure(of: await second.value) == .superseded)
        #expect(failure(of: await third.value) == nil)
        #expect(sentAnswers == [["first"], ["third"]], "only the latest answers follow")
        #expect(mostInFlight == 1)
        #expect(analytics.trackPollVoteCallsCount == 2, "the two sent are counted; the replaced one, never sent, isn't")
    }

    @Test("Votes on one poll from the timeline and the polls list go one at a time, the latest last")
    func votesFromTwoScreensGoOneAtATime() async throws {
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        var sentAnswers: [[String]] = []
        var release: CheckedContinuation<Void, Never>?
        let timelineController = TimelineControllerMock(.init())
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, answers in
            sentAnswers.append(answers)
            await withCheckedContinuation { release = $0 } // a slow network
            return .success(())
        }
        let listController = TimelineControllerMock(.init())
        listController.sendPollResponsePollStartIDAnswersClosure = { _, answers in
            sentAnswers.append(answers)
            return .success(())
        }
        let timeline = makeInteractionHandler(timelineController, roomProxy: roomProxy)
        let list = PollInteractionHandler(analyticsService: AnalyticsServiceMock(.init()), timelineController: listController, votes: .of(roomProxy))

        let first = Task { await timeline.sendPollResponse(pollStartID: "$poll", answerIDs: ["timeline"]) }
        try await waitFor { release != nil }
        let second = Task { await list.sendPollResponse(pollStartID: "$poll", answerIDs: ["list"]) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sentAnswers == [["timeline"]], "the polls list's vote goes only once the timeline's has returned")
        release?.resume()

        #expect(await first.value == .sent)
        #expect(failure(of: await second.value) == nil)
        #expect(sentAnswers == [["timeline"], ["list"]])
    }

    /// The older vote's own outcome doesn't matter: failed, it isn't tried again; sent, both votes' echoes can come down
    /// in one sync, and the poll goes straight to the newer answers.
    @Test("A vote replaced from another screen gives way to the newer one on both, whatever became of it",
          arguments: [true, false])
    func newerVoteShowsOnBothScreens(isOlderSent: Bool) async throws {
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        var finishVote: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in
            await withCheckedContinuation { finishVote = $0 }
        }
        let listController = TimelineControllerMock(.init(timelineItems: [item], timelineItemsTimestamps: [item.id: .mock]))
        listController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .success(()) }
        let userIndicatorController = UserIndicatorControllerMock()
        let timeline = makeTimelineViewModel(timelineController, userIndicatorController: userIndicatorController, roomProxy: roomProxy)
        let list = makePollsList(listController, roomProxy: roomProxy)

        timeline.context.send(viewAction: .handlePollAction(.sendResponse(pollStartID: pollID, answerIDs: ["a"])))
        try await waitFor { finishVote != nil }
        list.context.send(viewAction: .sendPollResponse(pollStartID: pollID, answerIDs: ["b"]))
        #expect(timeline.state.spiralPendingPolls[pollID]?.answerIDs == ["b"], "the timeline shows the newer choice at once")
        finishVote?.resume(returning: isOlderSent ? .success(()) : .failure(.transient))

        try await waitFor { timeline.state.spiralPendingPolls[pollID]?.isSent == true }
        #expect(timeline.state.spiralPendingPolls[pollID]?.answerIDs == ["b"])
        #expect(list.context.viewState.spiralPendingPolls[pollID]?.answerIDs == ["b"])
        #expect(timelineController.sendPollResponsePollStartIDAnswersCallsCount == 1, "a replaced vote isn't tried again")
        #expect(!userIndicatorController.submitIndicatorDelayCalled, "nothing to tell: the newer vote counts")

        let echo = PollRoomTimelineItem(id: item.id, poll: Self.multiChoicePoll(selected: ["b"]), body: item.body, timestamp: item.timestamp,
                                        isOutgoing: true, isEditable: false, canBeRepliedTo: true, sender: item.sender, properties: item.properties)
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [echo], isSwitchingTimelines: false))
        try await waitFor { timeline.state.spiralPendingPolls.isEmpty }
        #expect(list.context.viewState.spiralPendingPolls.isEmpty)
    }

    @Test("The polls list knows the timeline's vote on its way: a second option picked there keeps the first")
    func pollsListBuildsOnTheTimelinesVote() async throws {
        let roomProxy = JoinedRoomProxyMock(.init(name: ""))
        let poll = Self.multiChoicePoll()
        let item = PollRoomTimelineItem.mock(poll: poll)
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        var finishVote: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in
            await withCheckedContinuation { finishVote = $0 }
        }
        let timeline = makeTimelineViewModel(timelineController, roomProxy: roomProxy)
        timeline.context.send(viewAction: .handlePollAction(.sendResponse(pollStartID: pollID, answerIDs: ["a"])))
        try await waitFor { finishVote != nil }

        let list = makePollsList(TimelineControllerMock(.init(timelineItems: [item], timelineItemsTimestamps: [item.id: .mock])), roomProxy: roomProxy)

        let shown = poll.applying(list.context.viewState.spiralPendingPolls[pollID])
        #expect(shown.answerIDsAfterSelecting(optionID: "b") == ["a", "b"])

        finishVote?.resume(returning: .failure(.failed))
        try await waitFor { list.context.viewState.spiralPendingPolls.isEmpty }
    }

    @Test("What is pending is a person's in a room: neither another account nor another room sees it, nor who comes back later")
    func pendingIsAPersonsInARoom() {
        let alice = JoinedRoomProxyMock(.init(id: "!room:matrix.org", ownUserID: "@alice-\(UUID()):matrix.org"))
        var votes: SpiralPollVotes? = .of(alice)
        _ = votes?.pending.vote(["a"], in: "$poll")

        #expect(SpiralPollVotes.of(alice) === votes)
        #expect(SpiralPollVotes.of(JoinedRoomProxyMock(.init(id: "!room:matrix.org", ownUserID: "@bob-\(UUID()):matrix.org"))).pending.isEmpty)
        #expect(SpiralPollVotes.of(JoinedRoomProxyMock(.init(id: "!other:matrix.org", ownUserID: alice.ownUserID))).pending.isEmpty)

        votes = nil // Every screen of the room went.
        #expect(SpiralPollVotes.of(alice).pending.isEmpty)
    }

    @Test("A vote or an end is counted only when it is sent")
    func analyticsOnlyWhenSent() async {
        let timelineController = TimelineControllerMock(.init())
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .failure(.transient) }
        timelineController.endPollPollStartIDTextClosure = { _, _ in .failure(.failed) }
        let analytics = AnalyticsServiceMock(.init())
        let handler = PollInteractionHandler(analyticsService: analytics, timelineController: timelineController, votes: .init(), retrySleep: { _ in })

        _ = await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["a"])
        _ = await handler.endPoll(pollStartID: "$poll")
        #expect(analytics.trackPollVoteCallsCount == 0, "two failed attempts count nothing")
        #expect(analytics.trackPollEndCallsCount == 0)

        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in
            timelineController.sendPollResponsePollStartIDAnswersCallsCount == 3 ? .failure(.transient) : .success(())
        }
        timelineController.endPollPollStartIDTextClosure = { _, _ in .success(()) }
        _ = await handler.sendPollResponse(pollStartID: "$poll", answerIDs: ["a"])
        _ = await handler.endPoll(pollStartID: "$poll")
        #expect(analytics.trackPollVoteCallsCount == 1, "a vote sent on its try again counts once")
        #expect(analytics.trackPollEndCallsCount == 1)
    }

    // MARK: - The resolve sheet's outcome

    @Test("«Send anyway» on the resolve sheet sends the vote again, and it is sent")
    func resolvedVoteIsSentAgain() async {
        var attempts = 0
        let outcome = await SpiralDirectSendResolution.send(roomProxy: JoinedRoomProxyMock(.init()),
                                                            present: { _, resolver in
                                                                Task {
                                                                    _ = await resolver.resend()
                                                                    resolver.finished()
                                                                }
                                                            },
                                                            attempt: {
                                                                attempts += 1
                                                                return attempts == 1 ? .failure(.verifiedUser(.changedIdentity(users: ["@bob:matrix.org"]))) : .success(())
                                                            })

        #expect(outcome == .sent)
        #expect(attempts == 2)
    }

    nonisolated static let resolutions: [(SpiralDirectSendFailure, SpiralDirectSendOutcome)] = [
        (.superseded, .superseded),
        (.transient, .failed(message: L10n.errorUnknown)),
        (.failed, .failed(message: L10n.errorUnknown)),
        (.crossVerificationRequired, .failed(message: L10n.errorSendingFailureSendingFromUnverifiedDevice))
    ]

    @Test("What a failure tells the person: nothing for a replaced vote, why for the rest", arguments: resolutions)
    func failureOutcome(failure: SpiralDirectSendFailure, outcome: SpiralDirectSendOutcome) async {
        let result = await SpiralDirectSendResolution.send(roomProxy: JoinedRoomProxyMock(.init()),
                                                           present: { _, _ in Issue.record("nothing to ask") },
                                                           attempt: { .failure(failure) })

        #expect(result == outcome)
    }

    // MARK: - The person's choice before its echo

    @Test("A second option picked before the first one's echo keeps the first")
    func secondTapBuildsOnTheFirst() {
        let poll = Self.multiChoicePoll()
        var pending = SpiralPendingPolls()
        _ = pending.vote(["a"], in: "$poll")

        #expect(poll.answerIDsAfterSelecting(optionID: "b") == ["b"], "the poll alone doesn't know of the first vote yet")
        let shown = poll.applying(pending["$poll"])
        #expect(shown.answerIDsAfterSelecting(optionID: "b") == ["a", "b"])
        #expect(shown.options.map(\.isSelected) == [true, false, false])
        #expect(shown.options.map(\.votes) == [1, 0, 0])
        #expect(shown.options.map(\.allVotes) == [1, 1, 1])
        
        _ = pending.vote(["a", "b"], in: "$poll")
        let both = poll.applying(pending["$poll"])
        #expect(both.options.map(\.votes) == [1, 1, 0])
        #expect(both.options.map(\.allVotes) == [2, 2, 2], "two selections, as the poll counts them: each bar at half")
    }
    
    @Test("Moving one's own vote moves it in the counts and leaves the total")
    func movingOwnVoteKeepsTheTotal() {
        let poll = Poll.mock(question: "Which?",
                             options: [.init(id: "a", text: "a", votes: 2, allVotes: 3, isSelected: true, isWinning: true),
                                       .init(id: "b", text: "b", votes: 1, allVotes: 3, isSelected: false, isWinning: false)])
        var pending = SpiralPendingPolls()
        _ = pending.vote(["b"], in: "$poll")
        
        let shown = poll.applying(pending["$poll"])
        
        #expect(shown.options.map(\.votes) == [1, 2])
        #expect(shown.options.map(\.allVotes) == [3, 3])
        #expect(shown.options.map(\.isSelected) == [false, true])
    }

    @Test("A choice stays until it was sent and the poll counts it, and an end until the poll has ended")
    func pendingSettlesOnItsEcho() {
        var pending = SpiralPendingPolls()
        let vote = pending.vote(["a", "b"], in: "$poll")
        let firstEnd = pending.startEnding("$poll")
        let secondEnd = pending.startEnding("$poll")
        #expect(firstEnd)
        #expect(!secondEnd, "an end on its way can't be sent again")

        pending.settle(with: ["$poll": Self.multiChoicePoll(selected: ["a"])])
        #expect(pending["$poll"]?.answerIDs == ["a", "b"], "the first vote's echo isn't the latest choice")
        pending.settle(with: ["$poll": Self.multiChoicePoll(selected: ["b", "a"])])
        #expect(pending["$poll"]?.answerIDs == ["a", "b"], "not let go before its own send returned")

        pending.markSent(vote, in: "$poll", polls: ["$poll": Self.multiChoicePoll(selected: ["a", "b"])])
        #expect(pending["$poll"]?.answerIDs == nil, "its echo came before its send returned")
        #expect(pending["$poll"]?.isEnding == true)

        pending.settle(with: ["$poll": Self.multiChoicePoll(ended: true)])
        #expect(pending.isEmpty)
    }
    
    @Test("Single choice: a vote back to the counted answer stays until it lands, past the echo of the one between")
    func singleChoiceBackAndForth() {
        let counted = Self.singleChoicePoll(selected: "a")
        var pending = SpiralPendingPolls()
        let toB = pending.vote(["b"], in: "$poll")
        let backToA = pending.vote(["a"], in: "$poll")
        
        pending.settle(with: ["$poll": counted]) // an unrelated update
        #expect(pending["$poll"]?.answerIDs == ["a"])
        pending.markSent(toB, in: "$poll", polls: ["$poll": counted])
        pending.settle(with: ["$poll": Self.singleChoicePoll(selected: "b")]) // b's echo
        #expect(Self.singleChoicePoll(selected: "b").applying(pending["$poll"]).selectedAnswerIDs == ["a"], "no a → b → a on screen")
        
        pending.markSent(backToA, in: "$poll", polls: ["$poll": Self.singleChoicePoll(selected: "b")])
        #expect(pending["$poll"]?.answerIDs == ["a"])
        pending.settle(with: ["$poll": counted]) // a's echo
        #expect(pending.isEmpty)
    }
    
    @Test("Multi-choice: an older vote's echo doesn't bring back what the person took away")
    func multiChoiceOlderEchoDoesNotLeak() {
        var pending = SpiralPendingPolls()
        let addB = pending.vote(["a", "b"], in: "$poll")
        _ = pending.vote(["a"], in: "$poll")
        pending.markSent(addB, in: "$poll", polls: ["$poll": Self.multiChoicePoll(selected: ["a"])])
        pending.settle(with: ["$poll": Self.multiChoicePoll(selected: ["a"])])
        #expect(pending["$poll"]?.answerIDs == ["a"], "the latest vote isn't sent yet")
        
        let afterOlderEcho = Self.multiChoicePoll(selected: ["a", "b"])
        pending.settle(with: ["$poll": afterOlderEcho])
        
        let shown = afterOlderEcho.applying(pending["$poll"])
        #expect(shown.selectedAnswerIDs == ["a"])
        #expect(shown.answerIDsAfterSelecting(optionID: "c") == ["a", "c"], "a tap on c doesn't send b again")
    }

    @Test("In the timeline, a vote shows at once, and a failed one goes back with the reason")
    func timelineVoteShowsUntilItFails() async throws {
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        var finishVote: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in
            await withCheckedContinuation { finishVote = $0 }
        }
        let userIndicatorController = UserIndicatorControllerMock()
        let viewModel = makeTimelineViewModel(timelineController, userIndicatorController: userIndicatorController)

        viewModel.context.send(viewAction: .handlePollAction(.sendResponse(pollStartID: pollID, answerIDs: ["a"])))
        try await waitFor { finishVote != nil }
        let row = try #require(viewModel.state.timelineState.itemsDictionary[item.id.uniqueID])
        try await waitFor { row.rowContext.spiralPendingPoll?.answerIDs == ["a"] }
        #expect(item.poll.applying(row.rowContext.spiralPendingPoll).answerIDsAfterSelecting(optionID: "b") == ["a", "b"])

        finishVote?.resume(returning: .failure(.failed))
        try await waitFor { viewModel.state.spiralPendingPolls[pollID] == nil }
        #expect(userIndicatorController.submitIndicatorDelayCalled, "the existing error toast says it wasn't sent")
    }

    @Test("In the timeline, a sent vote shows until its echo")
    func timelineVoteShowsUntilItsEcho() async throws {
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        timelineController.sendPollResponsePollStartIDAnswersClosure = { _, _ in .success(()) }
        let viewModel = makeTimelineViewModel(timelineController)

        viewModel.context.send(viewAction: .handlePollAction(.sendResponse(pollStartID: pollID, answerIDs: ["a"])))
        try await waitFor { viewModel.state.spiralPendingPolls[pollID]?.isSent == true }
        #expect(viewModel.state.spiralPendingPolls[pollID]?.answerIDs == ["a"], "sent, and shown until its echo")

        let echo = PollRoomTimelineItem(id: item.id, poll: Self.multiChoicePoll(selected: ["a"]), body: item.body, timestamp: item.timestamp,
                                        isOutgoing: true, isEditable: false, canBeRepliedTo: true, sender: item.sender, properties: item.properties)
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [echo], isSwitchingTimelines: false))
        try await waitFor { viewModel.state.spiralPendingPolls.isEmpty }
    }

    @Test("In the timeline, a poll can't be ended again while its end is on its way")
    func timelineEndOnlyOnce() async throws {
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        var finishEnd: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        timelineController.endPollPollStartIDTextClosure = { _, _ in
            await withCheckedContinuation { finishEnd = $0 }
        }
        let viewModel = makeTimelineViewModel(timelineController)

        viewModel.context.send(viewAction: .handlePollAction(.end(pollStartID: pollID)))
        let confirm = try #require(viewModel.state.bindings.alertInfo?.secondaryButton?.action)
        confirm()
        confirm() // a second OK on the same alert
        try await waitFor { finishEnd != nil }
        viewModel.state.bindings.alertInfo = nil
        viewModel.context.send(viewAction: .handlePollAction(.end(pollStartID: pollID)))

        #expect(viewModel.state.bindings.alertInfo == nil, "no second «End poll» while the first is on its way")
        #expect(timelineController.endPollPollStartIDTextCallsCount == 1)
        #expect(viewModel.state.spiralPendingPolls[pollID]?.isEnding == true)

        finishEnd?.resume(returning: .failure(.failed))
        try await waitFor { viewModel.state.spiralPendingPolls.isEmpty }
        viewModel.context.send(viewAction: .handlePollAction(.end(pollStartID: pollID)))
        #expect(viewModel.state.bindings.alertInfo != nil, "an end that failed can be tried again")
    }

    @Test("The menu's «End poll» goes through the view model, which ends a poll only once at a time")
    func menuEndGoesThroughTheGuard() async throws {
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item]))
        var finishEnd: CheckedContinuation<Result<Void, SpiralDirectSendFailure>, Never>?
        timelineController.endPollPollStartIDTextClosure = { _, _ in
            await withCheckedContinuation { finishEnd = $0 }
        }
        let viewModel = makeTimelineViewModel(timelineController)

        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .endPoll(pollStartID: pollID)))
        try await waitFor { finishEnd != nil }
        #expect(viewModel.state.spiralPendingPolls[pollID]?.isEnding == true, "the menu's end is the view model's")
        viewModel.context.send(viewAction: .handleTimelineItemMenuAction(itemID: item.id, action: .endPoll(pollStartID: pollID)))
        // The handler's actions reach the view model on the main queue: once it has drained, the second tap was handled.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        for _ in 0..<5 { await Task.yield() }

        #expect(timelineController.endPollPollStartIDTextCallsCount == 1)
        finishEnd?.resume(returning: .success(()))
    }

    @Test("In the polls list, a vote shows until it was sent and the poll counts it")
    func pollsListVoteShowsUntilItsEcho() async throws {
        let item = PollRoomTimelineItem.mock(poll: Self.multiChoicePoll())
        let pollID = try #require(item.id.eventID)
        let timelineController = TimelineControllerMock(.init(timelineItems: [item], timelineItemsTimestamps: [item.id: .mock]))
        let interactionHandler = PollInteractionHandlerMock()
        interactionHandler.sendPollResponsePollStartIDAnswerIDsReturnValue = .success(())
        let viewModel = RoomPollsHistoryScreenViewModel(pollInteractionHandler: interactionHandler,
                                                        roomProxy: JoinedRoomProxyMock(.init()),
                                                        timelineController: timelineController,
                                                        userIndicatorController: UserIndicatorControllerMock())

        viewModel.context.send(viewAction: .sendPollResponse(pollStartID: pollID, answerIDs: ["a"]))
        #expect(viewModel.context.viewState.spiralPendingPolls[pollID]?.answerIDs == ["a"], "shown at once")
        try await waitFor { viewModel.context.viewState.spiralPendingPolls[pollID]?.isSent == true }

        let echo = PollRoomTimelineItem(id: item.id, poll: Self.multiChoicePoll(selected: ["a"]), body: item.body, timestamp: item.timestamp,
                                        isOutgoing: true, isEditable: false, canBeRepliedTo: true, sender: item.sender, properties: item.properties)
        timelineController.timelineItems = [echo]
        timelineController.callbacks.send(.updatedTimelineItems(timelineItems: [echo], isSwitchingTimelines: false))
        try await waitFor { viewModel.context.viewState.spiralPendingPolls.isEmpty }
    }

    @Test("A poll's end refused in the polls list opens the resolve sheet there, and can be tried again")
    func refusedEndAsksInThePollsList() async throws {
        let interactionHandler = PollInteractionHandlerMock()
        let userIndicatorController = UserIndicatorControllerMock()
        interactionHandler.endPollPollStartIDReturnValue = .failure(.verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]])))
        let viewModel = RoomPollsHistoryScreenViewModel(pollInteractionHandler: interactionHandler,
                                                        roomProxy: JoinedRoomProxyMock(.init()),
                                                        timelineController: TimelineControllerMock(.init()),
                                                        userIndicatorController: userIndicatorController)
        var asked: VerifiedUserSendFailureResolver?
        let cancellable = viewModel.actions.sink { action in
            if case .presentResolveSendFailure(let failure, let resolver) = action {
                #expect(failure == .hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]]))
                asked = resolver
            }
        }
        defer { cancellable.cancel() }

        viewModel.context.send(viewAction: .end(pollStartID: "$poll"))
        try await waitFor { asked != nil }
        #expect(viewModel.context.viewState.spiralPendingPolls["$poll"]?.isEnding == true)
        viewModel.context.send(viewAction: .end(pollStartID: "$poll"))
        asked?.finished() // «Not now»

        try await waitFor { viewModel.context.viewState.spiralPendingPolls.isEmpty }
        #expect(interactionHandler.endPollPollStartIDCallsCount == 1, "the second tap came while the first was on its way")
        #expect(!userIndicatorController.submitIndicatorDelayCalled, "the sheet asked; no error on top of it")
    }

    // MARK: - Private

    private static func multiChoicePoll(selected: Set<String> = [], ended: Bool = false) -> Poll {
        .mock(question: "Which?",
              maxSelections: 2,
              options: ["a", "b", "c"].map { id in
                  Poll.Option(id: id, text: id, votes: selected.contains(id) ? 1 : 0, allVotes: selected.count,
                              isSelected: selected.contains(id), isWinning: false)
              },
              ended: ended,
              createdByAccountOwner: true)
    }

    private static func singleChoicePoll(selected: String) -> Poll {
        .mock(question: "Which?",
              options: ["a", "b"].map { id in
                  Poll.Option(id: id, text: id, votes: id == selected ? 1 : 0, allVotes: 1, isSelected: id == selected, isWinning: id == selected)
              })
    }
    
    private func makeTimelineViewModel(_ timelineController: TimelineControllerMock,
                                       userIndicatorController: UserIndicatorControllerMock = UserIndicatorControllerMock(),
                                       roomProxy: JoinedRoomProxyMock = JoinedRoomProxyMock(.init(name: ""))) -> TimelineViewModel {
        TimelineViewModel(roomProxy: roomProxy,
                          timelineController: timelineController,
                          userSession: UserSessionMock(.init()),
                          mediaPlayerProvider: MediaPlayerProviderMock(),
                          userIndicatorController: userIndicatorController,
                          appMediator: AppMediatorMock(.init()),
                          analyticsService: AnalyticsServiceMock(.init()),
                          emojiProvider: EmojiProvider(userSettings: .mock()),
                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }

    private func makePollsList(_ timelineController: TimelineControllerMock, roomProxy: JoinedRoomProxyMock) -> RoomPollsHistoryScreenViewModel {
        RoomPollsHistoryScreenViewModel(pollInteractionHandler: PollInteractionHandler(analyticsService: AnalyticsServiceMock(.init()),
                                                                                       timelineController: timelineController,
                                                                                       votes: .of(roomProxy)),
                                        roomProxy: roomProxy,
                                        timelineController: timelineController,
                                        userIndicatorController: UserIndicatorControllerMock())
    }

    private func makeHandler(_ timelineController: TimelineControllerMock) -> PollInteractionHandler {
        PollInteractionHandler(analyticsService: AnalyticsServiceMock(.init()), timelineController: timelineController, votes: .init(), retrySleep: { _ in })
    }

    private func makeInteractionHandler(_ timelineController: TimelineControllerMock, roomProxy: JoinedRoomProxyMock = JoinedRoomProxyMock(.init())) -> TimelineInteractionHandler {
        let userSession = UserSessionMock(.init())
        let recorder = VoiceMessageRecorderMock()
        recorder.isRecording = false
        return TimelineInteractionHandler(roomProxy: roomProxy,
                                          timelineController: timelineController,
                                          userSession: userSession,
                                          mediaPlayerProvider: MediaPlayerProviderMock(),
                                          voiceMessageRecorder: recorder,
                                          userIndicatorController: UserIndicatorControllerMock(),
                                          appMediator: AppMediatorMock(.init()),
                                          analyticsService: AnalyticsServiceMock(.init()),
                                          emojiProvider: EmojiProvider(userSettings: .mock()),
                                          linkMetadataProvider: LinkMetadataProvider(userSession: userSession),
                                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }

    private func failure(of result: Result<Void, SpiralDirectSendFailure>) -> SpiralDirectSendFailure? {
        if case .failure(let failure) = result { failure } else { nil }
    }

    private func waitFor(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the expected state")
    }
}
