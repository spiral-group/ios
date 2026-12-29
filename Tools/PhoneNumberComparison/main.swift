//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): runs the list `Cases.java` printed through the app's own `PhoneNumberNormalizer` and
// prints where the two differ. Fails when a number comes out as another one, or one that Google refuses is let through.
//

import Foundation

let cases = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    .split(separator: "\n")
    .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
var counts = ["same": 0, "missed": 0, "wrong": 0, "extra": 0]
for (region, cases) in Dictionary(grouping: cases, by: { $0[0] }) {
    let results = PhoneNumberNormalizer().normalize(cases.map { $0[1] }, region: region == "-" ? nil : region)
    for (one, result) in zip(cases, results) {
        let (written, expected) = (one[1], one[2])
        let kind = result ?? "" == expected ? "same" : result == nil ? "missed" : expected.isEmpty ? "extra" : "wrong"
        counts[kind, default: 0] += 1
        if kind != "same" {
            print(kind, region, written, "Google: \(expected)", "ours: \(result ?? "")", separator: "\t")
        }
    }
}

print("\(cases.count) numbers: \(counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))")
exit(counts["wrong"] == 0 && counts["extra"] == 0 ? 0 : 1)
