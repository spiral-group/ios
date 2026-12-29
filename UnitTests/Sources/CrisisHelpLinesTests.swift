//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing

/// The numbers of an assistant's crisis answer can be tapped, in the message as the chat draws it.
@MainActor
struct CrisisHelpLinesTests {
    private nonisolated static let ukraine = "0 800 21 01 60 → tel:0800210160"
    private nonisolated static let us = "988 → tel:988"
    
    // swiftlint:disable line_length
    /// The server's fixed answers and its test's Polish line, word for word.
    private nonisolated static let english = "I'm an AI and can't help in a crisis, but people can, right now. If you are in danger, call your local emergency number. Free help lines, day and night: Ukraine 0 800 21 01 60, the US 988 (call or text), other countries findahelpline.com. If you can, tell someone near you how you feel."
    private nonisolated static let ukrainian = "Я штучний інтелект і не можу допомогти в кризі, але люди можуть — просто зараз. Якщо ви в небезпеці, телефонуйте 112 або на місцевий номер екстреної допомоги. Безкоштовні лінії підтримки, цілодобово: Україна 0 800 21 01 60, США 988 (дзвінок або повідомлення), інші країни findahelpline.com. Якщо можете, розкажіть комусь поруч, що з вами."
    private nonisolated static let polish = "Jestem AI. Ukraina 0 800 21 01 60, USA 988, inne kraje findahelpline.com."
    // swiftlint:enable line_length
    
    private let builder = AttributedStringBuilder(cacheKey: "CrisisHelpLinesTests", mentionBuilder: MentionBuilder(), permalinkBuilder: PermalinkBuilder(userSettings: .mock()))
    
    @Test(arguments: [english, ukrainian, polish])
    func bothNumbersOfACrisisAnswerCanBeTapped(text: String) {
        #expect(calls(builder.fromPlain(text)) == [Self.ukraine, Self.us])
        #expect(calls(builder.fromHTML("<p>\(text)</p>")) == [Self.ukraine, Self.us])
    }
    
    @Test(arguments: ["0 800 21 01 60", "0800210160", "0-800-21-01-60", "0 800 210 160",
                      "0\u{A0}800\u{A0}21\u{A0}01\u{A0}60", "0\u{202F}800\u{202F}21\u{202F}01\u{202F}60", "0\u{2011}800\u{2011}210\u{2011}160"])
    func theUkrainianLineIsFoundHoweverItIsWritten(number: String) {
        #expect(calls(builder.fromPlain("Телефонуйте \(number).")) == ["\(number) → tel:0800210160"])
    }
    
    @Test
    func theUSLineCountsOnlyBesideAHelpLine() {
        #expect(calls(builder.fromPlain("The flat costs 988 a month.")) == [])
        #expect(calls(builder.fromPlain("Call 988. More: findahelpline.com")) == [Self.us])
        #expect(calls(builder.fromPlain("0 800 21 01 60 or 988")) == [Self.ukraine, Self.us])
        // The hours beside a number and the marks around it are no part of it.
        #expect(calls(builder.fromPlain("Ukraine 0 800 21 01 60 – 24/7, US 988 24/7")) == [Self.ukraine, Self.us])
        #expect(calls(builder.fromPlain("24/7 988, findahelpline.com")) == [Self.us])
        #expect(calls(builder.fromPlain("Lifeline (988), or \"988\": findahelpline.com")) == [Self.us, Self.us])
        #expect(calls(builder.fromHTML("<ul><li>US: 988</li><li>findahelpline.com</li></ul>")) == [Self.us])
    }
    
    @Test(arguments: ["1988", "988-123", "9881", "+988", "12.988", "988,5", "1,988", "988th", "https://spiral.md/988",
                      "0 800 21 01 601", "10 800 21 01 60", "+0 800 21 01 60", "0 800 555 01 02",
                      "050 988 12 34", "+380 98 988 12 34", "050\u{A0}988\u{A0}12\u{A0}34"])
    func digitsOfSomethingLongerAreNotTheLine(other: String) {
        #expect(calls(builder.fromPlain("\(other) findahelpline.com")) == [])
    }
    
    @Test
    func anAssistantsMarkdownListKeepsBothNumbers() {
        let body = "Please call now:\n\n- Ukraine: **0 800 21 01 60**\n- US: **988**\n- Other countries: findahelpline.com"
        #expect(calls(builder.fromHTML(SpiralAgentMarkdown.html(fromBody: body) ?? "")) == [Self.ukraine, Self.us])
    }
    
    @Test
    func aLinkOverTheDigitsAndCodeStayAsTheyAre() {
        #expect(calls(builder.fromHTML("<a href=\"https://spiral.md\">988</a> findahelpline.com")) == [])
        #expect(calls(builder.fromHTML("<code>988</code> findahelpline.com")) == [])
    }
    
    private func calls(_ string: AttributedString?) -> [String] {
        guard let string else { return ["no text"] }
        return string.runs.compactMap { run in
            guard let link = run.link, link.scheme == "tel" else { return nil }
            return "\(String(string[run.range].characters)) → \(link.absoluteString)"
        }
    }
}
