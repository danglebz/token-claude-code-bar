import Foundation
import Security

/// Claude Code stores its OAuth credentials in the login keychain under
/// "Claude Code-credentials". Reading it from another app triggers the standard
/// macOS keychain prompt once; choosing "Always Allow" makes it silent after.
enum Keychain {
    private static let service = "Claude Code-credentials"

    struct Credentials {
        let accessToken: String
        let expiresAt: Date?

        var isExpired: Bool {
            guard let expiresAt else { return false }
            return Date() >= expiresAt
        }
    }

    enum Failure: Error, CustomStringConvertible {
        case notFound(OSStatus)
        case malformed

        var description: String {
            switch self {
            case .notFound(let status):
                let detail = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
                return "keychain item '\(service)' unavailable: \(detail)"
            case .malformed:
                return "keychain item '\(service)' did not contain claudeAiOauth.accessToken"
            }
        }
    }

    static func claudeCredentials() throws -> Credentials {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            throw Failure.notFound(status)
        }

        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { throw Failure.malformed }

        // expiresAt is milliseconds since epoch.
        let expiry = (oauth["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return Credentials(accessToken: token, expiresAt: expiry)
    }
}
