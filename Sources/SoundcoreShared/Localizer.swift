import Foundation

/// Both executables own their translations. A packaged app or extension has no SwiftPM sidecar.
package struct Localizer: Sendable {
    private let bundle: Bundle
    private let locale: Locale

    package init(module: @autoclosure () -> Bundle) {
        if ["app", "appex"].contains(Bundle.main.bundleURL.pathExtension) {
            bundle = .main
            locale = .current
        } else {
            // A command-line main bundle can force English on every other bundle in the process.
            let resources = module()
            let language = Bundle.preferredLocalizations(from: resources.localizations,
                                                          forPreferences: Locale.preferredLanguages).first ?? "en"
            let url = resources.url(forResource: language, withExtension: "lproj")
            bundle = url.flatMap(Bundle.init(url:)) ?? resources
            locale = Locale(identifier: language)
        }
    }

    package func callAsFunction(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: bundle, locale: locale)
    }

    package func name(_ key: String, fallback: String? = nil) -> String {
        bundle.localizedString(forKey: key, value: fallback, table: nil)
    }
}
