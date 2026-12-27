//
//  VaultAuthService.swift
//  AURORA
//
//  Independent password (PBKDF2-HMAC-SHA256 stored in Keychain) and Touch ID
//  (`deviceOwnerAuthenticationWithBiometrics` — never falls back to the macOS login password)
//  protecting AURORA's Hidden and Recently Deleted sections.
//

import CommonCrypto
import Foundation
import LocalAuthentication
import Security
import SwiftUI

enum VaultAuthError: LocalizedError {
    case emptyPassword
    case passwordTooShort
    case passwordsDoNotMatch
    case wrongCurrentPassword
    case keychainFailure(OSStatus)
    case encodingFailure

    var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Password cannot be empty."
        case .passwordTooShort:
            return "Use at least 4 characters for your AURORA vault password."
        case .passwordsDoNotMatch:
            return "The passwords do not match."
        case .wrongCurrentPassword:
            return "Current password is incorrect."
        case let .keychainFailure(status):
            return "Could not access Keychain (status \(status))."
        case .encodingFailure:
            return "Could not prepare password verifier."
        }
    }
}

private struct StoredVaultVerifier: Codable, Sendable {
    let salt: Data
    let hash: Data
    let iterations: UInt32
}

/// Manages AURORA's independent vault password in Keychain and Touch ID unlocking.
@MainActor
@Observable
final class VaultAuthService {
    private static let service = "com.aurora.media.vault"
    private static let account = "aurora-vault-password-v1"
    private static let iterations: UInt32 = 120_000
    private static let keyLength = 32
    private static let saltLength = 32

    private(set) var hasPassword: Bool = false
    private(set) var biometricsAvailable: Bool = false
    private(set) var biometricType: LABiometryType = .none

    init() {
        refreshState()
    }

    func refreshState() {
        hasPassword = loadVerifier() != nil
        let context = LAContext()
        var error: NSError?
        biometricsAvailable = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        biometricType = context.biometryType
    }

    var biometricDisplayName: String {
        switch biometricType {
        case .touchID:
            return "Touch ID"
        case .faceID:
            return "Face ID"
        case .opticID:
            return "Optic ID"
        default:
            return "Fingerprint"
        }
    }

    // MARK: - Password Management (Independent of macOS)

    func setPassword(_ newPassword: String, confirmation: String) throws {
        guard !newPassword.isEmpty else { throw VaultAuthError.emptyPassword }
        guard newPassword.count >= 4 else { throw VaultAuthError.passwordTooShort }
        guard newPassword == confirmation else { throw VaultAuthError.passwordsDoNotMatch }

        let salt = try Self.randomBytes(count: Self.saltLength)
        let hash = try Self.pbkdf2(password: newPassword, salt: salt, iterations: Self.iterations, keyLength: Self.keyLength)
        let verifier = StoredVaultVerifier(salt: salt, hash: hash, iterations: Self.iterations)
        try saveVerifier(verifier)
        hasPassword = true
    }

    func changePassword(current: String, new: String, confirmation: String) throws {
        guard verifyPassword(current) else { throw VaultAuthError.wrongCurrentPassword }
        try setPassword(new, confirmation: confirmation)
    }

    func verifyPassword(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, let stored = loadVerifier() else { return false }
        guard let derived = try? Self.pbkdf2(
            password: candidate,
            salt: stored.salt,
            iterations: stored.iterations,
            keyLength: stored.hash.count
        ) else { return false }

        return Self.constantTimeEqual(derived, stored.hash)
    }

    // MARK: - Touch ID (Biometrics Only — Never Accepts macOS Password)

    func authenticateWithBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        // Hide the system password fallback so macOS login password is never accepted.
        context.localizedFallbackTitle = ""
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    // MARK: - Keychain Persistence

    private func loadVerifier() -> StoredVaultVerifier? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StoredVaultVerifier.self, from: data)
    }

    private func saveVerifier(_ verifier: StoredVaultVerifier) throws {
        guard let data = try? JSONEncoder().encode(verifier) else {
            throw VaultAuthError.encodingFailure
        }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]

        let existingStatus = SecItemCopyMatching(baseQuery as CFDictionary, nil)
        if existingStatus == errSecSuccess {
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw VaultAuthError.keychainFailure(updateStatus)
            }
        } else {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw VaultAuthError.keychainFailure(addStatus)
            }
        }
    }

    // MARK: - Crypto Helpers

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw VaultAuthError.keychainFailure(status)
        }
        return bytes
    }

    private static func pbkdf2(password: String, salt: Data, iterations: UInt32, keyLength: Int) throws -> Data {
        let passwordData = Data(password.utf8)
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { derivedBuf in
            salt.withUnsafeBytes { saltBuf in
                passwordData.withUnsafeBytes { passBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBuf.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw VaultAuthError.encodingFailure
        }
        return derived
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return lhs.withUnsafeBytes { lBuf in
            rhs.withUnsafeBytes { rBuf in
                timingsafe_bcmp(lBuf.baseAddress, rBuf.baseAddress, lhs.count) == 0
            }
        }
    }
}

// MARK: - Vault Lock & Password Setup Views

struct VaultLockView: View {
    @Bindable var container: AppContainer
    let destination: SidebarDestination
    let sectionTitle: String
    let systemImage: String

    @State private var passwordInput: String = ""
    @State private var confirmPasswordInput: String = ""
    @State private var errorMessage: String?
    @State private var isAuthenticating: Bool = false
    @State private var showPasswordEntry: Bool = false
    @State private var hasAutoPrompted: Bool = false
    @FocusState private var isFieldFocused: Bool

    private var vault: VaultAuthService { container.vaultAuth }

    private var isBiometricFirstMode: Bool {
        vault.hasPassword && vault.biometricsAvailable && !showPasswordEntry
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 72, height: 72)
                Image(systemName: isBiometricFirstMode ? "touchid" : (vault.hasPassword ? "lock.fill" : systemImage))
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            VStack(spacing: 6) {
                if !vault.hasPassword {
                    Text("Set Up AURORA Vault Password")
                        .font(.title2.weight(.semibold))
                    Text("Create a separate password for Hidden and Recently Deleted. It is stored securely in Keychain and never uses your Mac login password.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                } else if isBiometricFirstMode {
                    Text("Unlock \(sectionTitle)")
                        .font(.title2.weight(.semibold))
                    Text(isAuthenticating
                        ? "Use \(vault.biometricDisplayName) to unlock \(sectionTitle)."
                        : "Tap below to try \(vault.biometricDisplayName) again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                } else {
                    Text("\(sectionTitle) is Locked")
                        .font(.title2.weight(.semibold))
                    Text("Enter your independent AURORA vault password.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }
            }

            VStack(spacing: 10) {
                if !vault.hasPassword {
                    SecureField("New Vault Password (4+ chars)", text: $passwordInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .focused($isFieldFocused)
                        .onSubmit {
                            createPassword()
                        }

                    SecureField("Confirm Vault Password", text: $confirmPasswordInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .onSubmit {
                            createPassword()
                        }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }

                    Button {
                        createPassword()
                    } label: {
                        Text("Save & Unlock")
                            .frame(minWidth: 120)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(passwordInput.isEmpty || confirmPasswordInput.isEmpty)
                    .padding(.top, 4)
                } else if isBiometricFirstMode {
                    if isAuthenticating {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.vertical, 4)
                    } else {
                        Button {
                            unlockWithBiometrics()
                        } label: {
                            Label("Try \(vault.biometricDisplayName) Again", systemImage: "touchid")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    SecureField("AURORA Vault Password", text: $passwordInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .focused($isFieldFocused)
                        .onSubmit {
                            unlockWithPassword()
                        }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .systemRed))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }

                    HStack(spacing: 10) {
                        Button {
                            unlockWithPassword()
                        } label: {
                            Text("Unlock")
                                .frame(minWidth: 96)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(passwordInput.isEmpty || isAuthenticating)

                        if vault.biometricsAvailable {
                            Button {
                                unlockWithBiometrics()
                            } label: {
                                Label("Retry \(vault.biometricDisplayName)", systemImage: "touchid")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isAuthenticating)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            vault.refreshState()
            if vault.hasPassword && vault.biometricsAvailable {
                if !hasAutoPrompted {
                    hasAutoPrompted = true
                    unlockWithBiometrics()
                }
            } else {
                showPasswordEntry = true
                isFieldFocused = true
            }
        }
    }

    private func unlockWithPassword() {
        if container.unlockVault(destination, withPassword: passwordInput) {
            passwordInput = ""
            errorMessage = nil
        } else {
            errorMessage = "Incorrect AURORA vault password."
            passwordInput = ""
            isFieldFocused = true
        }
    }

    private func unlockWithBiometrics() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        errorMessage = nil
        Task {
            let success = await container.unlockVaultWithBiometrics(destination, reason: "Unlock \(sectionTitle) in AURORA")
            isAuthenticating = false
            if success {
                passwordInput = ""
                errorMessage = nil
            } else {
                // Only fall back to the independent AURORA password when Touch ID fails or is cancelled.
                showPasswordEntry = true
                errorMessage = "\(vault.biometricDisplayName) didn't match. Enter your AURORA vault password."
                isFieldFocused = true
            }
        }
    }

    private func createPassword() {
        do {
            try vault.setPassword(passwordInput, confirmation: confirmPasswordInput)
            passwordInput = ""
            confirmPasswordInput = ""
            errorMessage = nil
            container.unlockedVaultSections.insert(destination)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ChangeVaultPasswordSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(container.vaultAuth.hasPassword ? "Change Vault Password" : "Set Vault Password")
                .font(.title3.weight(.semibold))

            Text("Protects both Hidden and Recently Deleted independently from your macOS password.")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                if container.vaultAuth.hasPassword {
                    SecureField("Current Password", text: $currentPassword)
                        .textFieldStyle(.roundedBorder)
                }
                SecureField("New Password (4+ characters)", text: $newPassword)
                    .textFieldStyle(.roundedBorder)
                SecureField("Confirm New Password", text: $confirmPassword)
                    .textFieldStyle(.roundedBorder)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemRed))
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newPassword.isEmpty || confirmPassword.isEmpty || (container.vaultAuth.hasPassword && currentPassword.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func save() {
        do {
            if container.vaultAuth.hasPassword {
                try container.vaultAuth.changePassword(
                    current: currentPassword,
                    new: newPassword,
                    confirmation: confirmPassword
                )
            } else {
                try container.vaultAuth.setPassword(newPassword, confirmation: confirmPassword)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
