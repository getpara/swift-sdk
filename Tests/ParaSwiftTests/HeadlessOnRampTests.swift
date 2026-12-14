@testable import ParaSwift
import XCTest

final class HeadlessOnRampTests: XCTestCase {
    // MARK: - Model Codable & Large Integer Serialization

    func testHeadlessAndKycModelsRoundTripAndEncodeLargeOrderIntegers() throws {
        let quoteJSON = Data(#"""
        {
          "quote": {
            "provider": "BANXA",
            "paymentMethod": "APPLE_PAY",
            "sourceAmount": 103.5,
            "sourceCurrency": "USD",
            "destinationAmount": 99.25,
            "exchangeRate": 1.0428,
            "fees": {
              "network": 1.25,
              "transaction": 2.0,
              "partner": 0.25,
              "total": 3.5
            }
          }
        }
        """#.utf8)
        let quoteResult = try JSONDecoder().decode(ParaHeadlessOnRampQuoteResult.self, from: quoteJSON)
        XCTAssertEqual(quoteResult.quote.provider, .banxa)
        XCTAssertEqual(quoteResult.quote.paymentMethod, .applePay)
        XCTAssertEqual(quoteResult.quote.fees.total, 3.5)

        let reqJSON = Data(#"""
        {
          "eligible": false,
          "missingSteps": ["VERIFICATION", "AGREEMENT", "FUTURE_STEP"],
          "agreements": [
            {
              "code": "BANXA_TOS",
              "type": "TERMS_OF_SERVICE",
              "url": "https://banxa.com/terms",
              "issuer": "Banxa"
            }
          ]
        }
        """#.utf8)
        let req = try JSONDecoder().decode(ParaHeadlessOnRampRequirementsResult.self, from: reqJSON)
        XCTAssertFalse(req.eligible)
        XCTAssertEqual(req.missingSteps, [.verification, .agreement, .unknown("FUTURE_STEP")])
        XCTAssertEqual(req.agreements.first?.issuer, "Banxa")

        let orderJSON = Data(#"""
        {
          "purchaseId": "pur-headless-1",
          "order": {
            "id": "meld-ord-1",
            "paymentMethodType": "APPLE_PAY",
            "createdTimestampMs": 9007199254740993,
            "paymentMethodResponseDetails": {
              "sessionToken": "tok-session-123"
            }
          }
        }
        """#.utf8)
        let orderResult = try JSONDecoder().decode(ParaHeadlessOnRampOrderResult.self, from: orderJSON)
        XCTAssertEqual(orderResult.purchaseId, "pur-headless-1")
        XCTAssertEqual(orderResult.orderId, "meld-ord-1")
        XCTAssertEqual(orderResult.paymentMethodType, "APPLE_PAY")
        XCTAssertEqual(orderResult.providerSessionToken, "tok-session-123")

        // Uses UnvalidatedBridgeJSONValue so Meld order fields with >2^53 integers encode without throwing.
        let encodedOrderData = try orderResult.encodedOrderData()
        let encodedOrderDict = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedOrderData) as? [String: Any])
        XCTAssertEqual(encodedOrderDict["id"] as? String, "meld-ord-1")
        XCTAssertEqual(encodedOrderDict["createdTimestampMs"] as? Int64, 9_007_199_254_740_993)

        let roundTrippedOrderData = try JSONEncoder().encode(orderResult)
        let decodedOrder = try JSONDecoder().decode(ParaHeadlessOnRampOrderResult.self, from: roundTrippedOrderData)
        XCTAssertEqual(decodedOrder.orderId, "meld-ord-1")

        let kycStatusJSON = Data(#"""
        {
          "status": "approved",
          "canRetry": false,
          "levelName": "basic-kyc-level",
          "reviewedAt": "2026-11-24T00:00:00Z",
          "sharedProviders": ["BANXA", "TRANSAK"]
        }
        """#.utf8)
        let kycStatus = try JSONDecoder().decode(ParaKycStatusResult.self, from: kycStatusJSON)
        XCTAssertEqual(kycStatus.status, .approved)
        XCTAssertEqual(kycStatus.sharedProviders, [.banxa, .transak])

        let kycSessionJSON = Data(#"{"provider":"SUMSUB","accessToken":"sbx-tok"}"#.utf8)
        let kycSession = try JSONDecoder().decode(ParaKycSessionResult.self, from: kycSessionJSON)
        XCTAssertEqual(kycSession.provider, .sumsub)
        XCTAssertEqual(kycSession.accessToken, "sbx-tok")

        let shareResultJSON = Data(#"{"provider":"BANXA","status":"shared"}"#.utf8)
        let shareResult = try JSONDecoder().decode(ParaShareKycResult.self, from: shareResultJSON)
        XCTAssertEqual(shareResult.provider, .banxa)
        XCTAssertEqual(shareResult.status, .shared)
    }

    // MARK: - ParaManager+HeadlessOnRamp Bridge Calls

    @MainActor
    func testParaManagerHeadlessOnRampAndKycBridgeCalls() async throws {
        let manager = MockHeadlessBridgeParaManager()

        manager.stub("getHeadlessOnRampQuote") { _ in
            [
                "quote": [
                    "provider": "BANXA",
                    "paymentMethod": "CARD",
                    "sourceAmount": 102.0,
                    "sourceCurrency": "USD",
                    "destinationAmount": 98.5,
                    "exchangeRate": 1.0355,
                    "fees": [
                        "network": 1.0,
                        "transaction": 1.5,
                        "partner": 0.0,
                        "total": 2.5,
                    ],
                ],
            ]
        }
        let quoteResult = try await manager.getHeadlessOnRampQuote(
            ParaHeadlessOnRampQuoteParams(
                provider: .banxa,
                paymentMethod: .card,
                assetImplementationId: "impl-usdc",
                fiatAmount: "100.00"
            )
        )
        XCTAssertEqual(quoteResult.quote.provider, .banxa)
        XCTAssertEqual(quoteResult.quote.paymentMethod, .card)
        XCTAssertEqual(manager.recordedPayload(for: "getHeadlessOnRampQuote")?["fiat"] as? String, "USD")
        XCTAssertEqual(manager.recordedPayload(for: "getHeadlessOnRampQuote")?["fiatAmount"] as? String, "100.00")

        manager.stub("getHeadlessOnRampRequirements") { _ in
            [
                "eligible": true,
                "missingSteps": ["AGREEMENT"],
                "agreements": [
                    ["code": "A1", "type": "TERMS", "url": "https://example.com/a1"],
                ],
            ]
        }
        let requirements = try await manager.getHeadlessOnRampRequirements(
            ParaHeadlessOnRampRequirementsParams(
                provider: .banxa,
                paymentMethod: .card,
                assetImplementationId: "impl-usdc",
                fiatAmount: "100.00",
                walletId: "w-1"
            )
        )
        XCTAssertTrue(requirements.eligible)
        XCTAssertEqual(requirements.missingSteps, [.agreement])
        XCTAssertEqual(manager.recordedPayload(for: "getHeadlessOnRampRequirements")?["walletId"] as? String, "w-1")

        manager.stub("acceptHeadlessOnRampAgreements") { _ in
            ["acceptedCodes": ["A1"]]
        }
        let accepted = try await manager.acceptHeadlessOnRampAgreements(
            ParaHeadlessOnRampAgreementsParams(provider: .banxa, paymentMethod: .card, codes: ["A1"])
        )
        XCTAssertEqual(accepted.acceptedCodes, ["A1"])
        XCTAssertEqual(manager.recordedPayload(for: "acceptHeadlessOnRampAgreements")?["codes"] as? [String], ["A1"])

        manager.stub("createHeadlessOnRampOrder") { _ in
            [
                "purchaseId": "pur-1",
                "order": [
                    "id": "ord-1",
                    "paymentMethodType": "CARD",
                    "paymentMethodResponseDetails": ["sessionToken": "st-1"],
                ],
            ]
        }
        let order = try await manager.createHeadlessOnRampOrder(
            ParaHeadlessOnRampOrderParams(
                provider: .banxa,
                paymentMethod: .card,
                assetImplementationId: "impl-usdc",
                fiatAmount: "100.00",
                walletId: "w-1",
                idempotencyKey: "idem-1"
            )
        )
        XCTAssertEqual(order.purchaseId, "pur-1")
        XCTAssertEqual(order.providerSessionToken, "st-1")
        XCTAssertEqual(manager.recordedPayload(for: "createHeadlessOnRampOrder")?["idempotencyKey"] as? String, "idem-1")

        manager.stub("getKycStatus") { _ in
            ["status": "in_progress", "canRetry": true, "sharedProviders": ["MOONPAY"]]
        }
        let status = try await manager.getKycStatus()
        XCTAssertEqual(status.status, .inProgress)
        XCTAssertTrue(status.canRetry)
        XCTAssertEqual(status.sharedProviders, [.moonpay])

        manager.stub("createKycSession") { _ in
            ["provider": "SUMSUB", "accessToken": "sumsub-token"]
        }
        let session = try await manager.createKycSession()
        XCTAssertEqual(session.provider, .sumsub)
        XCTAssertEqual(session.accessToken, "sumsub-token")

        manager.stub("shareKyc") { _ in
            ["provider": "TRANSAK", "status": "shared"]
        }
        let shared = try await manager.shareKyc(ParaShareKycParams(provider: .transak))
        XCTAssertEqual(shared.provider, .transak)
        XCTAssertEqual(shared.status, .shared)
        XCTAssertEqual(manager.recordedPayload(for: "shareKyc")?["provider"] as? String, "TRANSAK")
    }

    // MARK: - ParaHeadlessOnRampCheckout State Machine

    @MainActor
    func testCheckoutHappyPathAndCancelResetIdempotencyKey() async throws {
        let client = MockHeadlessOnRampClient()
        let orderStatuses: [ParaOnRampPurchaseStatus] = [.initiated, .finished]
        var pollIndex = 0
        var unmountCount = 0

        client.onGetOrder = { _, _ in
            let next = orderStatuses[min(pollIndex, orderStatuses.count - 1)]
            pollIndex += 1
            return ParaOnRampOrder(id: "pur-1", userId: "u-1", status: next)
        }

        let checkout = ParaHeadlessOnRampCheckout(
            client: client,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "100.00",
            provider: .banxa,
            paymentMethod: .card,
            unmountPayment: { unmountCount += 1 },
            pollIntervalNanoseconds: 5_000_000
        )

        XCTAssertEqual(checkout.step, .idle)
        XCTAssertEqual(checkout.environment, .sandbox)

        await checkout.start()
        XCTAssertEqual(checkout.step, .review)
        XCTAssertEqual(checkout.agreements.map(\.code), ["TOS_1"])
        XCTAssertNotNil(checkout.quote)

        await checkout.confirm()
        XCTAssertEqual(checkout.step, .payment)
        XCTAssertEqual(checkout.providerSessionToken, "tok-1")
        let firstKey = client.createOrderKeys.first
        XCTAssertNotNil(firstKey)
        XCTAssertEqual(client.acceptedAgreementCalls, 1)

        // Cancelling before submission unmounts widget and generates a fresh key next confirm.
        checkout.onPaymentCancelled()
        XCTAssertEqual(checkout.step, .review)
        XCTAssertGreaterThan(unmountCount, 1)

        await checkout.confirm()
        XCTAssertEqual(checkout.step, .payment)
        XCTAssertEqual(client.createOrderKeys.count, 2)
        XCTAssertNotEqual(client.createOrderKeys[1], firstKey)
        XCTAssertEqual(client.acceptedAgreementCalls, 2)

        checkout.onPaymentSubmitted()
        XCTAssertEqual(checkout.step, .processing)

        try await waitUntil { checkout.step == .success }
        XCTAssertEqual(pollIndex, 2)
    }

    @MainActor
    func testCheckoutHandlesRequirementsAmountRangeAgreementsAndRepeatableOrderKey() async {
        let client = MockHeadlessOnRampClient()
        client.requirementsResult = ParaHeadlessOnRampRequirementsResult(
            eligible: false,
            missingSteps: [.verification],
            agreements: []
        )

        let checkout = ParaHeadlessOnRampCheckout(
            client: client,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "3.00",
            provider: .banxa,
            paymentMethod: .applePay,
            pollIntervalNanoseconds: 5_000_000
        )

        await checkout.start()
        XCTAssertEqual(checkout.step, .verificationRequired)

        // Amount out of range via nested Axios details.data formats USD minimum.
        client.requirementsResult = ParaHeadlessOnRampRequirementsResult(eligible: true, missingSteps: [], agreements: [])
        client.quoteError = ParaBridgeErrorPayload(
            message: "Amount out of range",
            code: "ONRAMP_AMOUNT_OUT_OF_RANGE",
            status: 422,
            details: .object(["data": .object(["minAmount": .integer(5), "maxAmount": .integer(500)])])
        )
        await checkout.start()
        XCTAssertEqual(checkout.step, .failure)
        XCTAssertEqual(checkout.error, "Minimum amount is $5")
        XCTAssertTrue(checkout.canRetry)

        // Agreement invalidation during confirm automatically restarts.
        client.quoteError = nil
        checkout.amountUsd = "50.00"
        await checkout.start()
        XCTAssertEqual(checkout.step, .review)

        var firstConfirm = true
        client.onCreateOrder = { _ in
            if firstConfirm {
                firstConfirm = false
                throw ParaError.bridgeError("Agreement stale (code: ONRAMP_AGREEMENT_REQUIRED, status: 409)")
            }
            return ParaHeadlessOnRampOrderResult(
                purchaseId: "pur-ok",
                order: ["id": .string("ord-ok"), "paymentMethodResponseDetails": .object(["sessionToken": .string("tok-ok")])]
            )
        }
        await checkout.confirm()
        XCTAssertEqual(checkout.step, .review)

        // Transient 500 error preserves the same idempotencyKey across retry().
        var failOnce = true
        client.onCreateOrder = { _ in
            if failOnce {
                failOnce = false
                throw ParaError.bridgeError("Server down (code: INTERNAL_ERROR, status: 500)")
            }
            return ParaHeadlessOnRampOrderResult(
                purchaseId: "pur-retry",
                order: ["id": .string("ord-retry")]
            )
        }
        await checkout.confirm()
        XCTAssertEqual(checkout.step, .failure)
        XCTAssertTrue(checkout.canRetry)
        XCTAssertEqual(checkout.error, "Could not start the purchase.")

        await checkout.retry()
        XCTAssertEqual(checkout.step, .payment)
        XCTAssertEqual(client.createOrderKeys.count, 3)
        XCTAssertEqual(client.createOrderKeys[1], client.createOrderKeys[2])
    }

    @MainActor
    func testCheckoutHandlesClosedOrderPaymentErrorsAndPollingOutcomes() async throws {
        let client = MockHeadlessOnRampClient()
        var orderStatus: ParaOnRampPurchaseStatus = .cancelled
        client.onGetOrder = { _, _ in
            ParaOnRampOrder(id: "pur-closed", userId: "u-1", status: orderStatus)
        }

        let checkout = ParaHeadlessOnRampCheckout(
            client: client,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "50.00",
            provider: .transak,
            paymentMethod: .card,
            pollIntervalNanoseconds: 5_000_000
        )

        await checkout.start()
        client.onCreateOrder = { _ in
            throw ParaBridgeErrorPayload(
                message: "Order already closed",
                code: "ONRAMP_ORDER_CLOSED",
                status: 409,
                details: .object(["purchaseId": .string("pur-closed")])
            )
        }
        await checkout.confirm()
        XCTAssertEqual(checkout.step, .failure)
        XCTAssertEqual(checkout.error, ParaHeadlessOnRampCheckout.orderCancelledMessage)
        XCTAssertTrue(checkout.canRetry)

        // Recoverable load failure remounts existing order on retry; attemptMayExist enters polling.
        client.onCreateOrder = nil
        orderStatus = .initiated
        await checkout.start()
        await checkout.confirm()
        XCTAssertEqual(checkout.step, .payment)

        checkout.onPaymentError(
            code: "PROVIDER_LOAD_FAILED",
            options: ParaHeadlessOnRampPaymentErrorOptions(attemptMayExist: false, loadFailed: true, recoverable: true)
        )
        XCTAssertEqual(checkout.step, .failure)
        XCTAssertEqual(checkout.error, ParaHeadlessOnRampCheckout.loadFailedMessage)
        XCTAssertTrue(checkout.canRetry)

        await checkout.retry()
        XCTAssertEqual(checkout.step, .payment)

        checkout.onPaymentError(
            code: "PAYMENT_METHOD_UNAVAILABLE",
            options: ParaHeadlessOnRampPaymentErrorOptions(attemptMayExist: false, loadFailed: false, recoverable: false)
        )
        XCTAssertEqual(checkout.step, .failure)
        XCTAssertEqual(checkout.error, ParaHeadlessOnRampCheckout.methodUnavailableMessage)
        XCTAssertFalse(checkout.canRetry)

        // Fatal 401 poll failure ends polling with canRetry = false.
        orderStatus = .initiated
        client.environment = .prod
        let prodCheckout = ParaHeadlessOnRampCheckout(
            client: client,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "50.00",
            provider: .banxa,
            paymentMethod: .card,
            pollIntervalNanoseconds: 5_000_000
        )
        XCTAssertEqual(prodCheckout.environment, .production)

        await prodCheckout.start()
        await prodCheckout.confirm()

        client.onGetOrder = { _, _ in
            throw ParaError.bridgeError("Unauthorized (code: UNAUTHORIZED, status: 401)")
        }
        prodCheckout.onPaymentSubmitted()
        try await waitUntil { prodCheckout.step == .failure }
        XCTAssertFalse(prodCheckout.canRetry)
    }

    @MainActor
    func testCheckoutConsumesStructuredErrorsFromRealParaWebViewAndIgnoresLateAndCancelledCallbacks() async throws {
        // Real ParaWebView -> ParaManager -> ParaHeadlessOnRampCheckout structured error consumption
        let manager = CallbackDrivenParaManager()
        manager.stub("getHeadlessOnRampQuote") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "getHeadlessOnRampQuote",
                "requestId": reqId,
                "error": [
                    "message": "Below minimum",
                    "code": "ONRAMP_AMOUNT_OUT_OF_RANGE",
                    "status": 400,
                    "details": ["data": ["minAmount": 15]],
                ],
            ])
        }

        let e2eCheckout = ParaHeadlessOnRampCheckout(
            client: manager,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "5.00",
            provider: .banxa,
            paymentMethod: .card,
            pollIntervalNanoseconds: 5_000_000
        )
        await e2eCheckout.start()
        XCTAssertEqual(e2eCheckout.step, .failure)
        XCTAssertEqual(e2eCheckout.error, "Minimum amount is $15")

        // Late onPaymentError and failPayment after onPaymentSubmitted is already tracking are ignored
        var unmountCount = 0
        let trackingClient = MockHeadlessOnRampClient()
        trackingClient.requirementsResult = ParaHeadlessOnRampRequirementsResult(
            eligible: true,
            missingSteps: [],
            agreements: []
        )
        trackingClient.onGetOrder = { id, _ in ParaOnRampOrder(id: id, userId: "u-1", status: .initiated) }
        let trackingCheckout = ParaHeadlessOnRampCheckout(
            client: trackingClient,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "50.00",
            provider: .banxa,
            paymentMethod: .card,
            unmountPayment: { unmountCount += 1 },
            pollIntervalNanoseconds: 5_000_000_000
        )
        await trackingCheckout.start()
        await trackingCheckout.confirm()
        trackingCheckout.onPaymentSubmitted()
        let unmountsAfterSubmit = unmountCount
        XCTAssertEqual(trackingCheckout.step, .processing)

        trackingCheckout.onPaymentError(code: "PAYMENT_REJECTED")
        trackingCheckout.failPayment("Late mount error")
        XCTAssertEqual(trackingCheckout.step, .processing)
        XCTAssertNil(trackingCheckout.error)
        XCTAssertEqual(unmountCount, unmountsAfterSubmit)

        // cancel() invalidates in-flight confirm/start mutations while allowing a fresh start()
        trackingCheckout.cancel()
        await trackingCheckout.start()
        XCTAssertEqual(trackingCheckout.step, .processing)

        // Requirements-not-met & closed-order structured details through real ParaWebView/ParaManager
        let e2eClosedManager = CallbackDrivenParaManager()
        e2eClosedManager.stub("getHeadlessOnRampQuote") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "getHeadlessOnRampQuote",
                "requestId": reqId,
                "responseData": [
                    "quote": [
                        "provider": "BANXA",
                        "paymentMethod": "CARD",
                        "sourceAmount": 50.0,
                        "sourceCurrency": "USD",
                        "destinationAmount": 49.0,
                        "exchangeRate": 1.0,
                        "fees": ["network": 0.5, "transaction": 0.5, "partner": 0.0, "total": 1.0],
                    ],
                ],
            ])
        }
        e2eClosedManager.stub("getHeadlessOnRampRequirements") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "getHeadlessOnRampRequirements",
                "requestId": reqId,
                "responseData": ["eligible": true, "missingSteps": [], "agreements": []],
            ])
        }
        e2eClosedManager.stub("createHeadlessOnRampOrder") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "createHeadlessOnRampOrder",
                "requestId": reqId,
                "error": [
                    "message": "Requirements missing",
                    "code": "ONRAMP_REQUIREMENTS_NOT_MET",
                    "status": 409,
                    "details": ["data": ["missingSteps": ["VERIFICATION"]]],
                ],
            ])
        }
        let kycCheckout = ParaHeadlessOnRampCheckout(
            client: e2eClosedManager,
            walletId: "w-1",
            assetImplementationId: "impl-usdc",
            amountUsd: "50.00",
            provider: .banxa,
            paymentMethod: .card
        )
        await kycCheckout.start()
        XCTAssertEqual(kycCheckout.step, .review)
        await kycCheckout.confirm()
        XCTAssertEqual(kycCheckout.step, .verificationRequired)

        e2eClosedManager.stub("createHeadlessOnRampOrder") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "createHeadlessOnRampOrder",
                "requestId": reqId,
                "error": [
                    "message": "Order closed",
                    "code": "ONRAMP_ORDER_CLOSED",
                    "status": 409,
                    "details": ["data": ["purchaseId": "pur-e2e-closed"]],
                ],
            ])
        }
        e2eClosedManager.stub("getOnRampOrder") { _, webView, reqId in
            webView.handleCallback(response: [
                "method": "getOnRampOrder",
                "requestId": reqId,
                "responseData": ["id": "pur-e2e-closed", "userId": "u-1", "status": "FINISHED"],
            ])
        }
        await kycCheckout.start()
        await kycCheckout.confirm()
        XCTAssertEqual(kycCheckout.step, .success)
    }

    // MARK: - Reusable KYC: consent, hosted link and Stop sharing

    func testShareKycParamsOmitNilConsentFieldsAndEncodeBridgeKeys() throws {
        // A 2.12.0 caller sends only the provider, so the server records the share as unattested.
        let legacy = try encodedObject(ParaShareKycParams(provider: .banxa))
        XCTAssertEqual(legacy.keys.sorted(), ["provider"])
        XCTAssertEqual(legacy["provider"] as? String, "BANXA")

        // Keys match core's `shareKyc` params (js-monorepo packages/core-sdk/src/types/coreApi.ts shareKyc).
        let attested = try encodedObject(ParaShareKycParams(
            provider: .transak,
            consentVersion: ParaManager.kycShareConsentVersion,
            consentSurface: .partnerUI,
            email: "user@example.com"
        ))
        XCTAssertEqual(attested.keys.sorted(), ["consentSurface", "consentVersion", "email", "provider"])
        XCTAssertEqual(attested["provider"] as? String, "TRANSAK")
        XCTAssertEqual(attested["consentVersion"] as? String, "kyc-share-v1")
        XCTAssertEqual(attested["consentSurface"] as? String, "PARTNER_UI")
        XCTAssertEqual(attested["email"] as? String, "user@example.com")

        let modal = try encodedObject(ParaShareKycParams(
            provider: .banxa,
            consentVersion: "kyc-share-v1",
            consentSurface: .paraModal
        ))
        XCTAssertEqual(modal.keys.sorted(), ["consentSurface", "consentVersion", "provider"])
        XCTAssertEqual(modal["consentSurface"] as? String, "PARA_MODAL")

        let versionOnly = try encodedObject(ParaShareKycParams(provider: .banxa, consentVersion: "kyc-share-v1"))
        XCTAssertEqual(versionOnly.keys.sorted(), ["consentVersion", "provider"])
    }

    func testShareKycDecodesEmailRequiredAndKycShareModels() throws {
        let emailRequired = try JSONDecoder().decode(
            ParaShareKycResult.self,
            from: Data(#"{"provider":"BANXA","status":"email_required"}"#.utf8)
        )
        XCTAssertEqual(emailRequired.status, .emailRequired)
        XCTAssertEqual(ParaKycShareStatus.emailRequired.rawValue, "email_required")
        XCTAssertTrue(ParaKycShareStatus.allCases.contains(.emailRequired))
        XCTAssertEqual(ParaKycShareStatus(rawValue: "future_status"), .unknown("future_status"))

        let link = try JSONDecoder().decode(
            ParaKycLinkResult.self,
            from: Data(#"{"provider":"SUMSUB","url":"https://in.sumsub.com/websdk/p/abc","expiresAt":"2026-12-14T12:00:00.000Z"}"#.utf8)
        )
        XCTAssertEqual(link.provider, .sumsub)
        XCTAssertEqual(link.url, "https://in.sumsub.com/websdk/p/abc")
        XCTAssertEqual(link.expiresAt, "2026-12-14T12:00:00.000Z")

        let withdrawal = try JSONDecoder().decode(
            ParaKycShareWithdrawalResult.self,
            from: Data(#"{"provider":"TRANSAK","status":"withdrawn"}"#.utf8)
        )
        XCTAssertEqual(withdrawal.provider, .transak)
        XCTAssertEqual(withdrawal.status, .withdrawn)

        let shares = try JSONDecoder().decode(
            ParaKycSharesResult.self,
            from: Data(#"{"sharedProviders":["BANXA","MOONPAY"]}"#.utf8)
        )
        XCTAssertEqual(shares.sharedProviders, [.banxa, .moonpay])
    }

    func testKycShareConsentVersionAndTextMatchCore() {
        // js-monorepo packages/user-management-client/src/reusableKyc.ts:
        //   export const KYC_SHARE_CONSENT_VERSION = 'kyc-share-v1';
        //   const KYC_SHARE_RAMP_NAMES = { BANXA: 'Banxa', TRANSAK: 'Transak', MOONPAY: 'MoonPay' };
        //   const rampName = KYC_SHARE_RAMP_NAMES[provider] ?? 'This on-ramp provider';
        //   const recipients = isMeldRoutedProvider(provider) ? `${rampName} and Meld` : rampName;
        //   return `I agree that Para may share my ID and face scan with ${recipients} so I can skip verifying again. Withdraw anytime.`;
        // isMeldRoutedProvider is true for TRANSAK and BANXA only (@getpara/shared MELD_SERVICE_PROVIDERS).
        // user-management stores this exact text for the version (services/reusableKyc/shareConsent.ts), so never edit it.
        XCTAssertEqual(ParaManager.kycShareConsentVersion, "kyc-share-v1")
        XCTAssertEqual(
            ParaManager.getKycShareConsentText(provider: .banxa),
            "I agree that Para may share my ID and face scan with Banxa and Meld so I can skip verifying again. Withdraw anytime."
        )
        XCTAssertEqual(
            ParaManager.getKycShareConsentText(provider: .transak),
            "I agree that Para may share my ID and face scan with Transak and Meld so I can skip verifying again. Withdraw anytime."
        )
        // Core renders MoonPay too (it doesn't throw); only the details page refuses it.
        XCTAssertEqual(
            ParaManager.getKycShareConsentText(provider: .moonpay),
            "I agree that Para may share my ID and face scan with MoonPay so I can skip verifying again. Withdraw anytime."
        )
        XCTAssertEqual(
            ParaManager.getKycShareConsentText(provider: .unknown("NEWRAMP")),
            "I agree that Para may share my ID and face scan with This on-ramp provider so I can skip verifying again. Withdraw anytime."
        )
    }

    func testKycShareConsentDetailsUrlMatchesCoreAndRefusesUnshareableRamps() throws {
        // js-monorepo packages/core-sdk/src/ParaCore.ts getKycShareConsentDetailsUrl:
        //   if (!isKycShareProvider(provider)) throw new Error(`${provider} takes no shared verification`);
        //   return `${getPortalBaseURL(this.ctx)}/kyc/consent/${KYC_SHARE_CONSENT_VERSION}?${new URLSearchParams({ provider })}`;
        // getPortalBaseURL (packages/core-sdk/src/utils/url.ts): DEV http://localhost:3003, else https://app[.sandbox|.beta].getpara.com
        XCTAssertEqual(
            try ParaManager.kycShareConsentDetailsUrl(provider: .banxa, environment: .sandbox).absoluteString,
            "https://app.sandbox.getpara.com/kyc/consent/kyc-share-v1?provider=BANXA"
        )
        XCTAssertEqual(
            try ParaManager.kycShareConsentDetailsUrl(provider: .transak, environment: .beta).absoluteString,
            "https://app.beta.getpara.com/kyc/consent/kyc-share-v1?provider=TRANSAK"
        )
        XCTAssertEqual(
            try ParaManager.kycShareConsentDetailsUrl(provider: .banxa, environment: .prod).absoluteString,
            "https://app.getpara.com/kyc/consent/kyc-share-v1?provider=BANXA"
        )
        XCTAssertEqual(
            try ParaManager.kycShareConsentDetailsUrl(
                provider: .transak,
                environment: .dev(relyingPartyId: "test", jsBridgeUrl: nil)
            ).absoluteString,
            "http://localhost:3003/kyc/consent/kyc-share-v1?provider=TRANSAK"
        )

        for provider in [ParaKycShareProvider.moonpay, .unknown("NEWRAMP")] {
            XCTAssertThrowsError(try ParaManager.kycShareConsentDetailsUrl(provider: provider, environment: .prod)) { error in
                XCTAssertEqual(
                    (error as? ParaError)?.errorDescription,
                    "\(provider.rawValue) takes no shared verification"
                )
            }
        }
    }

    @MainActor
    func testParaManagerKycConsentLinkWithdrawAndListBridgeCalls() async throws {
        let manager = MockHeadlessBridgeParaManager()

        XCTAssertEqual(
            try manager.getKycShareConsentDetailsUrl(provider: .banxa).absoluteString,
            "http://localhost:3003/kyc/consent/kyc-share-v1?provider=BANXA"
        )
        XCTAssertThrowsError(try manager.getKycShareConsentDetailsUrl(provider: .moonpay))

        manager.stub("shareKyc") { _ in ["provider": "BANXA", "status": "email_required"] }
        let needsEmail = try await manager.shareKyc(ParaShareKycParams(
            provider: .banxa,
            consentVersion: ParaManager.kycShareConsentVersion
        ))
        XCTAssertEqual(needsEmail.status, .emailRequired)
        XCTAssertEqual(manager.recordedPayload(for: "shareKyc")?["consentVersion"] as? String, "kyc-share-v1")
        XCTAssertNil(manager.recordedPayload(for: "shareKyc")?["email"])

        manager.stub("createKycLink") { _ in
            ["provider": "SUMSUB", "url": "https://in.sumsub.com/websdk/p/xyz", "expiresAt": "2026-12-14T12:00:00.000Z"]
        }
        let link = try await manager.createKycLink()
        XCTAssertEqual(link.url, "https://in.sumsub.com/websdk/p/xyz")
        XCTAssertEqual(link.expiresAt, "2026-12-14T12:00:00.000Z")
        XCTAssertEqual(manager.recordedPayload(for: "createKycLink")?.isEmpty, true)

        manager.stub("withdrawKycShare") { _ in ["provider": "BANXA", "status": "withdrawn"] }
        let withdrawal = try await manager.withdrawKycShare(provider: .banxa)
        XCTAssertEqual(withdrawal.provider, .banxa)
        XCTAssertEqual(withdrawal.status, .withdrawn)
        XCTAssertEqual(manager.recordedPayload(for: "withdrawKycShare")?.keys.sorted(), ["provider"])
        XCTAssertEqual(manager.recordedPayload(for: "withdrawKycShare")?["provider"] as? String, "BANXA")

        manager.stub("listKycShares") { _ in ["sharedProviders": ["TRANSAK"]] }
        let shares = try await manager.listKycShares()
        XCTAssertEqual(shares.sharedProviders, [.transak])
        XCTAssertEqual(manager.recordedPayload(for: "listKycShares")?.isEmpty, true)
    }

    @MainActor
    func testShareKycSurfacesServerErrorCodesThroughRealParaWebView() async throws {
        // js-monorepo packages/user-management-client/src/reusableKyc.ts KYC_ERROR_CODES
        XCTAssertEqual(ParaKycErrorCode.notEnabled, "REUSABLE_KYC_NOT_ENABLED")
        XCTAssertEqual(ParaKycErrorCode.unavailable, "SUMSUB_UNAVAILABLE")
        XCTAssertEqual(ParaKycErrorCode.providerFailed, "SUMSUB_REQUEST_FAILED")
        XCTAssertEqual(ParaKycErrorCode.providerNotEnabled, "ONRAMP_PROVIDER_NOT_ENABLED")
        XCTAssertEqual(ParaKycErrorCode.notApproved, "KYC_NOT_APPROVED")
        XCTAssertEqual(ParaKycErrorCode.shareEmailInvalid, "KYC_SHARE_EMAIL_INVALID")
        XCTAssertEqual(ParaKycErrorCode.consentVersionInvalid, "KYC_SHARE_CONSENT_VERSION_INVALID")

        let manager = CallbackDrivenParaManager()
        let cases: [(code: String, message: String)] = [
            (ParaKycErrorCode.consentVersionInvalid, "consentVersion is not a known consent wording"),
            (ParaKycErrorCode.shareEmailInvalid, "email must be a valid email address"),
        ]
        for (code, message) in cases {
            manager.stub("shareKyc") { _, webView, reqId in
                webView.handleCallback(response: [
                    "method": "shareKyc",
                    "requestId": reqId,
                    "error": ["message": message, "code": code, "status": 400],
                ])
            }
            do {
                _ = try await manager.shareKyc(ParaShareKycParams(provider: .banxa, consentVersion: "kyc-share-v0"))
                XCTFail("Expected shareKyc to throw \(code)")
            } catch let ParaError.bridgeError(formatted) {
                XCTAssertEqual(formatted, "\(message) (code: \(code), status: 400)")
                XCTAssertEqual(manager.consumeLastBridgeErrorPayload(matchingFormattedMessage: formatted)?.code, code)
            }
        }
    }

    private func encodedObject(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "Timed out waiting for checkout state transition")
    }
}

@MainActor
private final class CallbackDrivenParaManager: ParaManager {
    private var handlers: [String: (String, ParaWebView, String) -> Void] = [:]

    init() {
        super.init(
            environment: .dev(relyingPartyId: "test", jsBridgeUrl: URL(string: "about:blank")),
            apiKey: "test-api-key",
            appScheme: "myapp"
        )
        paraWebView.handleCallback(response: ["method": "Para#init"])
        paraWebView.javascriptEvaluator = { [weak self] script, completion in
            completion(nil, nil)
            self?.dispatchScript(script)
        }
    }

    func stub(_ method: String, handler: @escaping (String, ParaWebView, String) -> Void) {
        handlers[method] = handler
    }

    override func ensureWebViewReady() async throws {}

    private func dispatchScript(_ script: String) {
        guard let jsonStart = script.range(of: "{"),
              let jsonEnd = script.range(of: "}", options: .backwards),
              jsonStart.lowerBound <= jsonEnd.lowerBound,
              let data = String(script[jsonStart.lowerBound ... jsonEnd.lowerBound]).data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let methodName = payload["methodName"] as? String,
              let requestId = payload["requestId"] as? String
        else {
            return
        }
        let handler = handlers[methodName]
        Task { @MainActor [weak self] in
            guard let self else { return }
            handler?(methodName, self.paraWebView, requestId)
        }
    }
}

@MainActor
private final class MockHeadlessBridgeParaManager: ParaManager {
    private var handlers: [String: ([String: Any]) throws -> Any?] = [:]
    private var recordedPayloads: [String: [String: Any]] = [:]

    init() {
        super.init(
            environment: .dev(relyingPartyId: "test", jsBridgeUrl: URL(string: "about:blank")),
            apiKey: "test-api-key",
            appScheme: "myapp"
        )
        paraWebView.initializationError = ParaWebViewError.webViewNotReady
    }

    func stub(_ method: String, handler: @escaping ([String: Any]) throws -> Any?) {
        handlers[method] = handler
    }

    func recordedPayload(for method: String) -> [String: Any]? {
        recordedPayloads[method]
    }

    override func ensureWebViewReady() async throws {}

    override func postMessage(method: String, payload: Encodable, timeout _: TimeInterval?) async throws -> Any? {
        let data = try JSONEncoder().encode(payload)
        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        recordedPayloads[method] = dict
        guard let handler = handlers[method] else {
            throw ParaError.bridgeError("Unstubbed bridge method: \(method)")
        }
        return try handler(dict)
    }
}

@MainActor
private final class MockHeadlessOnRampClient: ParaHeadlessOnRampClient {
    var environment: ParaEnvironment = .sandbox
    var quoteError: Error?
    var requirementsResult = ParaHeadlessOnRampRequirementsResult(
        eligible: true,
        missingSteps: [],
        agreements: [
            ParaHeadlessOnRampAgreement(code: "TOS_1", type: "TERMS", url: "https://example.com/tos"),
        ]
    )
    var acceptedAgreementCalls = 0
    var createOrderKeys: [String] = []
    var onCreateOrder: ((ParaHeadlessOnRampOrderParams) throws -> ParaHeadlessOnRampOrderResult)?
    var onGetOrder: ((String, String?) throws -> ParaOnRampOrder)?

    func getHeadlessOnRampQuote(_ params: ParaHeadlessOnRampQuoteParams) async throws -> ParaHeadlessOnRampQuoteResult {
        if let quoteError {
            throw quoteError
        }
        return ParaHeadlessOnRampQuoteResult(
            quote: ParaHeadlessOnRampQuote(
                provider: params.provider,
                paymentMethod: params.paymentMethod,
                sourceAmount: 102.5,
                sourceCurrency: params.fiat,
                destinationAmount: 100.0,
                exchangeRate: 1.025,
                fees: ParaHeadlessOnRampQuoteFees(network: 1.0, transaction: 1.5, partner: 0.0, total: 2.5)
            )
        )
    }

    func getHeadlessOnRampRequirements(
        _: ParaHeadlessOnRampRequirementsParams
    ) async throws -> ParaHeadlessOnRampRequirementsResult {
        requirementsResult
    }

    func acceptHeadlessOnRampAgreements(
        _ params: ParaHeadlessOnRampAgreementsParams
    ) async throws -> ParaHeadlessOnRampAgreementsResult {
        acceptedAgreementCalls += 1
        return ParaHeadlessOnRampAgreementsResult(acceptedCodes: params.codes)
    }

    func createHeadlessOnRampOrder(
        _ params: ParaHeadlessOnRampOrderParams
    ) async throws -> ParaHeadlessOnRampOrderResult {
        createOrderKeys.append(params.idempotencyKey)
        if let onCreateOrder {
            return try onCreateOrder(params)
        }
        return ParaHeadlessOnRampOrderResult(
            purchaseId: "pur-\(createOrderKeys.count)",
            order: [
                "id": .string("ord-\(createOrderKeys.count)"),
                "paymentMethodResponseDetails": .object(["sessionToken": .string("tok-\(createOrderKeys.count)")]),
            ]
        )
    }

    func getOnRampOrder(
        walletId: String?,
        purchaseId: String,
        externalWalletAddress _: String?,
        walletType _: String?,
        address _: String?
    ) async throws -> ParaOnRampOrder {
        if let onGetOrder {
            return try onGetOrder(purchaseId, walletId)
        }
        return ParaOnRampOrder(id: purchaseId, userId: "u-1", status: .finished)
    }

    func getKycStatus() async throws -> ParaKycStatusResult {
        ParaKycStatusResult(status: .approved, canRetry: false)
    }

    func createKycSession() async throws -> ParaKycSessionResult {
        ParaKycSessionResult(provider: .sumsub, accessToken: "sumsub-tok")
    }

    func shareKyc(_ params: ParaShareKycParams) async throws -> ParaShareKycResult {
        ParaShareKycResult(provider: params.provider, status: .shared)
    }
}
