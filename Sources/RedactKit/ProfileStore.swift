import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The user's details live in the macOS Keychain, sealed to a Secure Enclave key that needs Touch ID or the
/// Mac's password every time it is used. Never in a plain file, never in iCloud.
public struct ProfileStore: Sendable {
    public var service: String
    public var account = "profile"
    public init(service: String = "app.rinsed.details") { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// What is stored: the details encrypted to a key that lives in this Mac's Secure Enclave and that the
    /// system will not use without Touch ID or the Mac's password. Writing needs no prompt (it encrypts to the
    /// public half); reading always does, and that is enforced by the system, not by this app's code.
    private struct Sealed: Codable {
        var v = 1
        var key: Data        // Secure Enclave key handle; useless on any other Mac and without authentication
        var ephemeral: Data  // public half of the one-off key this copy was sealed with
        var box: Data        // AES-GCM ciphertext of the details
    }

    private enum Stored { case data(Data), nothing, unavailable }

    /// "Nothing saved" and "could not ask the Keychain" are different answers. Treating a failed read as nothing
    /// saved would let the app carry on with no details and later save that emptiness over the real ones.
    private func stored() -> Stored {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: if let data = out as? Data { return .data(data) }; return .unavailable
        case errSecItemNotFound: return .nothing
        default: return .unavailable
        }
    }
    private func raw() -> Data? { if case .data(let d) = stored() { return d }; return nil }

    /// The sealed bytes as stored, for tests that check nothing readable is in them.
    var storedBytes: Data? { raw() }

    /// When the saved item was last written, or nil if there is none. Asks only for the item's attributes, never its
    /// contents, so it cannot raise a Keychain prompt. Used to notice the saved copy changing underneath a session.
    public var modified: Date? {
        var q = query
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let attrs = out as? [String: Any] else { return nil }
        return attrs[kSecAttrModificationDate as String] as? Date
    }

    /// True if something is saved. Reads no details, but may raise a Keychain prompt; only the command-line self-test uses it.
    public var exists: Bool { if case .nothing = stored() { return false }; return true }

    private static func symmetric(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("app.rinsed.details.v1".utf8), outputByteCount: 32)
    }

    /// `unavailable`: something is (or may be) saved but could not be read: a Keychain error, a damaged item, or one
    /// written by a newer version. The caller must not treat that as empty, and must not save over it.
    public enum LoadResult: Sendable { case details(Profile), empty, refused, unavailable }

    /// Reads the details. The system shows Touch ID (or asks for the Mac's password) with `reason`; without it
    /// the Secure Enclave will not release the key and this returns `.refused`. Call off the main thread.
    public func load(reason: String) -> LoadResult {
        let data: Data
        switch stored() {
        case .nothing: return .empty
        case .unavailable: return .unavailable
        case .data(let d): data = d
        }
        // Anything that is not a sealed item of the one known version is "could not be read", never "empty": a
        // damaged item, or one written by a newer version, must not be saved over.
        guard let sealed = try? JSONDecoder().decode(Sealed.self, from: data), sealed.v == 1 else { return .unavailable }
        let ctx = LAContext()
        ctx.localizedReason = reason
        ctx.localizedCancelTitle = "Not now"
        guard let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: sealed.key, authenticationContext: ctx),
              let other = try? P256.KeyAgreement.PublicKey(rawRepresentation: sealed.ephemeral),
              let secret = try? key.sharedSecretFromKeyAgreement(with: other),
              let box = try? AES.GCM.SealedBox(combined: sealed.box),
              let plain = try? AES.GCM.open(box, using: Self.symmetric(secret)),
              let profile = try? JSONDecoder().decode(Profile.self, from: plain) else { return .refused }
        return .details(profile)
    }

    /// Seals and stores the details. Needs no prompt: a fresh Secure Enclave key is made each time, so an old
    /// copy cannot be opened with a new key or the other way round.
    @discardableResult
    public func save(_ profile: Profile) -> Bool {
        guard SecureEnclave.isAvailable, let plain = try? JSONEncoder().encode(profile),
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil),
              let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access) else { return false }
        let once = P256.KeyAgreement.PrivateKey()
        guard let secret = try? once.sharedSecretFromKeyAgreement(with: key.publicKey),
              let box = try? AES.GCM.seal(plain, using: Self.symmetric(secret)).combined,
              let data = try? JSONEncoder().encode(Sealed(key: key.dataRepresentation, ephemeral: once.publicKey.rawRepresentation, box: box)) else { return false }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Rinsed: my details"
        add[kSecAttrSynchronizable as String] = false  // never iCloud Keychain
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public func delete() -> Bool {
        let s = SecItemDelete(query as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }
}
