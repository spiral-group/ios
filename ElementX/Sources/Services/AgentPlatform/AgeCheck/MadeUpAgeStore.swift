//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a made-up App Store answer, for a walk through the real rule and the real screens. Picked in
// Developer options, in Debug and Staging builds only.

#if DEBUG || SPIRAL_STAGING
import MatrixRustSDK
import SwiftUI

final class MadeUpAgeStore: AgeStoreProtocol {
    enum Answer: String, CaseIterable, Identifiable {
        case adult = "18 or over"
        case minor = "Under 18"
        case declined = "Not shared"
        case noConnection = "No connection"
        case noLaw = "No law applies"
        case unknownLaw = "Unknown whether a law applies"
        
        var id: String {
            rawValue
        }
        
        private static let key = "SpiralMadeUpStoreAnswer"
        
        /// `nil` asks the App Store. In the app's own defaults, not the App Group's.
        static var current: Answer? {
            get { UserDefaults.standard.string(forKey: key).flatMap(Answer.init) }
            set { UserDefaults.standard.set(newValue?.rawValue, forKey: key) }
        }
    }
    
    private let store: AgeStoreProtocol
    
    init(insteadOf store: AgeStoreProtocol) {
        self.store = store
    }
    
    func law() async -> SpiralAgeLaw {
        switch Answer.current {
        case nil: await store.law()
        case .noLaw: .doesNotApply
        case .unknownLaw: .unknown
        default: .applies
        }
    }
    
    func age() async -> SpiralAgeAnswer {
        switch Answer.current {
        case nil: await store.age()
        case .adult: .shared(lowerBound: 18, upperBound: nil)
        case .minor: .shared(lowerBound: nil, upperBound: 18)
        case .declined: .notShared
        case .noConnection, .noLaw, .unknownLaw: .error
        }
    }
}

/// The picker in Developer options: the next check reads it.
struct MadeUpAgeStoreSection: View {
    @State private var answer = MadeUpAgeStore.Answer.current
    
    var body: some View {
        Section {
            Picker("App Store's answer", selection: $answer) {
                Text("The real one").tag(MadeUpAgeStore.Answer?.none)
                ForEach(MadeUpAgeStore.Answer.allCases) { answer in
                    Text(answer.rawValue).tag(Optional(answer))
                }
            }
            .onChange(of: answer) { _, answer in
                MadeUpAgeStore.Answer.current = answer
            }
        } header: {
            Text("Age check")
        } footer: {
            Text("Used by the next check: creating an account, signing in, «Check again» or the app's next start.")
        }
    }
}
#endif
