import Foundation
import Security
import Testing
@testable import DuoLoom

/// A keychain in memory. Changing calls, and those that read a key, can be made to fail.
private nonisolated final class FakeKeychain: KeychainItems, @unchecked Sendable {
    enum Failure: CaseIterable {
        /// One call fails.
        case once
        /// This call and all later ones fail, as when the keychain is locked or DuoLoom dies.
        case fromThenOn
        /// The item that is read back is not the one that was stored.
        case damagedRead
    }

    private(set) var items: [String: Data] = [:]
    private(set) var calls = 0
    var failure: (Failure, at: Int)?
    var status = errSecInteractionNotAllowed

    private func attempt() -> OSStatus {
        defer { calls += 1 }
        return switch failure {
        case (.once, let index)?: calls == index ? status : errSecSuccess
        case (.fromThenOn, let index)?: calls >= index ? status : errSecSuccess
        default: errSecSuccess
        }
    }

    func reset() {
        calls = 0
        failure = nil
    }

    func contains(_ account: String) -> Bool { items[account] != nil }

    func data(_ account: String) -> (status: OSStatus, data: Data?) {
        let index = calls
        let status = attempt()
        guard status == errSecSuccess else { return (status, nil) }
        guard let data = items[account] else { return (errSecItemNotFound, nil) }
        if case (.damagedRead, index)? = failure { return (errSecSuccess, data.dropLast()) }
        return (errSecSuccess, data)
    }

    func add(_ data: Data, as account: String) -> OSStatus {
        let status = attempt()
        guard status == errSecSuccess else { return status }
        guard items[account] == nil else { return errSecDuplicateItem }
        items[account] = data
        return errSecSuccess
    }

    func rename(_ account: String, to newAccount: String) -> OSStatus {
        let status = attempt()
        guard status == errSecSuccess else { return status }
        guard items[newAccount] == nil else { return errSecDuplicateItem }
        guard let data = items.removeValue(forKey: account) else { return errSecItemNotFound }
        items[newAccount] = data
        return errSecSuccess
    }

    func delete(_ account: String) -> OSStatus {
        let status = attempt()
        guard status == errSecSuccess else { return status }
        return items.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
    }
}

@Suite("Replacing a key never loses it (P05)")
struct CredentialStoreTests {
    private let keychain = FakeKeychain()
    private let binding = CredentialBinding(
        serviceID: UUID(), type: .custom, endpoint: try! ServiceEndpoint(baseURL: "https://example.com/v1")
    )

    private func makeStore() -> KeychainCredentialStore { KeychainCredentialStore(items: keychain) }

    private var accounts: [String] { keychain.items.keys.sorted() }

    @Test("Whatever fails while a key is replaced: after an error the old key works, otherwise the new one, also after a relaunch")
    func everyStep() async throws {
        var outcomes: Set<Bool> = []
        for failure in FakeKeychain.Failure.allCases {
            for step in 0..<6 {
                let store = makeStore()
                try await store.save("sk-old", for: binding)
                keychain.reset()
                keychain.failure = (failure, step)
                var failed = false
                do { try await store.save("sk-new", for: binding) } catch { failed = true }
                outcomes.insert(failed)
                keychain.reset()

                let expected = failed ? "sk-old" : "sk-new"
                #expect(try await store.key(for: binding) == expected, "\(failure) at \(step)")
                #expect(try await makeStore().key(for: binding) == expected, "\(failure) at \(step), relaunched")
                #expect(accounts == [binding.serviceID.uuidString], "\(failure) at \(step)")

                try await makeStore().save("sk-third", for: binding)
                #expect(try await makeStore().key(for: binding) == "sk-third")
                #expect(accounts == [binding.serviceID.uuidString])
            }
        }
        #expect(outcomes == [true, false])
    }

    @Test("DuoLoom ends in the middle of a replacement: a relaunch finds a key at once, and so does a later save that fails")
    func interrupted() async throws {
        for step in 0..<5 {
            try await makeStore().save("sk-old", for: binding)
            keychain.reset()
            keychain.failure = (.fromThenOn, step)
            try? await makeStore().save("sk-new", for: binding)
            // Nothing could be tidied up. Another attempt fails as well, at every step.
            for second in 0..<6 {
                let before = keychain.items
                keychain.reset()
                keychain.failure = (.fromThenOn, second)
                try? await makeStore().save("sk-third", for: binding)
                keychain.reset()
                #expect(["sk-old", "sk-new", "sk-third"].contains(try await makeStore().key(for: binding)), "\(step), \(second)")
                try await makeStore().delete(serviceID: binding.serviceID)
                #expect(keychain.items.isEmpty)
                for (account, data) in before { _ = keychain.add(data, as: account) }
            }
            try await makeStore().delete(serviceID: binding.serviceID)
        }
    }

    @Test("A key under its first name is used even while it cannot be renamed")
    func notRenamed() async throws {
        try await makeStore().save("sk-one", for: binding)
        #expect(keychain.rename(binding.serviceID.uuidString, to: binding.serviceID.uuidString + ".new") == errSecSuccess)
        keychain.reset()
        keychain.failure = (.once, 0)
        #expect(try await makeStore().key(for: binding) == "sk-one")
    }

    @Test("A first key that cannot be stored leaves nothing behind")
    func firstKey() async throws {
        for step in 0..<3 {
            keychain.reset()
            keychain.failure = (.once, step)
            try? await makeStore().save("sk-one", for: binding)
            keychain.reset()
            let stored = !keychain.items.isEmpty
            let key = try? await makeStore().key(for: binding)
            #expect((key == "sk-one") == stored)
            try await makeStore().delete(serviceID: binding.serviceID)
        }
    }

    @Test("Refusals are told apart from other errors, and a service whose key cannot be deleted keeps it")
    func issues() async throws {
        let store = makeStore()
        try await store.save("sk-one", for: binding)
        for (status, issue) in [(errSecUserCanceled, CredentialIssue.denied), (errSecAuthFailed, .denied), (errSecDiskFull, .keychain(errSecDiskFull))] {
            keychain.reset()
            keychain.status = status
            keychain.failure = (.fromThenOn, 0)
            await #expect(throws: issue) { try await store.save("sk-two", for: binding) }
            await #expect(throws: issue) { try await makeStore().key(for: binding) }
            await #expect(throws: issue) { try await store.delete(serviceID: binding.serviceID) }
        }
        keychain.reset()
        #expect(try await makeStore().key(for: binding) == "sk-one")
    }
}
