import Foundation
import Security
import Testing
@testable import TranslateStore

@Suite struct KeychainTests {
    @Test func inMemoryStore() throws {
        let store: any APIKeyStore = InMemoryKeyStore()
        #expect(try store.readKey() == nil)
        #expect(try !store.hasKey())
        try store.saveKey("  AIzaSyEXAMPLEabcd\n")
        #expect(try store.readKey() == "AIzaSyEXAMPLEabcd")
        try store.saveKey("AIzaSyOTHERwxyz")
        #expect(try store.readKey() == "AIzaSyOTHERwxyz")
        #expect(throws: EmptyAPIKeyError()) { try store.saveKey("   ") }
        #expect(try store.readKey() == "AIzaSyOTHERwxyz")
        try store.deleteKey()
        try store.deleteKey()
        #expect(try store.readKey() == nil)
        #expect(try InMemoryKeyStore(key: "preset").readKey() == "preset")
    }

    @Test func last4() {
        #expect(APIKeyDisplay.last4("AIzaSyEXAMPLEabcd") == "abcd")
        #expect(APIKeyDisplay.last4("ab") == "ab")
        #expect(APIKeyDisplay.endingIn("AIzaSyEXAMPLEabcd") == "Key ending in ....abcd")
    }

    /// The real keychain, where the test host has keychain access. Only on iOS (the simulator), so
    /// running the tests on a Mac never writes to the login keychain.
    @Test func realKeychain() throws {
        #if os(iOS)
        let store = KeychainStore(service: "Between.Tests.\(UUID().uuidString)")
        do {
            try store.deleteKey()
        } catch let e as KeychainError where e.isMissingEntitlement {
            print("Keychain not available to this test host (errSecMissingEntitlement); skipping.")
            return
        }
        defer { try? store.deleteKey() }
        #expect(try store.readKey() == nil)
        try store.saveKey("AIzaSyTESTkey1234")
        #expect(try store.readKey() == "AIzaSyTESTkey1234")
        try store.saveKey("AIzaSyTESTkey5678")
        #expect(try store.readKey() == "AIzaSyTESTkey5678")

        // Stored as AfterFirstUnlock, not synchronizable.
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.service,
            kSecAttrAccount as String: store.account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        q[kSecUseDataProtectionKeychain as String] = true
        var out: CFTypeRef?
        #expect(SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess)
        let attrs = try #require(out as? [String: Any])
        #expect(attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String)
        #expect((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue ?? false == false)

        try store.deleteKey()
        #expect(try store.readKey() == nil)
        #else
        print("Real keychain test runs on iOS only.")
        #endif
    }
}
