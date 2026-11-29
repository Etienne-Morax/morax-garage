import Foundation

/// Where Garage reaches Morax One, the optional account link that turns finished
/// cleanups into "Mac maintained" facts for Morax The Game.
///
/// The link stays invisible and inert unless a public OAuth client id is configured.
/// Builds distributed by Morax One carry it in Info.plist (`MoraxOneClientID`, written
/// by `scripts/build_app.sh` from `MORAX_ONE_CLIENT_ID`); a local build can set it with
/// `defaults write com.morax.garage moraxOneClientID <id>`. Public builds have neither,
/// and the id never lives in the source tree.
public struct MoraxOneConfiguration: Sendable, Equatable {
    public static let infoPlistKey = "MoraxOneClientID"
    public static let defaultsKey = "moraxOneClientID"

    /// Supabase Auth of the morax-one project, which runs the OAuth 2.1 server. Public.
    public static let defaultIssuer = URL(string: "https://jxlxkoylujctiipekflz.supabase.co/auth/v1")!
    /// Hub route that accepts a signed-in user's own signals; the app is derived from the client.
    public static let defaultSignalsEndpoint = URL(string: "https://morax.one/api/signals/self")!

    public static let callbackScheme = "moraxgarage"
    public static let redirectURI = "moraxgarage://oauth/callback"
    public static let scopes = "openid email"

    private static let maximumClientIDLength = 200
    private static let clientIDCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")

    public let clientID: String
    public let issuer: URL
    public let signalsEndpoint: URL

    public init(clientID: String, issuer: URL = Self.defaultIssuer, signalsEndpoint: URL = Self.defaultSignalsEndpoint) {
        self.clientID = clientID
        self.issuer = issuer
        self.signalsEndpoint = signalsEndpoint
    }

    /// The configured link, or `nil` when no usable client id is set: the feature is then hidden.
    /// A user default wins over the bundle value so a local build can opt in without rebuilding.
    public static func resolve(bundle: Bundle = .main, defaults: UserDefaults = .standard) -> MoraxOneConfiguration? {
        let candidates = [
            defaults.string(forKey: defaultsKey),
            bundle.object(forInfoDictionaryKey: infoPlistKey) as? String
        ]
        let clientID = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let clientID, isValidClientID(clientID) else { return nil }
        return MoraxOneConfiguration(clientID: clientID)
    }

    static func isValidClientID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= maximumClientIDLength else { return false }
        return value.unicodeScalars.allSatisfy { clientIDCharacters.contains($0) }
    }
}
