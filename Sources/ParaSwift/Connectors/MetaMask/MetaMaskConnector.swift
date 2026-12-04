// swiftformat:disable:redundantSelf

//
//  MetaMaskConnector.swift
//  ParaSwift
//
//  Created by Tyson Williams on 2/8/25.
//

import BigInt
import Foundation
import os
import UIKit

/// Main connector class for interacting with MetaMask
public class MetaMaskConnector: ObservableObject {
    private let logger = Logger(subsystem: "com.paraSwift", category: "MetaMaskConnector")

    /// Shared instance for deep link handling
    private static var activeInstance: MetaMaskConnector?

    // MARK: - Properties

    private let para: ParaManager
    private let appUrl: String
    private let config: MetaMaskConfig
    private let channelId = UUID().uuidString

    /// Whether MetaMask is currently connected
    @Published public private(set) var isConnected = false
    /// Connected MetaMask accounts
    @Published public private(set) var accounts: [String] = []
    /// Current chain ID (e.g., "0x1" for Ethereum mainnet)
    @Published public private(set) var chainId: String?

    private var currentMessageType: MetaMaskMessageType?
    /// Opens a MetaMask URL. Tests replace it; nil uses `UIApplication`.
    var urlOpener: ((URL) throws -> Void)?
    private lazy var originatorInfo: OriginatorInfo = .init(url: appUrl, apiVersion: config.apiVersion, platform: "ios", title: config.appName, dappId: config.appId)

    // MARK: - Continuation Management

    private var continuation: Any? {
        didSet { currentMessageType = continuation != nil ? currentMessageType : nil }
    }

    /// Numbers requests, so a cancellation, open failure or login that finishes late cannot end a newer request.
    /// A connect takes a new number when its login starts, so cancelling the caller no longer ends it.
    private var requestNumber = 0

    /// Runs on main, like deep-link handling, so a request is started and completed on one thread.
    /// Cancelling the calling task fails the request with `CancellationError` and frees the connector.
    @MainActor
    private func withContinuation<T>(type: MetaMaskMessageType, _ body: (CheckedContinuation<T, Error>) throws -> Void) async throws -> T {
        try Task.checkCancellation()
        guard currentMessageType == nil else {
            logger.error("Already processing message of type: \(String(describing: self.currentMessageType))")
            throw MetaMaskError.alreadyProcessing
        }

        requestNumber += 1
        let request = requestNumber
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                self.currentMessageType = type
                do {
                    try body(cont)
                } catch {
                    self.continuation = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            DispatchQueue.main.async { self.fail(request: request, with: CancellationError()) }
        }
    }

    /// Fails `request` if it is still the pending one. Call on main.
    private func fail(request: Int, with error: Error) {
        guard request == requestNumber else { return }
        complete(with: error)
    }

    private func complete<T>(with result: T) {
        logger.debug("Operation completed successfully.")
        guard let continuation = continuation as? CheckedContinuation<T, Error> else { return }
        self.continuation = nil
        continuation.resume(returning: result)

        // Clear active instance after successful operation
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
    }

    private func complete(with error: Error) {
        logger.error("Operation completed with error: \(error.localizedDescription)")
        guard let continuation else { return }
        self.continuation = nil

        switch continuation {
        case let cont as CheckedContinuation<Void, Error>:
            cont.resume(throwing: error)
        case let cont as CheckedContinuation<String, Error>:
            cont.resume(throwing: error)
        default:
            break
        }

        // Clear active instance after error
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
    }

    // MARK: - Initialization

    /// Initialize a new MetaMask connector
    /// - Parameters:
    ///   - para: The Para manager instance
    ///   - appUrl: Your application's URL
    ///   - config: MetaMask configuration
    public init(para: ParaManager, appUrl: String, config: MetaMaskConfig) {
        self.para = para
        self.appUrl = appUrl
        self.config = config
        logger.debug("Initialized MetaMaskConnector with appUrl: \(appUrl) and appScheme: \(para.appScheme)")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Deep Link Handling

    /// Static method to handle deep link URLs from MetaMask. Call on the main thread.
    /// - Parameter url: The URL to handle
    /// - Returns: Whether the URL was handled successfully
    @discardableResult
    public static func handleDeepLink(_ url: URL) -> Bool {
        guard let instance = activeInstance else {
            return false
        }
        return instance.handleURL(url)
    }

    /// Handles deep link URLs from MetaMask. Call on the main thread.
    /// - Parameter url: The URL to handle
    /// - Returns: Whether the URL was handled successfully
    @discardableResult
    public func handleURL(_ url: URL) -> Bool {
        guard url.host == "mmsdk" else {
            logger.debug("Received deep link with invalid URL: \(url)")
            return false
        }

        logger.debug("Handling deep link: \(url.absoluteString)")
        do {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  let messageParam = components.queryItems?.first(where: { $0.name == "message" })?.value,
                  let messageData = Data(base64Encoded: messageParam)
            else {
                logger.error("Deep link is missing required parameters.")
                throw MetaMaskError.invalidResponse
            }

            switch currentMessageType {
            case .connect:
                let response = try JSONDecoder().decode(ConnectResponse.self, from: messageData)
                logger.debug("Decoded connect response: chainId=\(response.data.chainId), accounts=\(response.data.accounts)")
                handleConnectResult(response)
            case .signMessage, .sendTransaction:
                let response = try JSONDecoder().decode(MetaMaskResponse<String>.self, from: messageData)
                logger.debug("Decoded signMessage/transaction response successfully.")
                handleResponse(response)
            case .none:
                logger.debug("No active message type for deep link handling.")
            }
            return true
        } catch {
            logger.error("Error handling deep link: \(error.localizedDescription)")
            complete(with: MetaMaskError.invalidResponse)
            return false
        }
    }

    private func handleResponse<T>(_ response: MetaMaskResponse<T>) {
        if let error = response.data.error {
            complete(with: MetaMaskError.metaMaskError(code: error.code, message: error.message))
            return
        }

        guard let result = response.data.result else {
            complete(with: MetaMaskError.invalidResponse)
            return
        }

        switch (currentMessageType, result) {
        case let (.connect, connectResponse as ConnectResponse):
            handleConnectResult(connectResponse)
        case let (.signMessage, signature as String):
            complete(with: signature as! T)
        case let (.sendTransaction, txHash as String):
            complete(with: txHash as! T)
        default:
            complete(with: MetaMaskError.invalidResponse)
        }
    }

    private func handleConnectResult(_ response: ConnectResponse) {
        logger.debug("Handling connect result: chainId=\(response.data.chainId), accounts=\(response.data.accounts)")
        chainId = response.data.chainId
        accounts = response.data.accounts
        isConnected = true

        requestNumber += 1
        let request = requestNumber
        Task { @MainActor in
            do {
                guard let address = accounts.first, !address.isEmpty else {
                    logger.error("No valid address found in connect response")
                    complete(with: MetaMaskError.invalidResponse)
                    return
                }

                logger.debug("Attempting external wallet login: address=\(address)")
                try await para.loginExternalWallet(wallet: ExternalWalletInfo(
                    address: address,
                    type: .evm,
                    provider: "metamask",
                ))
                logger.debug("External wallet login completed")
                if request == requestNumber {
                    complete(with: ())
                }
            } catch {
                logger.error("External wallet login failed: \(error.localizedDescription)")
                fail(request: request, with: error)
            }
        }
    }

    // MARK: - Public Methods

    /// Initiates a connection request to MetaMask.
    public func connect() async throws {
        logger.debug("Initiating MetaMask connection")
        // Set this as the active instance for deep link handling
        Self.activeInstance = self

        try await withContinuation(type: .connect) { (_: CheckedContinuation<Void, Error>) in
            do {
                let originatorData = try originatorInfo.encode()
                let url = try makeMetaMaskURL(host: "connect", originatorInfo: originatorData)
                logger.debug("Opening MetaMask URL: \(url.absoluteString)")
                try self.openMetaMaskURL(url)
            } catch {
                logger.error("Failed to construct connect URL: \(error.localizedDescription)")
                throw error
            }
        }
    }

    /// Initiates a personal sign request.
    /// - Parameters:
    ///   - message: The message to sign
    ///   - account: The account to sign with
    /// - Returns: The signature
    public func signMessage(_ message: String, account: String) async throws -> String {
        logger.debug("Initiating signMessage for account: \(account)")
        // Set this as the active instance for deep link handling
        Self.activeInstance = self

        let request = SignMessageRequest(params: [message, account])
        let encodedMessage = try request.encode()

        return try await withContinuation(type: .signMessage) { (_: CheckedContinuation<String, Error>) in
            do {
                let url = try makeMetaMaskURL(host: "mmsdk", message: encodedMessage, account: "\(account)@\(chainId ?? "")")
                logger.debug("SignMessage URL: \(url.absoluteString)")
                try self.openMetaMaskURL(url)
            } catch {
                logger.error("Error constructing signMessage URL: \(error.localizedDescription)")
                throw error
            }
        }
    }

    /// Internal implementation for sending transactions.
    /// This method handles the low-level communication with MetaMask.
    /// For general usage, prefer the EVMTransaction-based overload.
    /// - Parameters:
    ///   - transaction: The transaction details in MetaMask's expected format
    ///   - account: The account to send from
    /// - Returns: The transaction hash
    func sendTransaction(_ transaction: [String: String], account: String) async throws -> String {
        logger.debug("Initiating sendTransaction for account: \(account)")
        // Set this as the active instance for deep link handling
        Self.activeInstance = self

        let request = SendTransactionRequest(params: [transaction])
        let encodedMessage = try request.encode()

        return try await withContinuation(type: .sendTransaction) { (_: CheckedContinuation<String, Error>) in
            do {
                let url = try makeMetaMaskURL(host: "mmsdk", message: encodedMessage, account: "\(account)@\(chainId ?? "")")
                logger.debug("SendTransaction URL: \(url.absoluteString)")
                try self.openMetaMaskURL(url)
            } catch {
                logger.error("Error constructing sendTransaction URL: \(error.localizedDescription)")
                throw error
            }
        }
    }

    /// Initiates a transaction request using an EVMTransaction.
    /// This is the recommended method for sending transactions.
    /// - Parameters:
    ///   - transaction: The EVMTransaction object containing the transaction details
    ///   - account: The account to send from
    /// - Returns: The transaction hash
    public func sendTransaction(_ transaction: EVMTransaction, account: String) async throws -> String {
        let metaMaskTx = try transaction.toMetaMaskFormat(from: account)
        return try await sendTransaction(metaMaskTx, account: account)
    }
}

// MARK: - URL Construction

private extension MetaMaskConnector {
    private func openMetaMaskURL(_ url: URL) throws {
        if let urlOpener {
            try urlOpener(url)
            return
        }
        if !UIApplication.shared.canOpenURL(url) {
            logger.debug("MetaMask is not installed. Opening App Store...")
            let appStoreURL = URL(string: "https://apps.apple.com/us/app/metamask-blockchain-wallet/id1438144202")!
            DispatchQueue.main.async {
                UIApplication.shared.open(appStoreURL)
            }
            throw MetaMaskError.notInstalled
        }
        // Called while withContinuation starts the request on main, so no cancellation can run in between.
        let request = requestNumber
        UIApplication.shared.open(url) { opened in
            if !opened {
                self.fail(request: request, with: ParaError.error("Could not open MetaMask"))
            }
        }
    }

    /// Constructs a URL for MetaMask communication
    func makeMetaMaskURL(
        host: String,
        message: String? = nil,
        account: String? = nil,
        originatorInfo: String? = nil
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = "metamask"
        components.host = host

        var queryItems = [
            URLQueryItem(name: "scheme", value: para.appScheme),
            URLQueryItem(name: "channelId", value: channelId),
        ]

        if let message {
            queryItems.append(URLQueryItem(name: "message", value: message))
        }
        if let account {
            queryItems.append(URLQueryItem(name: "account", value: account))
        }
        if let originatorInfo {
            queryItems.append(URLQueryItem(name: "comm", value: "deeplinking"))
            queryItems.append(URLQueryItem(name: "originatorInfo", value: originatorInfo))
        }

        components.queryItems = queryItems

        guard let url = components.url else {
            throw MetaMaskError.invalidURL
        }
        return url
    }
}

// MARK: - EVMTransaction Extension

extension EVMTransaction {
    /// Converts the transaction to MetaMask format
    /// - Parameter from: The sender address
    /// - Returns: Transaction in MetaMask format
    /// - Throws: If the transaction has fields this request cannot carry, rather than sending a different transaction:
    ///   `smartContractAbi`, `smartContractFunctionName` or `smartContractFunctionArgs` (pass ABI-encoded calldata in
    ///   `data` instead), or a non-empty `accessList`.
    func toMetaMaskFormat(from: String) throws -> [String: String] {
        guard smartContractAbi == nil, smartContractFunctionName == nil, smartContractFunctionArgs == nil else {
            throw ParaError.error("MetaMask transactions need ABI-encoded calldata in `data`, not smartContractAbi, smartContractFunctionName or smartContractFunctionArgs")
        }
        guard accessList?.isEmpty ?? true else {
            throw ParaError.error("MetaMask transactions do not support accessList")
        }

        var tx: [String: String] = ["from": from]

        // Helper function to convert BigUInt to hex string
        func toHexString(_ value: BigUInt?) -> String? {
            value.map { "0x" + String($0, radix: 16) }
        }

        if let to { tx["to"] = to }
        if let value = toHexString(value) { tx["value"] = value }
        if let gasLimit = toHexString(gasLimit) { tx["gas"] = gasLimit }
        if let gasPrice = toHexString(gasPrice) { tx["gasPrice"] = gasPrice }
        if let maxPriorityFeePerGas = toHexString(maxPriorityFeePerGas) { tx["maxPriorityFeePerGas"] = maxPriorityFeePerGas }
        if let maxFeePerGas = toHexString(maxFeePerGas) { tx["maxFeePerGas"] = maxFeePerGas }
        // Note: Nonce is intentionally excluded to let MetaMask handle it automatically
        // This prevents "nonce too low" errors when the external wallet has transaction history
        if let type { tx["type"] = "0x" + String(type, radix: 16) }
        if let chainId = toHexString(chainId) { tx["chainId"] = chainId }
        // Same rule as the bridge: calldata, or the bytecode for a deployment
        if let data = data ?? smartContractByteCode { tx["data"] = data }

        return tx
    }
}
