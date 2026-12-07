import Foundation
import XCTest
import Supabase
@testable import AuthKit
@testable import AuthKitSupabase

final class SupabaseBackendCoverageTests: XCTestCase {

    private let testURL = URL(string: "https://mock.supabase.co") ?? URL(fileURLWithPath: "/")
    private let testKey = "mock_publishable_key"
    private let callbackURL = URL(string: "mock://callback") ?? URL(fileURLWithPath: "/")

    private let futureSessionJSON = Data("""
    {
      "access_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwiZXhwIjo0MTAyNDQ0ODAwLCJzdWIiOiJmMzNkM2VjOS1hMmVlLTQ3YzQtODBlMS01YmQ5MTlmM2Q4YjgiLCJlbWFpbCI6InRlc3RAZXhhbXBsZS5jb20iLCJwaG9uZSI6IiIsImFwcF9tZXRhZGF0YSI6eyJwcm92aWRlciI6ImVtYWlsIn0sInVzZXJfbWV0YWRhdGEiOnt9LCJyb2xlIjoiYXV0aGVudGljYXRlZCJ9.sig",
      "token_type": "bearer",
      "expires_in": 3600,
      "expires_at": 4102444800,
      "refresh_token": "mock_refresh_token",
      "user": {
        "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
        "aud": "authenticated",
        "role": "authenticated",
        "email": "test@example.com",
        "phone": "",
        "app_metadata": {},
        "user_metadata": {
          "full_name": "Ada Lovelace",
          "phone_number": "+15550199"
        },
        "identities": [
          {
            "id": "ident-1",
            "identity_id": "11111111-1111-1111-1111-111111111111",
            "user_id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
            "provider": "github",
            "created_at": "2022-03-30T10:33:41.005433Z",
            "updated_at": "2022-03-30T10:33:41.022688Z"
          }
        ],
        "created_at": "2022-03-30T10:33:41.005433Z",
        "updated_at": "2022-03-30T10:33:41.022688Z"
      }
    }
    """.utf8)

    private let updatedUserJSON = Data("""
    {
      "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
      "aud": "authenticated",
      "role": "authenticated",
      "email": "updated@example.com",
      "phone": "",
      "app_metadata": {
        "provider": "email"
      },
      "user_metadata": {
        "first_name": "Grace",
        "last_name": "Hopper",
        "phone": "+15550123"
      },
      "created_at": "2022-03-30T10:33:41.005433Z",
      "updated_at": "2022-03-30T10:33:41.022688Z"
    }
    """.utf8)

    private let clearedMetadataUserJSON = Data("""
    {
      "id": "f33d3ec9-a2ee-47c4-80e1-5bd919f3d8b8",
      "aud": "authenticated",
      "role": "authenticated",
      "email": "cleared@example.com",
      "phone": "+15559999",
      "app_metadata": {
        "provider": "email"
      },
      "user_metadata": {
        "first_name": "",
        "last_name": "",
        "full_name": "",
        "name": "",
        "phone": "",
        "phone_number": ""
      },
      "created_at": "2022-03-30T10:33:41.005433Z",
      "updated_at": "2022-03-30T10:33:41.022688Z"
    }
    """.utf8)

    override func tearDown() {
        MockSupabaseURLProtocol.requestHandler = nil
        super.tearDown()
    }

    private func makeBackend() -> SupabaseAuthBackend {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockSupabaseURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let manager = SupabaseManager(
            url: testURL,
            publishableKey: testKey,
            authOptions: .init(storage: InMemoryAuthStorage(), flowType: .implicit, autoRefreshToken: false),
            globalOptions: .init(session: session)
        )
        return SupabaseAuthBackend(manager: manager)
    }

    private func makeResponse(for request: URLRequest, statusCode: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url ?? testURL,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        ) ?? HTTPURLResponse()
    }

    func testSignUpWithSessionAndCurrentUserFallback() async throws {
        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/user") && request.httpMethod == "GET" {
                let err = Data("{\"error\":\"server_error\",\"message\":\"boom\"}".utf8)
                return (self.makeResponse(for: request, statusCode: 500), err)
            }
            return (self.makeResponse(for: request), self.futureSessionJSON)
        }

        let backend = makeBackend()
        let confirmationRequired = try await backend.signUp(email: "test@example.com", password: "password123")
        XCTAssertFalse(confirmationRequired)

        let fallbackUser = try await backend.currentUser()
        XCTAssertEqual(fallbackUser?.firstName, "Ada")
        XCTAssertEqual(fallbackUser?.lastName, "Lovelace")
        XCTAssertEqual(fallbackUser?.phone, "+15550199")
        XCTAssertEqual(fallbackUser?.provider, "github")
    }

    func testRequestPasswordResetWithoutRedirectAndUpdateProfilePaths() async throws {
        var putRequests: [URLRequest] = []
        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/recover") {
                return (self.makeResponse(for: request), Data("{}".utf8))
            }
            if path.hasSuffix("/user") && request.httpMethod == "PUT" {
                putRequests.append(request)
                if putRequests.count == 2 {
                    return (self.makeResponse(for: request), self.clearedMetadataUserJSON)
                }
                return (self.makeResponse(for: request), self.updatedUserJSON)
            }
            return (self.makeResponse(for: request), self.futureSessionJSON)
        }

        let backend = makeBackend()
        _ = try await backend.signIn(email: "test@example.com", password: "pwd")
        try await backend.requestPasswordReset(email: "test@example.com")

        let firstUpdate = try await backend.updateProfile(
            firstName: "Grace",
            lastName: "Hopper",
            phone: "+15550123"
        )
        XCTAssertEqual(firstUpdate.email, "updated@example.com")
        XCTAssertEqual(firstUpdate.firstName, "Grace")
        XCTAssertEqual(firstUpdate.lastName, "Hopper")
        XCTAssertEqual(firstUpdate.phone, "+15550123")
        XCTAssertEqual(putRequests.count, 1)

        let clearedUpdate = try await backend.updateProfile(
            email: "cleared@example.com",
            firstName: "",
            lastName: "",
            phone: "   "
        )
        XCTAssertEqual(putRequests.count, 2)
        XCTAssertEqual(clearedUpdate.email, "cleared@example.com")
        XCTAssertNil(clearedUpdate.firstName)
        XCTAssertNil(clearedUpdate.lastName)
        XCTAssertNil(clearedUpdate.phone)
    }

    func testPasswordResetOTPVerifyAndChangePasswordPaths() async throws {
        var verifyAttempt = 0
        var requestedPaths: [String] = []

        MockSupabaseURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append("\(request.httpMethod ?? ""):\(path)")
            if path.hasSuffix("/recover") || path.hasSuffix("/otp") {
                return (self.makeResponse(for: request), Data("{}".utf8))
            }
            if path.hasSuffix("/verify") {
                verifyAttempt += 1
                if verifyAttempt == 1 {
                    let err = Data("{\"error\":\"otp_expired\",\"error_description\":\"retry recovery\"}".utf8)
                    return (self.makeResponse(for: request, statusCode: 400), err)
                }
                return (self.makeResponse(for: request), self.futureSessionJSON)
            }
            if path.hasSuffix("/user") {
                return (self.makeResponse(for: request), self.updatedUserJSON)
            }
            return (self.makeResponse(for: request), self.futureSessionJSON)
        }

        let backend = makeBackend()

        try await backend.sendPasswordResetOTP(email: "test@example.com", phone: nil)
        try await backend.sendPasswordResetOTP(email: nil, phone: "+15550199")
        try await backend.sendPasswordResetOTP(email: nil, phone: nil)

        try await backend.verifyPasswordResetOTP(email: "test@example.com", phone: nil, token: "123456")
        try await backend.verifyPasswordResetOTP(email: nil, phone: "+15550199", token: "654321")
        try await backend.verifyPasswordResetOTP(email: nil, phone: nil, token: "000000")

        _ = try await backend.signIn(email: "test@example.com", password: "pwd")
        try await backend.changePassword(currentPassword: "pwd", newPassword: "new-password-1", otpCode: "111222")
        try await backend.changePassword(currentPassword: "new-password-1", newPassword: "new-password-2")

        XCTAssertTrue(requestedPaths.contains("POST:/auth/v1/recover"))
        XCTAssertTrue(requestedPaths.contains("POST:/auth/v1/otp"))
        XCTAssertTrue(requestedPaths.contains("POST:/auth/v1/verify"))
        XCTAssertTrue(requestedPaths.contains("PUT:/auth/v1/user"))
    }
}
