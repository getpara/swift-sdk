@testable import ParaSwift
import Security
import XCTest

final class BridgeResultSafetyTests: XCTestCase {
    // MARK: - ENG-7899: logout and account deletion report a saved session they couldn't remove

    @MainActor
    func testSignOutReportsASavedSessionItCouldNotRemove() async {
        let signOuts: [(String, String, (ParaManager) async throws -> Void)] = [
            ("logout", "Logged out", { try await $0.logout() }),
            ("deleteAccount", "Account deleted", { try await $0.deleteAccount() }),
        ]

        for (method, completed, signOut) in signOuts {
            let manager = StubBridgeParaManager()
            let store = StubSessionStore(clearError: SessionPersistenceError.keychainError(errSecInteractionNotAllowed))
            manager.sessionPersistence = store
            manager.wallets = [Wallet(id: "wallet-1", signer: "share", address: nil, publicKey: nil)]

            let error = await thrownError { try await signOut(manager) }
            guard case let ParaError.error(message)? = error else {
                return XCTFail("\(method) must report that the saved session survived, got \(String(describing: error))")
            }
            XCTAssertTrue(message.hasPrefix(completed), "\(method) says what already succeeded: \(message)")
            XCTAssertEqual(manager.calls, [method])
            XCTAssertEqual(store.clearCalls, 1)
            XCTAssertTrue(manager.wallets.isEmpty, "\(method) still clears in-memory state")
            XCTAssertEqual(manager.sessionState, .inactive)
        }
    }

    @MainActor
    func testSignOutSucceedsWhenTheSavedSessionIsRemoved() async throws {
        let manager = StubBridgeParaManager()
        let store = StubSessionStore()
        manager.sessionPersistence = store

        try await manager.logout()

        XCTAssertEqual(store.clearCalls, 1)
        XCTAssertEqual(manager.sessionState, .inactive)
    }

    // MARK: - ENG-7900: hosted auth only finishes when the bridge confirms it

    @MainActor
    func testHostedAuthRejectsAnUnconfirmedLoginOrSignup() async {
        let manager = StubBridgeParaManager()
        let unconfirmed: [(AuthStage, [String: Any])] = [
            (.login, [:]), // waitForLogin returned nil
            (.signup, ["waitForSignup": false]),
            (.verify, ["waitForSignup": "unexpected"]),
            (.signup, ["waitForSignup": 2]),
        ]

        for (stage, replies) in unconfirmed {
            manager.replies = replies
            let error = await thrownError { try await manager.waitForHostedAuthCompletion(initialStage: stage) }
            guard case ParaError.bridgeError? = error else {
                return XCTFail("An unconfirmed \(stage) must not complete, got \(String(describing: error))")
            }
        }
    }

    @MainActor
    func testHostedAuthCompletesWhenTheBridgeConfirms() async throws {
        let manager = StubBridgeParaManager()
        manager.replies = ["waitForLogin": ["needsWallet": false], "waitForSignup": true]

        try await manager.waitForHostedAuthCompletion(initialStage: .login)
        try await manager.waitForHostedAuthCompletion(initialStage: .signup)
        try await manager.waitForHostedAuthCompletion(initialStage: .verify)
    }

    // MARK: - ENG-7903: a wallet row without a string id throws instead of crashing

    func testBridgeWalletRowNeedsAStringId() throws {
        XCTAssertThrowsError(try Wallet.fromBridge(["address": "0xabc"]))
        XCTAssertThrowsError(try Wallet.fromBridge(["id": 42]))
        XCTAssertEqual(try Wallet.fromBridge(["id": "wallet-1", "type": "EVM"]).id, "wallet-1")
    }

    @MainActor
    func testFetchWalletsThrowsOnAMalformedRow() async throws {
        let manager = StubBridgeParaManager()
        manager.replies = ["fetchWallets": [["id": "wallet-1"], ["address": "0xabc"]]]

        let error = await thrownError { _ = try await manager.fetchWallets() }
        guard case ParaError.bridgeError? = error else {
            return XCTFail("A wallet row without an id must throw, got \(String(describing: error))")
        }

        manager.replies = ["fetchWallets": [["id": "wallet-1", "type": "SOLANA"]]]
        let wallets = try await manager.fetchWallets()
        XCTAssertEqual(wallets.map(\.id), ["wallet-1"])
    }

    // MARK: - ENG-7904: SOL amounts that can't be lamports throw instead of trapping

    func testSolAmountsThatAreNotValidLamportsThrow() {
        let to = "11111111111111111111111111111111"
        let invalid: [Double] = [-1, -0.5, 0, 1e-10, .nan, .infinity, -.infinity, 1e30, Double(UInt64.max) / 1e9]

        for sol in invalid {
            XCTAssertThrowsError(try SolanaTransaction(to: to, sol: sol), "\(sol) SOL") { error in
                guard case SolanaTransactionError.invalidAmount = error else {
                    return XCTFail("Expected invalidAmount for \(sol) SOL, got \(error)")
                }
            }
        }
    }

    func testValidSolAmountsMapToLamports() throws {
        let to = "11111111111111111111111111111111"
        XCTAssertEqual(try SolanaTransaction(to: to, sol: 1.5).lamports, 1_500_000_000)
        XCTAssertEqual(try SolanaTransaction(to: to, sol: 0.000000001).lamports, 1)
    }
}

/// The error `body` throws, or nil when it returns.
private func thrownError(_ body: () async throws -> Void) async -> Error? {
    do {
        try await body()
        return nil
    } catch {
        return error
    }
}

/// Answers bridge messages from `replies` and records which methods were called.
private final class StubBridgeParaManager: ParaManager {
    var replies: [String: Any] = [:]
    private(set) var calls: [String] = []

    init() {
        super.init(
            environment: .dev(relyingPartyId: "test", jsBridgeUrl: URL(string: "about:blank")),
            apiKey: "test",
            appScheme: "test",
        )
        // This fixture answers bridge messages itself, so stop the real bridge's initialization task.
        paraWebView.initializationError = ParaWebViewError.webViewNotReady
    }

    override func ensureWebViewReady() async throws {}

    override func postMessage(method: String, payload _: Encodable, timeout _: TimeInterval?) async throws -> Any? {
        calls.append(method)
        return replies[method]
    }
}

private final class StubSessionStore: SessionPersistenceStoring {
    private let clearError: Error?
    private(set) var clearCalls = 0

    init(clearError: Error? = nil) {
        self.clearError = clearError
    }

    func update(environment _: ParaEnvironment, apiKey _: String) {}
    func save(snapshot _: SessionSnapshot) async throws {}
    func load() async throws -> SessionSnapshot? {
        nil
    }

    func clear() async throws {
        clearCalls += 1
        if let clearError {
            throw clearError
        }
    }
}
