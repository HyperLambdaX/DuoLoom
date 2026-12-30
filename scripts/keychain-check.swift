// Built twice by scripts/test-keychain.sh, so the two programs are to the keychain what two
// releases of DuoLoom are. Works on a throwaway keychain only; the keys are made up.
import Foundation
import Security

@main
struct KeychainCheck {
    static let service = "io.github.hyperlambdax.duoloom.api-key.check"
    static let binding = CredentialBinding(
        serviceID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!, type: .custom,
        endpoint: try! ServiceEndpoint(baseURL: "https://example.com/v1")
    )

    static func main() async {
        // No prompt may appear, and nothing may reach the real keychain.
        SecKeychainSetUserInteractionAllowed(false)
        let keychain = throwawayKeychain()
        let store = KeychainCredentialStore(service: service)

        for step in CommandLine.arguments.dropFirst(2) {
            let parts = step.split(separator: "=").map(String.init)
            let result: String
            do throws(CredentialIssue) {
                switch parts[0] {
                case "save": try await store.save(parts[1], for: binding); result = "saved"
                case "read": result = try await KeychainCredentialStore(service: service).key(for: binding)
                case "delete": try await store.delete(serviceID: binding.serviceID); result = "deleted"
                case "lock": result = SecKeychainLock(keychain) == errSecSuccess ? "locked" : "not locked"
                case "unlock": result = SecKeychainUnlock(keychain, 4, "test", true) == errSecSuccess ? "unlocked" : "not unlocked"
                case "items": result = accounts().joined(separator: ",")
                default: fatalError("unknown step \(step)")
                }
            } catch { result = "\(error)" }
            print(result)
        }
    }

    static func throwawayKeychain() -> SecKeychain {
        let expected = CommandLine.arguments[1]
        var keychain: SecKeychain?
        var length: UInt32 = 1024
        var path = [CChar](repeating: 0, count: 1024)
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain,
              SecKeychainGetPath(keychain, &length, &path) == errSecSuccess, String(cString: path) == expected
        else { fatalError("the default keychain is not the throwaway one") }
        return keychain
    }

    static func accounts() -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnAttributes: true, kSecUseDataProtectionKeychain: false,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return ["none"] }
        return (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
}
