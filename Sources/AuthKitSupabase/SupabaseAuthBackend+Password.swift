import Foundation
import AuthKit
import Supabase

private final class EphemeralAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }

    func retrieve(key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func remove(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: key)
    }
}

extension SupabaseAuthBackend {

    public func sendPasswordResetOTP(email: String?, phone: String?) async throws {
        if let email, !email.isEmpty {
            try await client.auth.resetPasswordForEmail(email, redirectTo: redirectToURL)
        } else if let phone, !phone.isEmpty {
            try await client.auth.signInWithOTP(phone: phone, shouldCreateUser: false)
        }
    }

    public func verifyPasswordResetOTP(email: String?, phone: String?, token: String) async throws {
        if let email, !email.isEmpty {
            do {
                _ = try await client.auth.verifyOTP(email: email, token: token, type: .email)
            } catch {
                _ = try await client.auth.verifyOTP(email: email, token: token, type: .recovery)
            }
        } else if let phone, !phone.isEmpty {
            _ = try await client.auth.verifyOTP(phone: phone, token: token, type: .sms)
        }
    }

    public func verifyCurrentPassword(_ password: String) async throws {
        guard let email = try await currentUser()?.email, !email.isEmpty else {
            throw AuthBackendError.missingEmail
        }
        do {
            if let projectURL, let publishableKey {
                let ephemeralClient = SupabaseClient(
                    supabaseURL: projectURL,
                    supabaseKey: publishableKey,
                    options: SupabaseClientOptions(
                        auth: .init(
                            storage: EphemeralAuthStorage(),
                            autoRefreshToken: false,
                            emitLocalSessionAsInitialSession: true
                        ),
                        global: globalOptions
                    )
                )
                _ = try await ephemeralClient.auth.signIn(email: email, password: password)
                try? await ephemeralClient.auth.signOut(scope: .local)
            } else {
                _ = try await client.auth.signIn(email: email, password: password)
            }
        } catch let error as AuthError {
            switch error {
            case .api(_, let errorCode, _, let response)
                where errorCode == .invalidCredentials || response.statusCode == 400 || response.statusCode == 401:
                throw AuthBackendError.invalidCurrentPassword
            default:
                throw error
            }
        }
    }

    public func changePassword(currentPassword: String, newPassword: String, otpCode: String) async throws {
        let user = try await currentUser()
        try await verifyCurrentPassword(currentPassword)
        if !otpCode.isEmpty {
            try await verifyPasswordResetOTP(email: user?.email, phone: user?.phone, token: otpCode)
        }
        _ = try await client.auth.update(user: UserAttributes(password: newPassword))
    }

    public func changePassword(currentPassword: String, newPassword: String) async throws {
        try await verifyCurrentPassword(currentPassword)
        _ = try await client.auth.update(user: UserAttributes(password: newPassword))
    }
}
