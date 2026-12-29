// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.

import Compound
import SpiralTokens
import SwiftUI

/// Who the call is with, in the floating window while there is no picture to show (look A, `~/Projects/docs/DECISIONS.md`,
/// 2026-12-28): the call's stage made small, the face in its Aura, the name and the time on the person's own field.
///
/// It holds no live state of its own. Outside the app nothing promises that SwiftUI draws again by itself, so whatever changes
/// comes in from `NativeCallWindowCardController`, the time included.
struct NativeCallWindowCard: View {
    struct Person: Equatable {
        /// Nobody while the call has no one else: the room stands for them.
        var userID: String?
        var name: String
        var avatarURL: URL?
    }
    
    /// Everything the card shows, made in one place (`NativeCallScreenViewState.windowCard`).
    struct Content: Equatable {
        enum Line: Equatable {
            case time(since: Date)
            case words(String)
        }
        
        enum Link: Equatable {
            case live
            case reconnecting
            case onHold
        }
        
        var person: Person
        /// The room's picture, for a call with nobody else in it.
        var roomAvatar: RoomAvatar
        var line: Line
        var link: Link = .live
        var isMuted = false
        var isRecording = false
        /// A group's other people, the one on the card left out.
        var others: [Person] = []
        
        /// The faces under the name, and how many people don't fit there.
        var faces: (shown: [Person], more: Int) {
            (Array(others.prefix(3)), max(0, others.count - 3))
        }
        
        /// A group's faces stand where the time would, unless something about the connection has to be said.
        var showsFaces: Bool {
            guard !others.isEmpty, link == .live, case .time = line else { return false }
            return true
        }
    }
    
    let content: Content
    let now: Date
    let mediaProvider: MediaProviderProtocol?
    var levels: NativeCallVoiceLevelReading?
    /// The window is up and no picture covers the card: the only time the Aura may move.
    var isShowing = false
    /// The voice of a drawing without a call.
    var stillFrame = NativeCallVoiceMotion.Frame(energy: 0, time: 0, travel: 0)
    
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    /// The window as drawn, in points. The card is laid out for it and grows and shrinks with the window, the words down to a
    /// size that still reads. Android's card has the same proportions.
    static let drawnSize = CGSize(width: 148, height: 263)
    
    private struct Measure {
        let scale: CGFloat
        let isLargeText: Bool
        /// As far as a state's words may reach, 4 points from the window's sides.
        let widest: CGFloat
        /// No height for two lines of the name and two of what the connection does.
        let isSmallest: Bool
        
        init(window: CGSize, isLargeText: Bool) {
            widest = window.width - 8
            isSmallest = window.width < 140
            scale = min(window.width / drawnSize.width, window.height / drawnSize.height)
            self.isLargeText = isLargeText
        }
        
        var face: CGFloat {
            (isLargeText ? 73 : 83) * scale
        }

        var textWidth: CGFloat {
            132 * scale
        }

        var name: CGFloat {
            isLargeText ? max(19, 23 * scale) : max(15, 17 * scale)
        }

        var clock: CGFloat {
            max(13, 15 * scale)
        }

        var words: CGFloat {
            isLargeText ? max(15, 17 * scale) : max(11, 13 * scale)
        }

        /// A state too long for its size gets smaller down to this, large text to the usual size.
        var smallestWords: CGFloat {
            isLargeText && !isSmallest ? 13 : 10
        }

        /// A small face without its edge.
        var smallFace: CGFloat {
            19 * scale
        }

        var smallEdge: CGFloat {
            1.25 * scale
        }

        var secondLine: CGFloat {
            max(smallFace + 2 * smallEdge, clock * 1.25)
        }

        var dot: CGFloat {
            max(7, 8 * scale)
        }

        /// Clear of the window's round corner.
        var dotInset: CGFloat {
            14 * scale
        }
    }
    
    var body: some View {
        GeometryReader { window in
            let measure = Measure(window: window.size, isLargeText: dynamicTypeSize >= .xxxLarge)
            ZStack {
                NativeCallBackdrop(photoURL: content.person.avatarURL,
                                   contentID: content.person.userID,
                                   mediaProvider: mediaProvider,
                                   tone: .deep,
                                   blur: 1 / 7,
                                   // As on Android: under the field's own black the Aura of a loud voice has 3:1 on any photo.
                                   brightest: 116 / 255)
                
                VStack(spacing: 0) {
                    face(measure)
                        .padding(.bottom, 0.24 * measure.face)
                    
                    if measure.isLargeText {
                        largeText(measure)
                    } else {
                        regularText(measure)
                    }
                }
                .frame(width: measure.textWidth)
            }
            .frame(width: window.size.width, height: window.size.height)
            // Its own place in every state, so it is found where it was. The system's own recording red, as on Android: the call
            // screen's REC is white on a darker one, which alone is lost on this field.
            .overlay(alignment: .topLeading) {
                if content.isRecording {
                    Circle()
                        .fill(Color(uiColor: .systemRed))
                        .frame(width: measure.dot, height: measure.dot)
                        .padding(measure.dotInset)
                }
            }
        }
        .ignoresSafeArea()
        // White on a deep field in both themes, as a tile with its camera off.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.person.name)
        .accessibilityValue(accessibilityState)
    }
    
    // MARK: - The face
    
    private func face(_ measure: Measure) -> some View {
        picture
            // The stage's own size, so the photo the call screen already has is there at once; the text size is the window's.
            .dynamicTypeSize(.large)
            .scaleEffect(measure.face / SpiralAvatarSize.xLarge)
            .frame(width: measure.face, height: measure.face)
            .opacity(content.link == .live ? 1 : 0.5)
            .background {
                NativeCallWindowAura(look: aura, diameter: measure.face, levels: levels, isShowing: isShowing, stillFrame: stillFrame)
            }
    }
    
    /// The room has no voice, and somebody who can't be heard gets the arc or the still circle.
    var aura: NativeCallWindowAura.Look {
        switch content.link {
        case .reconnecting: .arc
        case .onHold: .rest
        case .live: content.person.userID.map { .voice(userID: $0) } ?? .none
        }
    }
    
    @ViewBuilder
    private var picture: some View {
        if let userID = content.person.userID {
            LoadableAvatarImage(url: content.person.avatarURL,
                                name: content.person.name,
                                contentID: userID,
                                avatarSize: .custom(SpiralAvatarSize.xLarge),
                                mediaProvider: mediaProvider)
        } else {
            RoomAvatarImage(avatar: content.roomAvatar,
                            avatarSize: .custom(SpiralAvatarSize.xLarge),
                            mediaProvider: mediaProvider)
        }
    }
    
    // MARK: - Under the face
    
    private var isSayingWords: Bool {
        if case .words = content.line { true } else { false }
    }
    
    @ViewBuilder
    private func regularText(_ measure: Measure) -> some View {
        name(size: measure.name, smallest: measure.name * 0.75, lines: 1, measure)
            // A name that shrinks leaves its line as high, so nothing under it moves.
            .frame(height: measure.name * 1.25)
        
        // As high in every state, without words too, so the face keeps its place.
        ZStack {
            if content.showsFaces {
                faces(measure, moreSize: measure.words)
            } else {
                switch content.line {
                case .time(let start): clock(since: start, measure)
                case .words(let words): state(words, measure)
                }
            }
        }
        .frame(height: measure.secondLine, alignment: isSayingWords ? .top : .center)
        .padding(.top, 3 * measure.scale)
    }
    
    /// Large text: the name takes the clock's place, on two lines; what the connection does is still said.
    @ViewBuilder
    private func largeText(_ measure: Measure) -> some View {
        if measure.isSmallest, isSayingWords {
            name(size: measure.name, smallest: 10, lines: 1, measure)
        } else {
            name(size: measure.name, smallest: 15, lines: 2, measure)
        }
        
        if content.showsFaces {
            faces(measure, moreSize: measure.words)
                .padding(.top, 5 * measure.scale)
        } else if case .words(let words) = content.line {
            state(words, measure)
                .padding(.top, 3 * measure.scale)
        }
    }
    
    private func name(size: CGFloat, smallest: CGFloat, lines: Int, _ measure: Measure) -> some View {
        let name = content.person.name
        let size = Self.nameSize(name, size: size, smallest: smallest, lines: lines, into: measure.textWidth)
        let font = Self.font(size, weight: .semibold)
        return Text(name)
            .font(Font(font))
            // A word too long for a line is cut on a line of its own, never broken over two.
            .lineLimit(Self.lines(of: name, font: font, into: measure.textWidth) == nil ? 1 : lines)
            .multilineTextAlignment(.center)
            .foregroundStyle(.compound.textOnSolidPrimary)
    }
    
    /// Compound's face, body, subheadline and footnote as drawn, at the window's own scale: Compound's fonts grow with the text
    /// size alone, this card with its window.
    private static func font(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        // swiftlint:disable:next spiral_raw_font - the only one of the card, see above
        UIFont.systemFont(ofSize: size, weight: weight)
    }
    
    /// Smaller only where the whole name then fits. One that is cut anyway keeps its full size, or on two lines the size at which no
    /// word of it breaks.
    static func nameSize(_ name: String, size: CGFloat, smallest: CGFloat, lines: Int, into width: CGFloat) -> CGFloat {
        let sizes = stride(from: size, through: smallest, by: -0.5).map { size in
            (size: size, lines: Self.lines(of: name, font: font(size, weight: .semibold), into: width))
        }
        let whole = sizes.first { $0.lines.map { $0 <= lines } ?? false }
        let unbroken = lines > 1 ? sizes.first { $0.lines != nil } : nil
        return (whole ?? unbroken)?.size ?? size
    }
    
    /// Their microphone is marked beside the clock alone: words say something that outranks it.
    private func clock(since start: Date, _ measure: Measure) -> some View {
        HStack(spacing: 4 * measure.scale) {
            if content.isMuted {
                Image(systemName: "mic.slash.fill")
                    .font(Font(Self.font(measure.clock * 0.87)))
            }
            
            Text(Self.time(since: start, now: now))
                .font(Font(Self.font(measure.clock)))
                .monospacedDigit()
        }
        .lineLimit(1)
        .foregroundStyle(.compound.textOnSolidPrimary)
    }
    
    /// What the connection does, on one line or two, no word broken: longer words get smaller, then come nearer the window's sides.
    /// They are never left out.
    private func state(_ words: String, _ measure: Measure) -> some View {
        let fitting = Self.stateSize(words, size: measure.words, smallest: measure.smallestWords, into: [measure.textWidth, measure.widest])
        let size = fitting ?? measure.smallestWords
        return Text(words)
            .font(Font(Self.font(size)))
            .lineLimit(fitting == nil ? 1 : 2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.compound.textOnSolidPrimary)
            .frame(width: measure.widest)
            // The first line stands where a single one would, the second hangs under it: the face keeps its place.
            .padding(.top, measure.isLargeText ? 0 : max(0, (measure.secondLine - size * 1.2) / 2))
    }
    
    /// The first of these to hold all of it: `size` down to `smallest` in each of the widths, then smaller yet in the last, for the
    /// languages with the longest words. Nil when not even that does.
    static func stateSize(_ words: String, size: CGFloat, smallest: CGFloat, into widths: [CGFloat]) -> CGFloat? {
        func largest(_ sizes: [CGFloat], into width: CGFloat) -> CGFloat? {
            sizes.first { lines(of: words, font: font($0), into: width).map { $0 <= 2 } ?? false }
        }
        let sizes = Array(stride(from: size, to: smallest, by: -0.5)) + [smallest]
        return widths.lazy.compactMap { largest(sizes, into: $0) }.first
            ?? widths.last.flatMap { largest(Array(stride(from: smallest, through: 8, by: -0.5)), into: $0) }
    }
    
    /// The lines `text` takes; nil when a word of it is wider than a line. A line may also break after a hyphen, as in a double
    /// surname.
    static func lines(of text: String, font: UIFont, into width: CGFloat) -> Int? {
        func fits(_ text: String) -> Bool {
            (text.trimmingCharacters(in: .whitespaces) as NSString).size(withAttributes: [.font: font]).width <= width
        }
        var lines = 1
        var line = ""
        for word in text.replacing(/[\s\-]+/, with: { "\($0.output)\n" }).split(separator: "\n").map(String.init) {
            guard fits(word) else { return nil }
            if fits(line + word) {
                line += word
            } else {
                lines += 1
                line = word
            }
        }
        return lines
    }
    
    private func faces(_ measure: Measure, moreSize: CGFloat) -> some View {
        let faces = content.faces
        let gap = 2 * measure.smallEdge - 0.3 * measure.smallFace
        return HStack(spacing: 4 * measure.scale) {
            HStack(spacing: gap) {
                ForEach(Array(faces.shown.enumerated()), id: \.offset) { index, person in
                    LoadableAvatarImage(url: person.avatarURL,
                                        name: person.name,
                                        contentID: person.userID ?? person.name,
                                        avatarSize: .custom(SpiralAvatarSize.small),
                                        mediaProvider: mediaProvider)
                        .dynamicTypeSize(.large)
                        .scaleEffect(measure.smallFace / SpiralAvatarSize.small)
                        .frame(width: measure.smallFace, height: measure.smallFace)
                        .mask {
                            UnderNextFace(gap: gap, edge: measure.smallEdge, isLast: index == faces.shown.count - 1)
                                .fill(style: .init(eoFill: true))
                                .flipsForRightToLeftLayoutDirection(true)
                        }
                }
            }
            
            if faces.more > 0 {
                Text(verbatim: "+\(faces.more.formatted())")
                    .font(Font(Self.font(moreSize, weight: .semibold)))
                    .foregroundStyle(.compound.textOnSolidPrimary)
            }
        }
    }
    
    /// A small face, cut out round the next one that lies over it: the edge between them is the ground itself, a photo's too.
    private nonisolated struct UnderNextFace: Shape {
        let gap: CGFloat
        let edge: CGFloat
        let isLast: Bool
        
        func path(in face: CGRect) -> Path {
            var path = Path(face)
            if !isLast { path.addEllipse(in: face.offsetBy(dx: face.width + gap, dy: 0).insetBy(dx: -edge, dy: -edge)) }
            return path
        }
    }
    
    // MARK: - Words
    
    /// As the call screen's own timer writes it: 0:05, 12:04, 1:02:03.
    static func time(since start: Date, now: Date) -> String {
        let seconds = Duration.seconds(Int(max(0, now.timeIntervalSince(start))))
        return seconds < .seconds(3600)
            ? seconds.formatted(.time(pattern: .minuteSecond))
            : seconds.formatted(.time(pattern: .hourMinuteSecond))
    }
    
    /// Said once with the name: what the connection is doing or how long the call runs, their microphone, the recording.
    private var accessibilityState: String {
        let line = switch content.line {
        case .time(let start):
            Duration.seconds(Int(max(0, now.timeIntervalSince(start))))
                .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        case .words(let words):
            words
        }
        return [line,
                content.isMuted ? UntranslatedL10n.a11yNativeCallParticipantMuted : nil,
                content.isRecording ? UntranslatedL10n.a11yNativeCallRecording : nil]
            .compactMap(\.self)
            .joined(separator: .listSeparator)
    }
}

// MARK: - What it shows

extension NativeCallScreenViewState {
    /// What the floating window shows: a remote person's live picture, and under it the card of who that is. A group's window
    /// follows its stage (question 383), else whoever talks, else the first with a picture.
    var windowContent: NativeCallPictureInPictureController.Content {
        let pictures = videoTiles.filter { !$0.participant.isLocal && $0.source != nil }
        let staged = pictures.first { $0.participant.userID == groupFocusUserID }
        let tile = staged ?? pictures.first(where: \.participant.isSpeaking) ?? pictures.first
        return .init(source: tile?.source, card: windowCard(for: tile?.participant))
    }
    
    /// The card without a picture is of whoever holds the call screen's stage.
    private func windowCard(for pictured: NativeCallParticipant?) -> NativeCallWindowCard.Content {
        let people = humanParticipants.filter { !$0.isLocal }
        let participant = pictured ?? stagePeer ?? people.first { $0.userID == groupFocusUserID } ?? people.first
        
        return .init(person: participant.map(windowPerson) ?? .init(name: roomName, avatarURL: backdropPhotoURL),
                     roomAvatar: roomAvatar,
                     line: windowLine(for: participant),
                     link: windowLink(for: participant),
                     isMuted: participant.map { $0.role == .human && $0.isMuted } ?? false,
                     isRecording: isRecording,
                     others: scope == .group ? people.filter { $0.id != participant?.id }.map(windowPerson) : [])
    }
    
    private func windowPerson(_ participant: NativeCallParticipant) -> NativeCallWindowCard.Person {
        let profile = memberProfiles[participant.userID]
        // As the call screen's stage names them: a one-to-one call bears the person's name before their profile is read.
        let fallback = scope == .group ? NativeCallFallbackName.make(mxid: participant.userID) : roomName
        return .init(userID: participant.userID,
                     name: profile?.displayName ?? fallback,
                     avatarURL: profile?.avatarURL ?? (participant.id == stagePeer?.id ? backdropPhotoURL : nil))
    }
    
    /// Our own connection first: while it is down, nothing is known of theirs.
    private func windowLink(for participant: NativeCallParticipant?) -> NativeCallWindowCard.Content.Link {
        switch callState {
        case .reconnecting: .reconnecting
        case .onHold: .onHold
        default:
            if participant?.isOnHold == true {
                .onHold
            } else if participant?.isReconnecting == true {
                .reconnecting
            } else {
                .live
            }
        }
    }
    
    private func windowLine(for participant: NativeCallParticipant?) -> NativeCallWindowCard.Content.Line {
        // Alone, one waits, however long the call runs.
        guard callState == .connected, let participant else { return .words(statusText) }
        if let state = participant.stateText { return .words(state) }
        return callConnectedAt.map { .time(since: $0) } ?? .words(statusText)
    }
}

// MARK: - Previews

struct NativeCallWindowCard_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    private typealias Person = NativeCallWindowCard.Person
    
    static let start = Date(timeIntervalSinceReferenceDate: 0)
    static let quietVoice = NativeCallVoiceMotion.Frame(energy: 0.3, time: 1, travel: 1)
    static let loudVoice = NativeCallVoiceMotion.Frame(energy: 0.95, time: 2.2, travel: 3)
    
    private static let olena = Person(userID: "@olena:spiral.md", name: "Olena Koval", avatarURL: .mockMXCUserAvatar)
    private static let taras = Person(userID: "@taras:spiral.md", name: "Taras Hnatiuk")
    private static let assistant = Person(userID: "@assistant-olena:spiral.md", name: "Assistant")
    private static let others = [olena] + ["Marko Lys", "Iryna Boiko", "Yurii Tkach", "Dmytro Savchenko"].map {
        Person(userID: "@\($0.prefix(4).lowercased()):spiral.md", name: $0)
    }
    
    static var previews: some View {
        windows([(content(olena), nil), (content(olena), loudVoice),
                 (content(.init(userID: "@oleksandra:spiral.md", name: "Oleksandra Kovalenko-Dovhopola")) { $0.isMuted = true }, nil),
                 (content(taras) { $0.isRecording = true }, quietVoice)])
            .previewDisplayName("One to one")
        
        windows([(content(olena, .reconnecting, UntranslatedL10n.screenNativeCallStatusReconnecting), nil),
                 (content(olena, .onHold, UntranslatedL10n.screenNativeCallStatusOnHold) { $0.isRecording = true }, nil),
                 (content(assistant), loudVoice),
                 (content(.init(name: "Olena Koval"), .live, UntranslatedL10n.screenNativeCallStatusRinging) {
                     $0.roomAvatar = .direct(id: "!dm:spiral.md", name: "Olena Koval", avatarURL: nil)
                 }, nil)])
            .previewDisplayName("States")
        
        windows([(content(taras) { $0.others = others }, loudVoice),
                 (content(olena) { $0.others = Array(others.suffix(2)); $0.isRecording = true }, nil),
                 // Two lines, and the face where it was.
                 (content(taras, .reconnecting, "Verbindung wird wiederhergestellt …") { $0.others = others }, nil),
                 (content(.init(name: "Design team"), .live, UntranslatedL10n.screenNativeCallStatusWaiting), nil)])
            .previewDisplayName("Group")
        
        // The iPhone's smallest window and a drawn-out one.
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                window(content(taras) { $0.isMuted = true; $0.isRecording = true }, nil, width: 110)
                window(content(olena, .reconnecting, "Verbindung wird wiederhergestellt …"), nil, width: 110)
            }
            window(content(olena) { $0.isRecording = true }, loudVoice, width: 230)
        }
        .padding()
        .background(.compound.bgSubtleSecondary)
        .previewDisplayName("Smallest and largest")
    }
    
    static func content(_ person: NativeCallWindowCard.Person,
                        _ link: NativeCallWindowCard.Content.Link = .live,
                        _ words: String? = nil,
                        change: (inout NativeCallWindowCard.Content) -> Void = { _ in }) -> NativeCallWindowCard.Content {
        var content = NativeCallWindowCard.Content(person: person,
                                                   roomAvatar: .room(id: "!room:spiral.md", name: person.name, avatarURL: nil),
                                                   line: words.map { .words($0) } ?? .time(since: start),
                                                   link: link)
        change(&content)
        return content
    }
    
    static func window(_ content: NativeCallWindowCard.Content, _ frame: NativeCallVoiceMotion.Frame?, width: CGFloat) -> some View {
        NativeCallWindowCard(content: content, now: start + 724, mediaProvider: MediaProviderMock(.init()),
                             stillFrame: frame ?? .init(energy: 0, time: 0, travel: 0))
            .frame(width: width, height: width * NativeCallWindowCard.drawnSize.height / NativeCallWindowCard.drawnSize.width)
            .clipShape(.rect(cornerRadius: width * 0.21))
    }
    
    private static func windows(_ windows: [(NativeCallWindowCard.Content, NativeCallVoiceMotion.Frame?)]) -> some View {
        LazyVGrid(columns: [GridItem(.fixed(NativeCallWindowCard.drawnSize.width), spacing: 16), GridItem(.fixed(NativeCallWindowCard.drawnSize.width))], spacing: 16) {
            ForEach(Array(windows.enumerated()), id: \.offset) { _, item in
                window(item.0, item.1, width: NativeCallWindowCard.drawnSize.width)
            }
        }
        .padding()
        .background(.compound.bgSubtleSecondary)
    }
}
