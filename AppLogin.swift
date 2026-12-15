import CommonCrypto
import Foundation
import LocalAuthentication
import Security
import SwiftUI

struct ApplicationCredential: Codable, Sendable {
    let salt: Data
    let verifier: Data
    var biometricDomain: Data?

    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.conversationarchive.reader.sign-in",
         kSecAttrAccount as String: "application-password"]
    }

    static func load() throws -> Self? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ApplicationSignInError.keychain(status)
        }
        let record = try JSONDecoder().decode(Self.self, from: data)
        guard record.salt.count == 32, record.verifier.count == 32 else {
            throw ApplicationSignInError.invalidRecord
        }
        return record
    }

    private static func make(password: String, biometricDomain: Data? = nil) throws -> Self {
        var salt = Data(count: 32)
        let status = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw ApplicationSignInError.keychain(status) }
        return try Self(salt: salt, verifier: derive(password, salt: salt), biometricDomain: biometricDomain)
    }

    static func create(password: String) throws -> Self {
        let record = try make(password: password)
        var query = item
        query[kSecValueData as String] = try JSONEncoder().encode(record)
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw ApplicationSignInError.keychain(added) }
        return record
    }

    static func changePassword(current: String, new: String) throws -> Self {
        guard new.count >= 12 else { throw ApplicationSignInError.invalidNewPassword }
        guard let existing = try load(), try existing.matches(current) else {
            throw ApplicationSignInError.incorrectPassword
        }
        let replacement = try make(password: new, biometricDomain: existing.biometricDomain)
        try replacement.replace(expected: existing)
        return replacement
    }

    func replace(expected: Self) throws {
        guard let saved = try Self.load(), saved.salt == expected.salt,
              saved.verifier == expected.verifier, saved.biometricDomain == expected.biometricDomain else {
            throw ApplicationSignInError.credentialsChanged
        }
        let status = SecItemUpdate(Self.item as CFDictionary, [
            kSecValueData as String: try JSONEncoder().encode(self)
        ] as CFDictionary)
        guard status == errSecSuccess else { throw ApplicationSignInError.keychain(status) }
    }

    func matches(_ password: String) throws -> Bool {
        let proposed = try Self.derive(password, salt: salt)
        return zip(proposed, verifier).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func derive(_ password: String, salt: Data) throws -> Data {
        let bytes = Data(password.utf8)
        var result = Data(count: 32)
        let status = bytes.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                result.withUnsafeMutableBytes { target in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress, bytes.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        target.bindMemory(to: UInt8.self).baseAddress, target.count)
                }
            }
        }
        guard status == kCCSuccess else { throw ApplicationSignInError.invalidRecord }
        return result
    }
}

enum ApplicationSignInError: LocalizedError {
    case keychain(OSStatus), invalidRecord, incorrectPassword, biometricsChanged, invalidNewPassword, credentialsChanged

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            "The application sign-in settings could not be accessed in macOS Keychain (\(status))."
        case .invalidRecord:
            "The application sign-in settings could not be read."
        case .incorrectPassword:
            "The application password is incorrect."
        case .biometricsChanged:
            "Touch ID settings may have changed. Sign in with your application password and enable Touch ID again."
        case .invalidNewPassword:
            "Choose a new password of at least 12 characters."
        case .credentialsChanged:
            "Application sign-in settings changed in another window. Sign out and sign in again."
        }
    }
}

private enum ApplicationBiometrics {
    static var available: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    static func authenticate(reason: String) async throws -> Data {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              context.biometryType == .touchID else { throw ApplicationSignInError.biometricsChanged }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason),
              let domain = context.evaluatedPolicyDomainState else {
            throw ApplicationSignInError.biometricsChanged
        }
        return domain
    }
}

struct ApplicationSignIn: View {
    @State private var credential: ApplicationCredential?
    @State private var loaded = false
    @State private var signedIn = false
    @State private var passwordAuthenticated = false
    @State private var showingPasswordChange = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        Group {
            if signedIn, let credential {
                Reader(applicationCredential: credential, signOut: signOut,
                       touchIDSettings: passwordAuthenticated && ApplicationBiometrics.available
                           ? updateTouchID : nil, touchIDEnabled: credential.biometricDomain != nil,
                       changeApplicationPassword: { showingPasswordChange = true })
            } else {
                loginScreen
            }
        }
        .task {
            guard !loaded else { return }
            loadCredential()
        }
        .sheet(isPresented: $showingPasswordChange) {
            PasswordChangeSheet(title: "Change Application Password", explanation: "Your archive password stays the same.") {
                current, new in
                let replacement = try await Task.detached {
                    try ApplicationCredential.changePassword(current: current, new: new)
                }.value
                credential = replacement
                passwordAuthenticated = true
            }
        }
        .alert("Application Sign-in", isPresented: Binding(get: { !error.isEmpty }, set: {
            if !$0 { error = "" }
        })) {
            Button("OK") { error = "" }
        } message: { Text(error) }
    }

    private var loginScreen: some View {
        let creating = credential == nil
        return VStack(spacing: 22) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("Conversation Archive").font(.largeTitle.weight(.semibold))
            VStack(alignment: .leading, spacing: 14) {
                if !loaded {
                    Button("Retry Keychain Access", action: loadCredential)
                } else {
                    Text(creating ? "Set up application sign-in" : "Sign in to Conversation Archive").font(.headline)
                    SecureField("Application password", text: $password).onSubmit(signInWithPassword)
                    if creating {
                        SecureField("Confirm application password", text: $confirmation).onSubmit(signInWithPassword)
                        Text("Use at least 12 characters. You may choose the same password you use for an archive.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        if credential?.biometricDomain != nil && ApplicationBiometrics.available {
                            Button("Use Touch ID", systemImage: "touchid", action: signInWithTouchID)
                                .disabled(busy)
                        }
                        Spacer()
                        Button(creating ? "Create Application Password" : "Sign In", action: signInWithPassword)
                            .buttonStyle(.borderedProminent)
                            .disabled(busy || password.isEmpty ||
                                      (creating && (password.count < 12 || password != confirmation)))
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
            }
            .controlSize(.large)
            .padding(22)
            .frame(width: 460)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                Text("Version \(version) (build \(build))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadCredential() {
        do {
            credential = try ApplicationCredential.load()
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func signInWithPassword() {
        guard loaded, !busy, !password.isEmpty else { return }
        let existing = credential
        guard existing != nil || (password.count >= 12 && password == confirmation) else { return }
        let entered = password
        password = ""; confirmation = ""; busy = true
        Task {
            defer { busy = false }
            do {
                let record = try await Task.detached {
                    if let latest = try ApplicationCredential.load() {
                        guard try latest.matches(entered) else { throw ApplicationSignInError.incorrectPassword }
                        return latest
                    }
                    guard existing == nil else { throw ApplicationSignInError.credentialsChanged }
                    return try ApplicationCredential.create(password: entered)
                }.value
                credential = record
                passwordAuthenticated = true
                signedIn = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func signInWithTouchID() {
        guard let expected = credential?.biometricDomain, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let domain = try await ApplicationBiometrics.authenticate(reason: "Sign in to Conversation Archive")
                guard domain == expected, let latest = try ApplicationCredential.load(),
                      latest.biometricDomain == domain else { throw ApplicationSignInError.biometricsChanged }
                credential = latest
                password = ""; confirmation = ""
                passwordAuthenticated = false
                signedIn = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func updateTouchID() {
        guard let existing = credential, passwordAuthenticated, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                var record = existing
                if record.biometricDomain == nil {
                    record.biometricDomain = try await ApplicationBiometrics.authenticate(
                        reason: "Enable Touch ID for application sign-in")
                } else {
                    record.biometricDomain = nil
                }
                try record.replace(expected: existing)
                credential = record
            } catch { self.error = error.localizedDescription }
        }
    }

    private func signOut() {
        passwordAuthenticated = false
        signedIn = false
    }
}

struct PasswordChangeSheet: View {
    let title: String
    let explanation: String
    let change: @MainActor (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var saving = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.title2.bold())
            Text(explanation).foregroundStyle(.secondary)
            SecureField("Current password", text: $current)
            SecureField("New password", text: $new)
            SecureField("Confirm new password", text: $confirmation)
            Text("Use at least 12 characters for the new password.").font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.disabled(saving)
                Button("Change Password", action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || current.isEmpty || new.count < 12 || new != confirmation || new == current)
            }
        }
        .padding(24)
        .frame(width: 470)
        .interactiveDismissDisabled(saving)
    }

    private func submit() {
        let oldPassword = current
        let newPassword = new
        current = ""; new = ""; confirmation = ""; error = ""; saving = true
        Task {
            defer { saving = false }
            do {
                try await change(oldPassword, newPassword)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
