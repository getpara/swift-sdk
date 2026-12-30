import Foundation

/// Bridge surface required by `ParaHeadlessOnRampCheckout`.
@MainActor
public protocol ParaHeadlessOnRampClient: AnyObject {
    var environment: ParaEnvironment { get }

    func getHeadlessOnRampQuote(_ params: ParaHeadlessOnRampQuoteParams) async throws -> ParaHeadlessOnRampQuoteResult
    func getHeadlessOnRampRequirements(_ params: ParaHeadlessOnRampRequirementsParams) async throws -> ParaHeadlessOnRampRequirementsResult
    func acceptHeadlessOnRampAgreements(_ params: ParaHeadlessOnRampAgreementsParams) async throws -> ParaHeadlessOnRampAgreementsResult
    func createHeadlessOnRampOrder(_ params: ParaHeadlessOnRampOrderParams) async throws -> ParaHeadlessOnRampOrderResult
    func getOnRampOrder(
        walletId: String?,
        purchaseId: String,
        externalWalletAddress: String?,
        walletType: String?,
        address: String?
    ) async throws -> ParaOnRampOrder
    func getKycStatus() async throws -> ParaKycStatusResult
    func createKycSession() async throws -> ParaKycSessionResult
    @available(*, deprecated, message: "Sharing a verified ID now happens on Para's page. The ramp's own identity check still works.")
    func shareKyc(_ params: ParaShareKycParams) async throws -> ParaShareKycResult
}

public extension ParaHeadlessOnRampClient {
    func getOnRampOrder(
        walletId: String? = nil,
        purchaseId: String,
        externalWalletAddress: String? = nil,
        walletType: String? = nil,
        address: String? = nil
    ) async throws -> ParaOnRampOrder {
        try await getOnRampOrder(
            walletId: walletId,
            purchaseId: purchaseId,
            externalWalletAddress: externalWalletAddress,
            walletType: walletType,
            address: address
        )
    }
}

private struct EmptyHeadlessBridgePayload: Encodable {}

private struct KycShareProviderPayload: Encodable {
    let provider: ParaKycShareProvider
}

// MARK: - Headless On-Ramp & Reusable KYC Operations

extension ParaManager: ParaHeadlessOnRampClient {
    /// Fetches a routed headless on-ramp quote (card, Apple Pay, or Google Pay).
    public func getHeadlessOnRampQuote(
        _ params: ParaHeadlessOnRampQuoteParams
    ) async throws -> ParaHeadlessOnRampQuoteResult {
        try await invokeHeadlessBridge(method: "getHeadlessOnRampQuote", payload: params, as: ParaHeadlessOnRampQuoteResult.self)
    }

    /// Checks verification, contact, and legal-agreement prerequisites for a headless on-ramp order.
    public func getHeadlessOnRampRequirements(
        _ params: ParaHeadlessOnRampRequirementsParams
    ) async throws -> ParaHeadlessOnRampRequirementsResult {
        try await invokeHeadlessBridge(
            method: "getHeadlessOnRampRequirements",
            payload: params,
            as: ParaHeadlessOnRampRequirementsResult.self
        )
    }

    /// Records acceptance of provider/issuer agreements returned by `getHeadlessOnRampRequirements`.
    public func acceptHeadlessOnRampAgreements(
        _ params: ParaHeadlessOnRampAgreementsParams
    ) async throws -> ParaHeadlessOnRampAgreementsResult {
        try await invokeHeadlessBridge(
            method: "acceptHeadlessOnRampAgreements",
            payload: params,
            as: ParaHeadlessOnRampAgreementsResult.self
        )
    }

    /// Creates a routed headless on-ramp purchase and provider payment order.
    public func createHeadlessOnRampOrder(
        _ params: ParaHeadlessOnRampOrderParams
    ) async throws -> ParaHeadlessOnRampOrderResult {
        try await invokeHeadlessBridge(
            method: "createHeadlessOnRampOrder",
            payload: params,
            as: ParaHeadlessOnRampOrderResult.self
        )
    }

    /// Fetches the user's reusable KYC verification status and previously shared providers.
    public func getKycStatus() async throws -> ParaKycStatusResult {
        try await invokeHeadlessBridge(
            method: "getKycStatus",
            payload: EmptyHeadlessBridgePayload(),
            as: ParaKycStatusResult.self
        )
    }

    /// Creates a reusable KYC verification session token for Sumsub.
    public func createKycSession() async throws -> ParaKycSessionResult {
        try await invokeHeadlessBridge(
            method: "createKycSession",
            payload: EmptyHeadlessBridgePayload(),
            as: ParaKycSessionResult.self
        )
    }

    /// Creates a short-lived link to the provider's hosted verification page, continuing the same verification as
    /// `createKycSession`. Open it in the browser instead of embedding the provider's SDK. The URL is a bearer
    /// credential for the user's verification: show it only to the user, and never log it.
    public func createKycLink() async throws -> ParaKycLinkResult {
        try await invokeHeadlessBridge(
            method: "createKycLink",
            payload: EmptyHeadlessBridgePayload(),
            as: ParaKycLinkResult.self
        )
    }

    /// Shares the user's approved verification with a ramp. Sharing now happens on Para's page, so a call from an app
    /// throws `ParaError.bridgeError` or resolves `.failed`. Open the ramp's hosted checkout either way, where the ramp
    /// runs its own identity check.
    @available(*, deprecated, message: "Sharing a verified ID now happens on Para's page. The ramp's own identity check still works.")
    public func shareKyc(_ params: ParaShareKycParams) async throws -> ParaShareKycResult {
        try await invokeHeadlessBridge(
            method: "shareKyc",
            payload: params,
            as: ParaShareKycResult.self
        )
    }

    /// Withdraws the user's consent for one ramp ("Stop sharing"): Para shares nothing more with it, and the ramp runs
    /// its own identity check at checkout.
    public func withdrawKycShare(provider: ParaKycShareProvider) async throws -> ParaKycShareWithdrawalResult {
        try await invokeHeadlessBridge(
            method: "withdrawKycShare",
            payload: KycShareProviderPayload(provider: provider),
            as: ParaKycShareWithdrawalResult.self
        )
    }

    /// Lists the ramps holding the user's verification, so the app can show what was shared and offer
    /// `withdrawKycShare(provider:)`. Answered whether or not reusable KYC is available to the app.
    public func listKycShares() async throws -> ParaKycSharesResult {
        try await invokeHeadlessBridge(
            method: "listKycShares",
            payload: EmptyHeadlessBridgePayload(),
            as: ParaKycSharesResult.self
        )
    }

    private func invokeHeadlessBridge<P: Encodable, R: Decodable>(
        method: String,
        payload: P,
        as type: R.Type
    ) async throws -> R {
        try await ensureWebViewReady()
        let result = try await postMessage(method: method, payload: payload)
        return try decodeOnRampDecodable(result, as: type, method: method)
    }
}
