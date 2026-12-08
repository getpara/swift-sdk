@testable import ParaSwift
import XCTest

/// The typed send reaches MetaMask with its calldata (ENG-7901), and a pending request can be cancelled without
/// leaving the connector stuck (ENG-7905).
@MainActor
final class MetaMaskConnectorTests: XCTestCase {
    private let account = "0x19E7E376E7C213B7E7e7e46cc70A5dD086DAff2A"
    private let token = "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
    private let calldata = "0xa9059cbb00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001"

    private var connector: MetaMaskConnector!
    private var opened: [URL] = []

    override func setUp() async throws {
        let para = ParaManager(
            environment: .dev(relyingPartyId: "test", jsBridgeUrl: URL(string: "about:blank")),
            apiKey: "test",
            appScheme: "myapp",
        )
        connector = MetaMaskConnector(
            para: para,
            appUrl: "https://host.example",
            config: MetaMaskConfig(appName: "Host", appId: "com.host"),
        )
        opened = []
        connector.urlOpener = { [weak self] url in self?.opened.append(url) }
    }

    // MARK: - Helpers

    /// The JSON-RPC request in the last URL the connector opened.
    private func lastRequest() throws -> [String: Any] {
        let url = try XCTUnwrap(opened.last)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let encoded = try XCTUnwrap(items?.first { $0.name == "message" }?.value)
        let data = try XCTUnwrap(Data(base64Encoded: encoded))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Starts a request and waits until the connector has opened MetaMask.
    private func start(_ operation: @escaping @MainActor (MetaMaskConnector) async throws -> String) async throws -> Task<String, Error> {
        let connector = try XCTUnwrap(connector)
        let alreadyOpened = opened.count
        let task = Task { try await operation(connector) }
        for _ in 0 ..< 200 where opened.count == alreadyOpened {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(opened.count, alreadyOpened + 1, "The connector did not open MetaMask")
        return task
    }

    private func startSign() async throws -> Task<String, Error> {
        let account = account
        return try await start { try await $0.signMessage("hello", account: account) }
    }

    /// The error `task` ends with, waiting at most two seconds so a stuck request fails the test instead of hanging it.
    private func error(of task: Task<String, Error>, file: StaticString = #filePath, line: UInt = #line) async -> Error? {
        let ended = expectation(description: "The request ended")
        var caught: Error?
        Task {
            do {
                let value = try await task.value
                XCTFail("Expected an error, got \(value)", file: file, line: line)
            } catch {
                caught = error
            }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 2)
        return caught
    }

    private func assertCancelled(_ task: Task<String, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        let error = await error(of: task, file: file, line: line)
        XCTAssertTrue(error is CancellationError, "Expected cancellation, got \(String(describing: error))", file: file, line: line)
    }

    private func reply(_ data: [String: Any]) throws -> URL {
        let json = try JSONSerialization.data(withJSONObject: ["data": data])
        var components = URLComponents()
        components.scheme = "myapp"
        components.host = "mmsdk"
        components.queryItems = [URLQueryItem(name: "message", value: json.base64EncodedString())]
        return try XCTUnwrap(components.url)
    }

    // MARK: - ENG-7901

    func testTypedSendCarriesCalldata() async throws {
        let account = account
        let tx = EVMTransaction(to: token, value: 0, gasLimit: 60000, chainId: 1, data: calldata, type: 2)
        let task = try await start { try await $0.sendTransaction(tx, account: account) }

        let request = try lastRequest()
        XCTAssertEqual(request["method"] as? String, "eth_sendTransaction")
        let params = try XCTUnwrap((request["params"] as? [[String: String]])?.first)
        XCTAssertEqual(params["data"], calldata)
        XCTAssertEqual(params["to"], token)
        XCTAssertEqual(params["from"], account)

        task.cancel()
        await assertCancelled(task)
    }

    func testTypedSendRejectsABIFieldsWithoutOpeningMetaMask() async throws {
        let connector = try XCTUnwrap(connector)
        let account = account
        let tx = EVMTransaction(contract: token, abi: "[]", function: "transfer", args: ["0x1", "1"], gasLimit: 60000)

        let send = Task { try await connector.sendTransaction(tx, account: account) }
        let error = await error(of: send)
        XCTAssertNotNil(error)
        XCTAssertFalse(error is CancellationError)
        XCTAssertTrue(opened.isEmpty)

        let next = try await startSign()
        next.cancel()
        await assertCancelled(next)
    }

    // MARK: - ENG-7905

    func testCancellingAPendingRequestFreesTheConnector() async throws {
        let first = try await startSign()
        first.cancel()
        await assertCancelled(first)

        // Before the fix this threw alreadyProcessing.
        let second = try await startSign()
        second.cancel()
        await assertCancelled(second)
    }

    func testLateReplyAfterCancellationIsIgnored() async throws {
        let task = try await startSign()
        task.cancel()
        await assertCancelled(task)

        // The reply to the cancelled request has nothing to complete and must not resume it again.
        try connector.handleURL(reply(["result": "0xsignature"]))
        try connector.handleURL(reply(["error": ["code": 4001, "message": "User rejected"]]))

        let next = try await startSign()
        next.cancel()
        await assertCancelled(next)
    }

    func testAlreadyCancelledTaskDoesNotOpenMetaMask() async throws {
        let connector = try XCTUnwrap(connector)
        let account = account
        let task = Task { @MainActor () -> String in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await connector.signMessage("hello", account: account)
        }

        await assertCancelled(task)
        XCTAssertTrue(opened.isEmpty)
    }
}
