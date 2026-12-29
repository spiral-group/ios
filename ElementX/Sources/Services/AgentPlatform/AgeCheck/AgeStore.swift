//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md): what the App Store says of the person, for the SDK's rule
// (`spiralAgeCheck`). Nothing here is logged: not the law, not an answer, not an error.

import DeclaredAgeRange
import MatrixRustSDK
import UIKit

protocol AgeStoreProtocol: AnyObject, Sendable {
    /// Whether a law on app stores applies to the person. Shows nothing.
    func law() async -> SpiralAgeLaw
    /// The person's age range. The system may ask them on a sheet of its own.
    func age() async -> SpiralAgeAnswer
}

final class AppleAgeStore: AgeStoreProtocol {
    /// The one gate asked for, so the store says «18 or over», «under 18» and no more.
    private static let adultAge = 18
    
    private let isConnected: () -> Bool
    private let presentingViewController: () -> UIViewController?
    
    init(isConnected: @escaping () -> Bool, presentingViewController: @escaping () -> UIViewController?) {
        self.isConnected = isConnected
        self.presentingViewController = presentingViewController
    }
    
    func law() async -> SpiralAgeLaw {
        guard #available(iOS 26.2, *) else { return .unknown }
        var readings = await [try? AgeRangeService.shared.isEligibleForAgeFeatures]
        if #available(iOS 26.4, *) {
            await readings.append(try? AgeRangeService.shared.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired))
        }
        return Self.law(from: readings)
    }
    
    func age() async -> SpiralAgeAnswer {
        guard isConnected() else { return .error }
        guard #available(iOS 26.2, *), let presentingViewController = presentingViewController() else { return .error }
        do {
            switch try await AgeRangeService.shared.requestAgeRange(ageGates: Self.adultAge, in: presentingViewController) {
            case .sharing(let range):
                return .shared(lowerBound: range.lowerBound.map(Int32.init(clamping:)), upperBound: range.upperBound.map(Int32.init(clamping:)))
            case .declinedSharing:
                return .notShared
            @unknown default:
                return .error
            }
        } catch {
            return Self.answer(to: error, isConnected: isConnected())
        }
    }
    
    /// Either of Apple's two questions answered yes is a law that applies. No counts only when all of them answered.
    static func law(from readings: [Bool?]) -> SpiralAgeLaw {
        if readings.contains(true) {
            .applies
        } else if readings.contains(nil) {
            .unknown
        } else {
            .doesNotApply
        }
    }
    
    /// The store's own refusals, `notAvailable` among them, say that the person didn't share. Only a failure to reach
    /// the store is an error. Before iOS 27 the store has no word for it, so a refusal without a connection is none.
    static func answer(to error: Error, isConnected: Bool) -> SpiralAgeAnswer {
        guard isConnected, #available(iOS 26.0, *), let error = error as? AgeRangeService.Error else { return .error }
        if #available(iOS 27.0, *), error == .network {
            return .error
        }
        return .notShared
    }
}
