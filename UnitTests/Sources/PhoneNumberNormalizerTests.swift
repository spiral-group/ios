//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): a number has one E.164, the same as on Android and on the server. The expected values
// are Google's libphonenumber 9.0.46's, which Android bundles.
//

@testable import Spiral
import Testing

struct PhoneNumberNormalizerTests {
    private let normalizer = PhoneNumberNormalizer()
    
    @Test(arguments: ["+380501234567", "+380 50 123 45 67", "+38 (050) 123-45-67", "050 123 45 67", "0501234567", "00380501234567", "380501234567",
                      "+380 (0)50 123 45 67", "+38 0 50 123 45 67", "＋380501234567", "+٣٨٠٥٠١٢٣٤٥٦٧", "٠٥٠١٢٣٤٥٦٧", "tel:+380501234567", "++380501234567", "(+380) 50.123.45.67", "+380501234567,,12", "+380 50 123 45 67 ext. 12"])
    func theWaysOneNumberIsWrittenCollapseToOne(written: String) {
        #expect(normalizer.normalize([written], region: "UA") == ["+380501234567"])
    }
    
    /// What copying a number from another app puts around it.
    @Test
    func invisibleMarksAreNoPartOfANumber() {
        #expect(normalizer.normalize(["\u{202A}+380 50 123 45 67\u{202C}", "\u{200E}050\u{00A0}123\u{00A0}45\u{00A0}67", "\u{2066}+380501234567\u{2069}"], region: "UA")
            == ["+380501234567", "+380501234567", "+380501234567"])
    }
    
    @Test(arguments: [("(650) 253-0000", "US", "+16502530000"), ("030 901820", "DE", "+4930901820"), ("8 (912) 345-67-89", "RU", "+79123456789"),
                      ("06 698 12345", "IT", "+390669812345"), ("011 15 2345-6789", "AR", "+5491123456789"), ("050 123 45 67", "ua", "+380501234567"),
                      ("0450 00 12 34", "BE", "+32450001234")])
    func aNationalNumberTakesTheGivenRegion(written: String, region: String, expected: String) {
        #expect(normalizer.normalize([written], region: region) == [expected])
    }
    
    /// Countries that share a code are read as the greatest of them (Rust's `ReadBook.region`): a number valid in any of them is
    /// one, or a person's neighbours would be nobody.
    @Test(arguments: [("8 701 123 45 67", "RU", "+77011234567"), ("8 (912) 345-67-89", "RU", "+79123456789"), ("(204) 234-5678", "US", "+12042345678"),
                      ("(876) 312-3456", "US", "+18763123456")])
    func aNumberValidInACountryWithTheSameCodeIsOne(written: String, region: String, expected: String) {
        #expect(normalizer.normalize([written], region: region) == [expected])
    }
    
    @Test(arguments: [("+1 650-253-0000", "+16502530000"), ("+229 01 95 12 34 56", "+2290195123456"), ("+54 9 11 2345 6789", "+5491123456789"), ("+39 06 698 12345", "+390669812345"),
                      ("+7 912 345 67 89", "+79123456789")])
    func anInternationalNumberIgnoresTheRegion(written: String, expected: String) {
        for region in ["UA", "US", "IT", nil] {
            #expect(normalizer.normalize([written], region: region) == [expected], "\(region ?? "none")")
        }
    }
    
    @Test
    func whatIsNoValidNumberIsNotSent() {
        for written in ["12", "", "  ", "not a number", "*100#", "+999 123 456 789", "101", "+650 253 0000", "+380501234567#", "+43 664123456 (work)"] {
            #expect(normalizer.normalize([written], region: "UA") == [nil], "\(written)")
        }
        #expect(normalizer.normalize(["0501234567", "(268) 464-1234", "12023123456"], region: nil) == [nil, nil, nil], "no region to read them by")
    }
    
    /// A contact's card hands back the number as it is written there, and nobody says of which country.
    @Test(arguments: [("(650) 253-0000", "+16502530000"), ("030 901820", "+4930901820"), ("06 698 12345", "+390669812345"), ("011 15 2345-6789", "+5491123456789"),
                      ("050 123 45 67", "+380501234567"), ("8 701 123 45 67", "+77011234567"), ("8 (912) 345-67-89", "+79123456789"), ("(876) 312-3456", "+18763123456"),
                      ("+380 50 123 45 67", "+380501234567"), ("+38 (050) 123-45-67", "+380501234567")])
    func aNumberAsItIsWrittenIsKnownAgain(written: String, expected: String) {
        let numbers: Set = ["+16502530000", "+4930901820", "+390669812345", "+5491123456789", "+380501234567", "+77011234567", "+79123456789", "+18763123456",
                            "+380671234567", "+48501234567"]
        #expect(normalizer.numbers(numbers, writtenAs: written) == [expected])
        #expect(normalizer.numbers(numbers.subtracting([expected]), writtenAs: written).isEmpty)
    }
    
    @Test(arguments: ["", "67", "4567", "112", "not a number"])
    func whatIsNoNumberIsNobodys(written: String) {
        #expect(normalizer.numbers(["+380501234567"], writtenAs: written).isEmpty)
    }
    
    /// Each answer stays at its number's place, by which the contact is found again.
    @Test
    func theOrderIsKept() {
        #expect(normalizer.normalize(["050 123 45 67", "nobody", "+1 650-253-0000"], region: "UA") == ["+380501234567", nil, "+16502530000"])
    }
}
