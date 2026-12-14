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

    /// Shares the user's approved verification with a ramp so it skips its own identity check, recording the user's
    /// consent. Show `ParaManager.getKycShareConsentText(provider:)` (with a link to
    /// `getKycShareConsentDetailsUrl(provider:)`) first and pass `consentVersion: ParaManager.kycShareConsentVersion`;
    /// without it the consent is recorded as unattested. Resolves `.failed` instead of throwing when the ramp doesn't
    /// take it, and `.emailRequired` when the ramp needs an email the account doesn't have: share again with `email`.
    public func shareKyc(_ params: ParaShareKycParams) async throws -> ParaShareKycResult {
        try await invokeHeadlessBridge(
            method: "shareKyc",
            payload: params,
            as: ParaShareKycResult.self
        )
    }

    /// Withdraws the user's consent for one ramp ("Stop sharing"): Para shares nothing more with it, and the ramp runs
    /// its own identity check at checkout. To share again, show the consent wording and call `shareKyc`.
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

    /// The hosted page that spells out what's shared under the consent wording: what Sumsub sends the ramp (and Meld,
    /// for a ramp reached through it), how to withdraw, and the privacy policy. Link it next to
    /// `ParaManager.getKycShareConsentText(provider:)`. Needs no signed-in user.
    ///
    /// - Throws: `ParaError.error` for a ramp that takes no shared verification, such as MoonPay.
    public func getKycShareConsentDetailsUrl(provider: ParaKycShareProvider) throws -> URL {
        try Self.kycShareConsentDetailsUrl(provider: provider, environment: environment)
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

// MARK: - Reusable KYC Consent Wording

public extension ParaManager {
    /// The consent wording version `getKycShareConsentText(provider:)` returns, to pass as `shareKyc`'s
    /// `consentVersion`.
    nonisolated static let kycShareConsentVersion = "kyc-share-v1"

    /// The consent wording of `kycShareConsentVersion` for one ramp, to show verbatim before calling `shareKyc` with
    /// that version. Names the ramp, and Meld too for a ramp reached through Meld. Para's server stores this exact text
    /// for the version, so it never changes: new wording ships under a new version. Show it with a link to
    /// `getKycShareConsentDetailsUrl(provider:)`.
    nonisolated static func getKycShareConsentText(provider: ParaKycShareProvider) -> String {
        // Mirrors getKycShareConsentText in js-monorepo's user-management-client reusableKyc.ts, which matches the
        // server's rendering (user-management services/reusableKyc/shareConsent.ts).
        let rampName = switch provider {
        case .banxa: "Banxa"
        case .transak: "Transak"
        case .moonpay: "MoonPay"
        case .unknown: "This on-ramp provider"
        }
        let recipients = isMeldRoutedKycShareProvider(provider) ? "\(rampName) and Meld" : rampName
        return "I agree that Para may share my ID and face scan with \(recipients) so I can skip verifying again. Withdraw anytime."
    }

    /// `getKycShareConsentDetailsUrl(provider:)` for an explicit environment.
    ///
    /// - Throws: `ParaError.error` for a ramp that takes no shared verification, such as MoonPay.
    nonisolated static func kycShareConsentDetailsUrl(
        provider: ParaKycShareProvider,
        environment: ParaEnvironment
    ) throws -> URL {
        // Mirrors ParaCore.getKycShareConsentDetailsUrl: only Banxa and Transak have a page.
        guard isShareableKycProvider(provider) else {
            throw ParaError.error("\(provider.rawValue) takes no shared verification")
        }
        guard var components = URLComponents(string: environment.portalBaseUrl) else {
            throw ParaError.error("Invalid portal URL")
        }
        components.path = "/kyc/consent/\(kycShareConsentVersion)"
        components.queryItems = [URLQueryItem(name: "provider", value: provider.rawValue)]
        guard let url = components.url else {
            throw ParaError.error("Invalid portal URL")
        }
        return url
    }

    /// Ramps a verification can be shared with (`KYC_SHARE_PROVIDERS` in core). MoonPay is left out for now.
    private nonisolated static func isShareableKycProvider(_ provider: ParaKycShareProvider) -> Bool {
        provider == .banxa || provider == .transak
    }

    /// Ramps Para reaches through Meld (`MELD_SERVICE_PROVIDERS` in `@getpara/shared`).
    private nonisolated static func isMeldRoutedKycShareProvider(_ provider: ParaKycShareProvider) -> Bool {
        provider == .banxa || provider == .transak
    }
}
