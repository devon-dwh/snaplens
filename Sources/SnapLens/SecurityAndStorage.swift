import Foundation
import Security

/// Zero-dependency macOS Keychain wrapper for storing API keys securely.
enum KeychainSecretStore {
    private static let serviceName = "com.dwh.SnapLens.secrets"

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ secret: String, account: String) -> Bool {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(account: account)
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Atomic file writer with explicit POSIX permissions (0600 by default).
enum SecureFileWriter {
    static func writeAtomically(_ data: Data, to destinationURL: URL, permissions: Int = 0o600) throws {
        let fm = FileManager.default
        let dir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let tmpURL = dir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        let created = fm.createFile(
            atPath: tmpURL.path,
            contents: data,
            attributes: [.posixPermissions: permissions]
        )
        guard created else {
            throw NSError(
                domain: "SecureFileWriter",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "无法安全创建临时文件 \(tmpURL.lastPathComponent)"]
            )
        }
        do {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tmpURL)
            try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: destinationURL.path)
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }
}

enum EndpointSecurity {
    /// Allows only HTTPS URLs hosted on trusted GitHub release domains for this repository.
    static func isTrustedGitHubReleaseURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        let path = url.path
        guard !path.contains("..") else { return false }

        if host == "github.com" {
            let lowerPath = path.lowercased()
            return lowerPath == "/16655355004/snaplens/releases"
                || lowerPath.hasPrefix("/16655355004/snaplens/releases/")
        }

        let exactAssetHosts: Set<String> = [
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com"
        ]
        return exactAssetHosts.contains(host)
    }

    /// Allows HTTPS endpoints, plus HTTP only on loopback addresses for local Ollama/vLLM/LM Studio.
    static func isAllowedAIEndpointURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }
        return false
    }
}
