//
//  Keychain.swift
//  AltStore
//
//  Created by Riley Testut on 6/4/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

import Foundation
import Security

@propertyWrapper
public struct KeychainItem<Value>
{
    public let key: String
    
    public var wrappedValue: Value? {
        get {
            switch Value.self
            {
            case is Data.Type: return Keychain.shared.keychain.data(for: self.key) as? Value
            case is String.Type: return Keychain.shared.keychain.string(for: self.key) as? Value
            default: return nil
            }
        }
        set {
            switch Value.self
            {
            case is Data.Type: Keychain.shared.keychain.set(newValue as? Data, for: self.key)
            case is String.Type: Keychain.shared.keychain.set(newValue as? String, for: self.key)
            default: break
            }
        }
    }
    
    public init(key: String)
    {
        self.key = key
    }
}

public class Keychain
{
    public static let shared = Keychain()
    
    fileprivate let keychain = SystemKeychain(service: Bundle.main.bundleIdentifier ?? "com.6itoon.ram")
    
    @KeychainItem(key: "appleIDEmailAddress")
    public var appleIDEmailAddress: String?
    
    @KeychainItem(key: "appleIDPassword")
    public var appleIDPassword: String?
    
    @KeychainItem(key: "signingCertificatePrivateKey")
    public var signingCertificatePrivateKey: Data?
    
    @KeychainItem(key: "signingCertificateSerialNumber")
    public var signingCertificateSerialNumber: String?
    
    @KeychainItem(key: "signingCertificate")
    public var signingCertificate: Data?
    
    @KeychainItem(key: "signingCertificatePassword")
    public var signingCertificatePassword: String?
    
    @KeychainItem(key: "patreonAccessToken")
    public var patreonAccessToken: String?
    
    @KeychainItem(key: "patreonRefreshToken")
    public var patreonRefreshToken: String?
    
    @KeychainItem(key: "patreonCreatorAccessToken")
    public var patreonCreatorAccessToken: String?
    
    @KeychainItem(key: "patreonAccountID")
    public var patreonAccountID: String?
    
    @KeychainItem(key: "identifier")
    public var identifier: String?
    
    @KeychainItem(key: "adiPb")
    public var adiPb: String?
    
    private init()
    {
    }

    // MARK: Installing apps

    /// The certificate apps are signed with, per team, and the pairing file.
    public func installData(for key: String) -> Data? { keychain.data(for: "install.\(key)") }
    public func setInstallData(_ data: Data?, for key: String) { keychain.set(data, for: "install.\(key)") }

    // MARK: Anisette identities, one per ADI library

    /// Stores (or with nils, removes) the anisette identity for `group`.
    public func saveIdentity(_ identifier: String?, adiPb: String?, group: String)
    {
        if let identifier, let adiPb {
            keychain.set(identifier, for: "identity.\(group).identifier")
            keychain.set(adiPb, for: "identity.\(group).adiPb")
        } else {
            keychain.set(nil as String?, for: "identity.\(group).identifier")
            keychain.set(nil as String?, for: "identity.\(group).adiPb")
        }
    }

    public func loadIdentity(group: String) -> (identifier: String?, adiPb: String?)
    {
        let identifier = keychain.string(for: "identity.\(group).identifier")
        let adiPb = keychain.string(for: "identity.\(group).adiPb")
        guard identifier != nil, adiPb != nil else { return (nil, nil) }
        return (identifier, adiPb)
    }

    /// Removes every anisette identity this app saved.
    public func removeAllIdentities()
    {
        for group in ["mac", "windows", "pool", "android"] {
            saveIdentity(nil, adiPb: nil, group: group)
        }
        keychain.deleteAll(prefix: "identity.")
        identifier = nil
        adiPb = nil
    }
    
    public func reset()
    {
        self.appleIDEmailAddress = nil
        self.appleIDPassword = nil
        self.signingCertificatePrivateKey = nil
        self.signingCertificateSerialNumber = nil
    }

    public var hasSavedCredentials: Bool
    {
        guard let email = appleIDEmailAddress, let password = appleIDPassword else { return false }
        return !email.isEmpty && !password.isEmpty
    }
}

fileprivate struct SystemKeychain {
    let service: String
    
    func data(for key: String) -> Data? {
        var query = baseQuery(for: key)
        // Older versions stored items as iCloud-synchronizable; read either kind.
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }
    
    func string(for key: String) -> String? {
        guard let data = data(for: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    
    func set(_ string: String?, for key: String) {
        set(string?.data(using: .utf8), for: key)
    }
    
    func set(_ data: Data?, for key: String) {
        deleteItem(for: key)
        
        guard let data else { return }
        
        var attributes = baseQuery(for: key)
        // Device-only: Apple ID credentials shouldn't sync to iCloud, and a
        // sideloaded app usually lacks the entitlement for synced items, which
        // made saves fail silently.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecValueData as String] = data
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            LogStore.shared.append("Keychain save failed for \(key) (\(status))")
        }
    }
    
    private func deleteItem(for key: String) {
        var query = baseQuery(for: key)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
    }
    
    private func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
    }

    func deleteAll(prefix: String) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix) else { continue }
            query = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }
}
