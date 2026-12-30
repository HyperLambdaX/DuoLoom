import Foundation
import Security

/// Where a key may be sent. It is stored next to the key and compared before every request,
/// so editing the preferences cannot redirect a key (SPEC §6).
nonisolated struct CredentialBinding: Codable, Hashable, Sendable {
    let serviceID: UUID
    let type: ServiceType
    let endpoint: ServiceEndpoint
}

nonisolated enum CredentialIssue: Error, Equatable, Sendable {
    /// Nothing is stored for this service.
    case missing
    /// The stored key was entered for another type or address.
    case boundElsewhere
    /// The user, or the system without asking, refused access.
    case denied
    case unreadable
    case keychain(OSStatus)
}

/// Storage for API keys, one per service. Nothing here may be logged.
nonisolated protocol CredentialStore: Sendable {
    /// Replaces whatever is stored for the service.
    func save(_ key: String, for binding: CredentialBinding) async throws(CredentialIssue)
    func key(for binding: CredentialBinding) async throws(CredentialIssue) -> String
    /// Succeeds also when nothing is stored.
    func delete(serviceID: UUID) async throws(CredentialIssue)
}

/// The keychain calls `KeychainCredentialStore` is made of. Each acts on one item, named by
/// its account.
nonisolated protocol KeychainItems: Sendable {
    /// Never asks the user and does not read the key.
    func contains(_ account: String) -> Bool
    /// Asks the user if another build of DuoLoom made the item.
    func data(_ account: String) -> (status: OSStatus, data: Data?)
    func add(_ data: Data, as account: String) -> OSStatus
    func rename(_ account: String, to newAccount: String) -> OSStatus
    func delete(_ account: String) -> OSStatus
}

/// API keys in the keychain, one item per service with the service ID as its account.
///
/// Reading can wait for the user to answer a system prompt, so the calls run on a queue of
/// their own. A key that was read stays in memory until it is replaced, deleted or DuoLoom
/// quits. Otherwise "Allow" (instead of "Always Allow") would prompt for every translation.
///
/// A new key never overwrites the old one. It is stored next to it, read back and only then
/// takes its place, so at every moment at least one usable key is in the keychain. A locked
/// keychain, for example, refuses new items but still deletes old ones.
nonisolated final class KeychainCredentialStore: CredentialStore, @unchecked Sendable {
    #if DEBUG
    static let defaultService = "io.github.hyperlambdax.duoloom.api-key.debug"
    #else
    static let defaultService = "io.github.hyperlambdax.duoloom.api-key"
    #endif

    private struct Entry: Codable {
        let binding: CredentialBinding
        let key: String
    }

    /// The names of one service's key: its own, and the one a new key has until the old one
    /// is gone.
    private struct Accounts {
        let current: String
        let incoming: String

        init(_ serviceID: UUID) {
            current = serviceID.uuidString
            incoming = current + ".new"
        }
    }

    private let items: KeychainItems
    private let queue = DispatchQueue(label: "io.github.hyperlambdax.duoloom.keychain", qos: .userInitiated)
    /// Only used on `queue`.
    private var cache: [UUID: Entry] = [:]

    init(items: KeychainItems) {
        self.items = items
    }

    convenience init(service: String = KeychainCredentialStore.defaultService) {
        self.init(items: LoginKeychainItems(service: service))
    }

    /// If this fails, the old key is still stored and used.
    func save(_ key: String, for binding: CredentialBinding) async throws(CredentialIssue) {
        try await perform { () throws(CredentialIssue) in
            let entry = Entry(binding: binding, key: key)
            guard let data = try? JSONEncoder().encode(entry) else { throw .unreadable }
            let accounts = Accounts(binding.serviceID)
            try Self.check(self.settle(accounts))
            try Self.check(self.items.add(data, as: accounts.incoming))
            do throws(CredentialIssue) {
                guard self.items.data(accounts.incoming).data == data else { throw .unreadable }
                try Self.check(self.items.delete(accounts.current), allowing: errSecItemNotFound)
            } catch {
                _ = self.items.delete(accounts.incoming)
                throw error
            }
            // The new key is the only one now. Should the renaming fail, it is found under
            // its first name and `settle` tries again.
            self.cache[binding.serviceID] = entry
            _ = self.items.rename(accounts.incoming, to: accounts.current)
        }
    }

    func key(for binding: CredentialBinding) async throws(CredentialIssue) -> String {
        try await perform { () throws(CredentialIssue) in
            let entry: Entry
            if let cached = self.cache[binding.serviceID] { entry = cached } else { entry = try self.read(binding.serviceID) }
            guard entry.binding == binding else { throw .boundElsewhere }
            self.cache[binding.serviceID] = entry
            return entry.key
        }
    }

    func delete(serviceID: UUID) async throws(CredentialIssue) {
        try await perform { () throws(CredentialIssue) in
            let accounts = Accounts(serviceID)
            self.cache[serviceID] = nil
            for account in [accounts.incoming, accounts.current] {
                try Self.check(self.items.delete(account), allowing: errSecItemNotFound)
            }
        }
    }

    // MARK: On the queue

    /// Tidies up after a save that was cut short, by a crash for example. While the old key
    /// is there it stays in use and the new one goes. Otherwise the new one takes its place.
    private func settle(_ accounts: Accounts) -> OSStatus {
        guard items.contains(accounts.incoming) else { return errSecSuccess }
        return items.contains(accounts.current)
            ? items.delete(accounts.incoming) : items.rename(accounts.incoming, to: accounts.current)
    }

    private func read(_ serviceID: UUID) throws(CredentialIssue) -> Entry {
        let accounts = Accounts(serviceID)
        _ = settle(accounts)
        var (status, data) = items.data(accounts.current)
        if status == errSecItemNotFound { (status, data) = items.data(accounts.incoming) }
        try Self.check(status)
        guard let data, let entry = try? JSONDecoder().decode(Entry.self, from: data) else { throw .unreadable }
        return entry
    }

    private func perform<Value: Sendable>(
        _ work: @escaping @Sendable () throws(CredentialIssue) -> Value
    ) async throws(CredentialIssue) -> Value {
        let result: Result<Value, CredentialIssue> = await withCheckedContinuation { continuation in
            queue.async {
                do throws(CredentialIssue) {
                    continuation.resume(returning: .success(try work()))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        return try result.get()
    }

    private static func check(_ status: OSStatus, allowing allowed: OSStatus = errSecSuccess) throws(CredentialIssue) {
        guard status != errSecSuccess, status != allowed else { return }
        switch status {
        case errSecItemNotFound: throw .missing
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecInteractionRequired,
             errSecNoAccessForItem, errSecInvalidOwnerEdit: throw .denied
        default: throw .keychain(status)
        }
    }
}

/// Generic passwords in the user's file-based login keychain, not synchronised and with the
/// default access control list: only this build of DuoLoom reads them without asking.
nonisolated struct LoginKeychainItems: KeychainItems {
    let service: String

    private func query(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: account, kSecUseDataProtectionKeychain: false,
        ]
    }

    func contains(_ account: String) -> Bool {
        var item = query(account)
        item[kSecReturnAttributes] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess
    }

    func data(_ account: String) -> (status: OSStatus, data: Data?) {
        var item = query(account)
        item[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        return (status, result as? Data)
    }

    func add(_ data: Data, as account: String) -> OSStatus {
        var item = query(account)
        item[kSecValueData] = data
        item[kSecAttrLabel] = "DuoLoom API Key"
        item[kSecAttrDescription] = "API key"
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// Leaves the key and who may read it alone, also for an item another build made.
    /// Changing the key of such an item would make it unreadable for every build.
    func rename(_ account: String, to newAccount: String) -> OSStatus {
        SecItemUpdate(query(account) as CFDictionary, [kSecAttrAccount: newAccount] as CFDictionary)
    }

    /// `SecItemDelete` refuses an item that an earlier build of DuoLoom made, without asking
    /// the user. The older call deletes it. Neither reveals the key, so entering it again
    /// after an update always works.
    func delete(_ account: String) -> OSStatus {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecInvalidOwnerEdit else { return status }
        var item = query(account)
        item[kSecReturnRef] = true
        var result: CFTypeRef?
        let found = SecItemCopyMatching(item as CFDictionary, &result)
        guard found == errSecSuccess, let result, CFGetTypeID(result) == SecKeychainItemGetTypeID() else { return found }
        return SecKeychainItemDelete(result as! SecKeychainItem)
    }
}
