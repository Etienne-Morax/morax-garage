import CryptoKit
import Foundation

/// Proof Key for Code Exchange (RFC 7636), S256 only, plus the OAuth `state` value.
public enum MoraxOnePKCE {
    /// 32 random bytes give a 43-character verifier, the length RFC 7636 recommends.
    private static let verifierByteCount = 32
    private static let stateByteCount = 16
    private static let verifierLengthRange = 43...128
    private static let unreservedCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
    )

    public static let challengeMethod = "S256"

    public static func makeVerifier() -> String {
        base64URLEncoded(randomBytes(count: verifierByteCount))
    }

    /// `BASE64URL(SHA256(ASCII(verifier)))`, without padding.
    public static func challenge(for verifier: String) -> String {
        base64URLEncoded(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func makeState() -> String {
        base64URLEncoded(randomBytes(count: stateByteCount))
    }

    public static func isValidVerifier(_ verifier: String) -> Bool {
        verifierLengthRange.contains(verifier.count)
            && verifier.unicodeScalars.allSatisfy { unreservedCharacters.contains($0) }
    }

    static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecoded(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }

    /// `SystemRandomNumberGenerator` is the platform CSPRNG on Apple systems.
    private static func randomBytes(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
