import Foundation
import Testing

/// The string catalog compiled into both apps. French is the source language (keys are
/// the French text); every key needs an English translation with the same placeholders,
/// or English and other-language Macs would show French or crash on a format mismatch.
struct LocalizationCatalogTests {
    private static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/MoraxCockpit/Resources/Localizable.xcstrings")

    private struct Catalog: Decodable {
        let sourceLanguage: String
        let strings: [String: Entry]
    }

    private struct Entry: Decodable {
        let localizations: [String: Localization]?
    }

    private struct Localization: Decodable {
        let stringUnit: StringUnit?
    }

    private struct StringUnit: Decodable {
        let state: String
        let value: String
    }

    private func loadCatalog() throws -> Catalog {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: Self.catalogURL))
    }

    /// Placeholder types in order of argument, positional ones (`%2$@`) put back in place.
    static func placeholders(in text: String) -> [String] {
        let pattern = /%(?:(\d+)\$)?(?:ll|l|h)?([@dDuUxXoOfFeEgGcCsSp%])/
        var sequential: [String] = []
        var positional: [Int: String] = [:]
        for match in text.matches(of: pattern) {
            let type = String(match.output.2)
            if type == "%" { continue }
            let normalized = type == "@" ? "@" : (["f", "F", "e", "E", "g", "G"].contains(type) ? "f" : "d")
            if let index = match.output.1.flatMap({ Int($0) }) {
                positional[index] = normalized
            } else {
                sequential.append(normalized)
            }
        }
        if positional.isEmpty { return sequential }
        return positional.keys.sorted().compactMap { positional[$0] }
    }

    @Test("The catalog's source language is French")
    func sourceLanguageIsFrench() throws {
        #expect(try loadCatalog().sourceLanguage == "fr")
    }

    @Test("Every key has a translated English value")
    func everyKeyHasEnglish() throws {
        let missing = try loadCatalog().strings
            .filter { $0.value.localizations?["en"]?.stringUnit?.state != "translated" }
            .map(\.key)
            .sorted()
        #expect(missing.isEmpty, "Keys without English: \(missing.prefix(20))")
    }

    @Test("English values keep the key's placeholders")
    func placeholdersMatch() throws {
        let mismatched = try loadCatalog().strings.compactMap { key, entry -> String? in
            guard let value = entry.localizations?["en"]?.stringUnit?.value else { return nil }
            return Self.placeholders(in: key) == Self.placeholders(in: value) ? nil : key
        }
        #expect(mismatched.isEmpty, "Placeholder mismatch: \(mismatched.sorted().prefix(20))")
    }

    @Test("Placeholder parsing reads positional arguments in argument order")
    func positionalPlaceholders() {
        #expect(Self.placeholders(in: "%@ sur %lld") == ["@", "d"])
        #expect(Self.placeholders(in: "%2$lld of %1$@") == ["@", "d"])
        #expect(Self.placeholders(in: "100 %% %lf") == ["f"])
    }
}
