//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

nonisolated struct InfoPlistReader {
    private enum Keys {
        static let appGroupIdentifier = "appGroupIdentifier"
        static let baseBundleIdentifier = "baseBundleIdentifier"
        static let keychainAccessGroupIdentifier = "keychainAccessGroupIdentifier"
        static let bundleShortVersion = "CFBundleShortVersionString"
        static let bundleDisplayName = "CFBundleDisplayName"
        static let productionAppName = "productionAppName"
        static let isNightlyBuild = "isNightlyBuild"
        static let utExportedTypeDeclarationsKey = "UTExportedTypeDeclarations"
        static let utTypeIdentifierKey = "UTTypeIdentifier"
        static let utDescriptionKey = "UTTypeDescription"
        static let backgroundModes = "UIBackgroundModes" // AGENT-PLATFORM (Brief 0078)
        
        static let bundleURLTypes = "CFBundleURLTypes"
        static let bundleURLName = "CFBundleURLName"
        static let bundleURLSchemes = "CFBundleURLSchemes"
        
        // AGENT-PLATFORM (Brief 0083 L1b): no classicApp* keys, Element Classic's import is gone.
    }
    
    private enum Values {
        static let mentionPills = "Mention Pills"
        static let customEmoticons = "Custom Emoticons"
    }
    
    /// Info.plist reader on the bundle object that contains the current executable.
    static let main = InfoPlistReader(bundle: .main)
    
    /// Info.plist reader on the bundle object that contains the main app executable.
    static let app = InfoPlistReader(bundle: .app)
    
    private let bundle: Bundle
    
    /// Initializer
    /// - Parameter bundle: bundle to read values from
    init(bundle: Bundle) {
        self.bundle = bundle
    }
    
    /// App group identifier set in Info.plist of the target
    var appGroupIdentifier: String {
        infoPlistValue(forKey: Keys.appGroupIdentifier)
    }
    
    /// Base bundle identifier set in Info.plist of the target
    var baseBundleIdentifier: String {
        infoPlistValue(forKey: Keys.baseBundleIdentifier)
    }
    
    /// Keychain access group identifier set in Info.plist of the target
    var keychainAccessGroupIdentifier: String {
        infoPlistValue(forKey: Keys.keychainAccessGroupIdentifier)
    }
    
    /// Bundle executable of the target
    var bundleExecutable: String {
        infoPlistValue(forKey: kCFBundleExecutableKey as String)
    }
    
    /// Bundle identifier of the target
    var bundleIdentifier: String {
        infoPlistValue(forKey: kCFBundleIdentifierKey as String)
    }
    
    /// Bundle short version string of the target
    var bundleShortVersionString: String {
        infoPlistValue(forKey: Keys.bundleShortVersion)
    }
    
    /// Bundle version of the target
    var bundleVersion: String {
        infoPlistValue(forKey: kCFBundleVersionKey as String)
    }
    
    /// Bundle display name of the target
    var bundleDisplayName: String {
        infoPlistValue(forKey: Keys.bundleDisplayName)
    }
    
    /// The name of the non-X app when it becomes production ready.
    var productionAppName: String {
        infoPlistValue(forKey: Keys.productionAppName)
    }
    
    // periphery:ignore - only used in release builds
    /// Whether or not the build is from the Nightly stream.
    var isNightlyBuild: Bool {
        infoPlistValue(forKey: Keys.isNightlyBuild)
    }
    
    // AGENT-PLATFORM (Brief 0078): what `LiveLocationManager` may ask CoreLocation for.
    /// The background modes the target declares (`UIBackgroundModes`).
    var backgroundModes: [String] {
        infoPlistValue(forKey: Keys.backgroundModes) ?? []
    }
    
    // MARK: - Custom App Scheme
    
    var appScheme: String {
        customSchemeForName("Application")
    }

    // AGENT-PLATFORM (security pass): `appScheme` is only the first scheme; `spiral` comes after it.
    /// Every URL scheme the target registers in `CFBundleURLTypes`.
    var urlSchemes: [String] {
        let urlTypes: [[String: Any]] = infoPlistValue(forKey: Keys.bundleURLTypes) ?? []
        return urlTypes.flatMap { $0[Keys.bundleURLSchemes] as? [String] ?? [] }
    }

    // MARK: - Mention Pills
    
    /// Mention Pills UTType
    var pillsUTType: String {
        let exportedTypes: [[String: Any]] = infoPlistValue(forKey: Keys.utExportedTypeDeclarationsKey)
        guard let mentionPills = exportedTypes.first(where: { $0[Keys.utDescriptionKey] as? String == Values.mentionPills }),
              let utType = mentionPills[Keys.utTypeIdentifierKey] as? String else {
            fatalError("Add properly \(Values.mentionPills) exported type into your target's Info.plist")
        }
        
        // The pills type is formed from the baseBundleIdentifier, however weirdly, if a fork sets that with a value
        // that includes one or more uppercase characters, pill rendering breaks. If we lowercase the type identifier
        // the bug is fixed, even though the value used in the fork's Info.plist no longer matches the value returned.
        // Maybe in the future the fork should set their own PILLS_UT_TYPE_IDENTIFIER, but for now this works 🤷‍♂️🤷‍♂️🤷‍♂️
        return utType.lowercased()
    }
    
    // MARK: - Custom Emoticons
    
    /// Custom Emoticons UTType, lowercased for the same reason as ``pillsUTType``.
    var emoticonsUTType: String {
        let exportedTypes: [[String: Any]] = infoPlistValue(forKey: Keys.utExportedTypeDeclarationsKey)
        guard let customEmoticons = exportedTypes.first(where: { $0[Keys.utDescriptionKey] as? String == Values.customEmoticons }),
              let utType = customEmoticons[Keys.utTypeIdentifierKey] as? String else {
            fatalError("Add properly \(Values.customEmoticons) exported type into your target's Info.plist")
        }
        
        return utType.lowercased()
    }
    
    // AGENT-PLATFORM (Brief 0083 L1b): no "Sign in with Classic app" section.
    
    // MARK: - Private
    
    @_disfavoredOverload // Make sure optional types default to the optional version below.
    private func infoPlistValue<T>(forKey key: String) -> T {
        guard let result = bundle.object(forInfoDictionaryKey: key) as? T else {
            fatalError("Add \(key) into your target's Info.plist")
        }
        return result
    }
    
    private func infoPlistValue<T>(forKey key: String) -> T? {
        bundle.object(forInfoDictionaryKey: key) as? T
    }
    
    private func infoPlistValue(forKey key: String) -> Bool {
        // Build setting values are stored as strings ("YES"/"NO")…
        (infoPlistValue(forKey: key) as NSString).boolValue
    }
    
    private func customSchemeForName(_ name: String) -> String {
        let urlTypes: [[String: Any]] = infoPlistValue(forKey: Keys.bundleURLTypes)
        
        guard let urlType = urlTypes.first(where: { $0[Keys.bundleURLName] as? String == name }),
              let urlSchemes = urlType[Keys.bundleURLSchemes] as? [String],
              let scheme = urlSchemes.first else {
            fatalError("Invalid custom application scheme configuration")
        }
        
        return scheme
    }
}
