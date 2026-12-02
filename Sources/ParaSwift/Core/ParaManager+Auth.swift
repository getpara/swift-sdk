import AuthenticationServices
import os
import SwiftUI
import WebKit

// MARK: - Internal Authentication Helpers and Types

extension ParaManager {
    private struct SignUpOrLogInPayload: Encodable {
        let auth: AnyEncodable

        init(auth: Encodable) {
            self.auth = AnyEncodable(auth)
        }
    }

    private func createSignUpOrLogInPayload(from auth: Auth) -> SignUpOrLogInPayload {
        switch auth {
        case let .email(emailAddress):
            SignUpOrLogInPayload(auth: ["email": emailAddress])
        case let .phone(phoneNumber):
            SignUpOrLogInPayload(auth: ["phone": phoneNumber])
        }
    }

    /// Whether a stage-based sign-in result is parked on login 2FA (`stage: "mfa"`).
    nonisolated static func isTwoFactorPark(_ result: Any?) -> Bool {
        (result as? [String: Any])?["stage"] as? String == "mfa"
    }

    /// A legacy sign-in parked on login 2FA (`stage: "mfa"`) can't be finished from these flows: cancel it so core
    /// isn't left parked for the next sign-in, and throw ``ParaTwoFactorRequiredError``.
    func rejectIfTwoFactorRequired(_ result: Any?) async throws {
        guard Self.isTwoFactorPark(result) else { return }
        try? await cancelAuthV2Flow()
        throw ParaTwoFactorRequiredError(mfa: (result as? [String: Any])?["mfa"])
    }

    private func parseAuthStateFromResult(_ result: Any?) throws -> AuthState {
        guard let resultDict = result as? [String: Any] else {
            throw ParaError.bridgeError("Invalid result format from authentication call")
        }

        if resultDict["stage"] == nil, resultDict["verificationUrl"] != nil || resultDict["isCredentialSetup"] != nil {
            throw ParaError.error("This sign-in is running on Para auth v2, which the stage-based methods don't support. Use authenticateWithEmailOrPhone.")
        }

        guard let stageString = resultDict["stage"] as? String,
              let stage = AuthStage(rawValue: stageString),
              let userId = resultDict["userId"] as? String
        else {
            throw ParaError.bridgeError("Missing required fields in authentication response")
        }

        let passkeyUrl = resultDict["passkeyUrl"] as? String
        let passkeyId = resultDict["passkeyId"] as? String
        let passwordUrl = resultDict["passwordUrl"] as? String
        let passkeyKnownDeviceUrl = resultDict["passkeyKnownDeviceUrl"] as? String
        let displayName = resultDict["displayName"] as? String
        let pfpUrl = resultDict["pfpUrl"] as? String
        let username = resultDict["username"] as? String
        let loginUrl = resultDict["loginUrl"] as? String

        var nextStage: AuthStage? = nil
        if let nextStageString = resultDict["nextStage"] as? String {
            nextStage = AuthStage(rawValue: nextStageString)
        }

        let loginAuthMethods = resultDict["loginAuthMethods"] as? [String]
        let signupAuthMethods = resultDict["signupAuthMethods"] as? [String]

        // Extract biometric hints if available
        var biometricHints: [AuthState.BiometricHint]?
        if let hintsArray = resultDict["biometricHints"] as? [[String: Any]] {
            biometricHints = hintsArray.compactMap { hint in
                let aaguid = hint["aaguid"] as? String
                let userAgent = hint["userAgent"] as? String ?? hint["useragent"] as? String

                guard aaguid != nil || userAgent != nil else {
                    return nil
                }
                return AuthState.BiometricHint(aaguid: aaguid, userAgent: userAgent)
            }
        }

        // Extract email or phone directly
        var email: String? = nil
        var phone: String? = nil

        if let auth = resultDict["auth"] as? [String: Any] {
            email = auth["email"] as? String
            phone = auth["phone"] as? String
        }

        return AuthState(
            stage: stage,
            userId: userId,
            email: email,
            phone: phone,
            displayName: displayName,
            pfpUrl: pfpUrl,
            username: username,
            passkeyUrl: passkeyUrl,
            passkeyId: passkeyId,
            passkeyKnownDeviceUrl: passkeyKnownDeviceUrl,
            passwordUrl: passwordUrl,
            biometricHints: biometricHints,
            loginUrl: loginUrl,
            nextStage: nextStage,
            loginAuthMethods: loginAuthMethods,
            signupAuthMethods: signupAuthMethods
        )
    }
}

private extension AuthState {
    func hostedFlowCompleted() -> AuthState {
        AuthState(
            stage: .done,
            userId: userId,
            email: email,
            phone: phone,
            displayName: displayName,
            pfpUrl: pfpUrl,
            username: username,
            passkeyUrl: passkeyUrl,
            passkeyId: passkeyId,
            passkeyKnownDeviceUrl: passkeyKnownDeviceUrl,
            passwordUrl: passwordUrl,
            biometricHints: biometricHints,
            loginUrl: nil,
            nextStage: nil,
            loginAuthMethods: loginAuthMethods,
            signupAuthMethods: signupAuthMethods
        )
    }
}

// MARK: - Authentication Types and Methods

public extension ParaManager {
    private struct EmptyPayload: Encodable {}

    private struct WaitPayload: Encodable {
        let timeoutMs: Int?

        enum CodingKeys: String, CodingKey {
            case timeoutMs
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let timeoutMs {
                try container.encode(timeoutMs, forKey: .timeoutMs)
            }
        }
    }

    @discardableResult
    func waitForSignup(timeoutMs: Int? = nil) async throws -> Bool {
        try await ensureWebViewReady()

        let payload = WaitPayload(timeoutMs: timeoutMs)
        let result = try await postMessage(method: "waitForSignup", payload: payload)

        if let boolResult = result as? Bool {
            return boolResult
        }

        if let numberResult = result as? NSNumber {
            return numberResult.boolValue
        }

        return true
    }

    @discardableResult
    func waitForLogin(timeoutMs: Int? = nil) async throws -> [String: Any]? {
        try await ensureWebViewReady()

        let payload = WaitPayload(timeoutMs: timeoutMs)
        let result = try await postMessage(method: "waitForLogin", payload: payload)
        return result as? [String: Any]
    }

    func touchSession() async throws -> [String: Any]? {
        try await ensureWebViewReady()
        let result = try await postMessage(method: "touchSession", payload: EmptyPayload())
        return result as? [String: Any]
    }

    private struct GetLoginUrlArgs: Encodable {
        let authMethod: String
        let shorten: Bool?

        init(authMethod: String, shorten: Bool? = nil) {
            self.authMethod = authMethod
            self.shorten = shorten
        }

        private enum CodingKeys: String, CodingKey {
            case authMethod
            case shorten
        }
    }

    func getLoginUrl(authMethod: String = "BASIC_LOGIN", shorten: Bool? = nil) async throws -> String {
        try await ensureWebViewReady()
        let payload = GetLoginUrlArgs(authMethod: authMethod, shorten: shorten)
        let result = try await postMessage(method: "getLoginUrl", payload: payload)
        return try decodeResult(result, expectedType: String.self, method: "getLoginUrl")
    }

    /// Enum defining the possible methods for login when the stage is .login
    enum LoginMethod: String, CustomStringConvertible {
        case passkey
        case password
        case passkeyKnownDevice

        public var description: String {
            rawValue
        }
    }

    /// Enum defining the possible methods for signup when the stage is .signup
    enum SignupMethod: String, CustomStringConvertible {
        case passkey
        case password

        public var description: String {
            rawValue
        }
    }

    /// Signs up a new user or logs in an existing user
    /// - Parameter auth: Authentication information (email or phone)
    /// - Returns: AuthState object containing information about the next steps
    internal func signUpOrLogIn(auth: Auth) async throws -> AuthState {
        try await ensureWebViewReady()

        // Reset transmission keyshares flag when starting a new auth session
        // This ensures we'll load them fresh after authentication completes
        transmissionKeysharesLoaded = false

        let payload = createSignUpOrLogInPayload(from: auth)

        let result = try await postMessage(method: "signUpOrLogIn", payload: payload)
        try await rejectIfTwoFactorRequired(result)
        let authState = try parseAuthStateFromResult(result)

        if authState.stage == .verify || authState.stage == .login {
            sessionState = .active
        }

        return authState
    }

    /// Initiates the email/phone authentication flow (signup or login).
    /// Determines if the user exists and returns the appropriate next state.
    /// - Parameter auth: The authentication identifier (Email, Phone).
    /// - Returns: The `AuthState` indicating the next step (.verify for new users, .login for existing users).
    @MainActor
    func initiateAuthFlow(
        auth: Auth,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws -> AuthState {
        logger.debug("Initiating auth flow with: \(auth.debugDescription)")
        let authState = try await signUpOrLogIn(auth: auth)
        logger.debug("Auth flow initiated. Resulting stage: \(authState.stage.rawValue)")
        return try await completeHostedAuthIfNeeded(authState, webAuthenticationSession: overrideSession)
    }

    /// Finishes a `signUpOrLogIn` result that needs no app UI: an already-complete (`.done`) flow, or a hosted
    /// one-click flow when a web authentication session is available. Otherwise returns the state unchanged.
    @MainActor
    internal func completeHostedAuthIfNeeded(
        _ authState: AuthState,
        webAuthenticationSession overrideSession: WebAuthenticationSession?
    ) async throws -> AuthState {
        if authState.stage == .done {
            logger.debug("Auth flow returned .done stage (SLO/enclave user). Finalizing session.")
            await finalizeHostedAuthFlow(initialStage: .done)
            return authState
        }

        guard let loginUrl = authState.loginUrl else {
            return authState
        }

        // Prefer the explicitly provided session, then fall back to a stored default.
        guard let session = overrideSession ?? defaultWebAuthenticationSession else {
            logger.warning("Hosted auth URL returned but no WebAuthenticationSession configured. Returning state for host handling.")
            return authState
        }

        logger.debug("Hosted auth URL detected. Handling automatically via ParaManager.")

        do {
            _ = try await presentAuthUrl(
                loginUrl,
                context: "One Click Login",
                webAuthenticationSession: session
            )

            try await waitForHostedAuthCompletion(initialStage: authState.stage)
            await finalizeHostedAuthFlow(initialStage: authState.stage)

            return authState.hostedFlowCompleted()
        } catch {
            logger.error("Hosted auth flow failed: \(error.localizedDescription)")
            throw error
        }
    }

    /// Waits for the hosted authentication session to complete based on the initial stage.
    private func waitForHostedAuthCompletion(initialStage: AuthStage) async throws {
        switch initialStage {
        case .login:
            let result = try await waitForLogin()
            if result == nil {
                logger.debug("waitForLogin returned nil payload after hosted auth flow.")
            }
        case .signup, .verify:
            let completed = try await waitForSignup()
            if !completed {
                logger.warning("waitForSignup reported incomplete state after hosted auth flow.")
            }
        case .done:
            logger.debug("Hosted auth flow started in .done stage; skipping wait.")
        }
    }

    /// Finalizes Para state after a hosted authentication flow succeeds.
    private func finalizeHostedAuthFlow(initialStage: AuthStage) async {
        do {
            try await ensureTransmissionKeysharesLoaded()
        } catch {
            logger.warning("Failed to load transmission keyshares after hosted auth: \(error.localizedDescription)")
        }

        do {
            wallets = try await fetchWallets()
        } catch {
            logger.warning("Failed to refresh wallets after hosted auth: \(error.localizedDescription)")
        }

        sessionState = .activeLoggedIn
        await persistCurrentSession(reason: "initiateAuthFlow-hostedAuth")

        if initialStage == .signup || initialStage == .verify {
            do {
                let newWallets = try await synchronizeRequiredWallets()
                if !newWallets.isEmpty {
                    logger.info("Created \(newWallets.count) required wallets during hosted signup flow.")
                }
            } catch {
                logger.error("Failed to synchronize required wallets after hosted signup: \(error.localizedDescription)")
            }
        }
    }

    /// Check if a specific login method is available for the given authentication state.
    /// - Parameters:
    ///   - method: The login method to check availability for.
    ///   - authState: The current authentication state.
    /// - Returns: Boolean indicating if the method is available.
    func isLoginMethodAvailable(method: LoginMethod, authState: AuthState) -> Bool {
        guard authState.stage == .login else {
            return false
        }

        switch method {
        case .passkey:
            return authState.passkeyUrl != nil || authState.passkeyKnownDeviceUrl != nil
        case .password:
            return authState.passwordUrl != nil
        case .passkeyKnownDevice:
            return authState.passkeyKnownDeviceUrl != nil
        }
    }

    /// Determines which login method to use when a user has previously registered.
    /// This prioritizes passkeys for security when available.
    ///
    /// - Parameter authState: The current authentication state
    /// - Returns: The recommended login method to use
    private func determinePreferredLoginMethod(authState: AuthState) -> LoginMethod? {
        guard authState.stage == .login else {
            logger.error("determinePreferredLoginMethod called with invalid stage: \(authState.stage.rawValue)")
            return nil
        }

        // Check if we have both password and passkey options available
        let hasPasswordOption = authState.passwordUrl != nil
        let hasPasskeyOption = authState.passkeyUrl != nil || authState.passkeyKnownDeviceUrl != nil

        // Prioritize passkeys when available as they are more secure
        if hasPasskeyOption {
            return .passkey
        }

        // Fall back to password if passkey is not available
        if hasPasswordOption {
            return .password
        }

        return nil
    }
}

// MARK: - Verification Methods

public extension ParaManager {
    /// Verifies a new account with the provided verification code
    /// - Parameter verificationCode: The verification code sent to the user
    /// - Returns: AuthState object containing information about the next steps
    func verifyNewAccount(verificationCode: String) async throws -> AuthState {
        try await ensureWebViewReady()

        let result = try await postMessage(method: "verifyNewAccount", payload: VerifyNewAccountArgs(verificationCode: verificationCode))
        // Log the raw result from the bridge before parsing
        let logger = Logger(subsystem: "com.paraSwift", category: "ParaManager.Verify")
        logger.debug("Raw result from verifyNewAccount bridge call received")
        try await rejectIfTwoFactorRequired(result)
        let authState = try parseAuthStateFromResult(result)

        if authState.stage == .signup {
            sessionState = .active
        }

        return authState
    }

    /// Handles the verification step for a new user.
    /// Assumes the initial `authState.stage` was `.verify`.
    /// - Parameter verificationCode: The code entered by the user.
    /// - Returns: The `AuthState` indicating the next step (expected to be `.signup`).
    @MainActor
    func handleVerificationCode(verificationCode: String) async throws -> AuthState {
        logger.debug("Handling verification code...")
        let newState = try await verifyNewAccount(verificationCode: verificationCode)
        logger.debug("Verification code handled. Resulting stage: \(newState.stage.rawValue)")

        return newState
    }

    /// Resend verification code for account verification
    func resendVerificationCode() async throws {
        try await ensureWebViewReady()
        _ = try await postMessage(method: "resendVerificationCode", payload: EmptyPayload())
    }
}

// MARK: - Passkey Authentication

public extension ParaManager {
    /// Logs in with passkey authentication.
    ///
    /// - Parameters:
    ///   - authorizationController: The controller to handle authorization UI.
    ///   - email: Optional email address for authentication.
    ///   - phone: Optional phone number for authentication.
    /// - Note: Either an email or a phone number can be provided, but not both. If both are nil, the user will be prompted to select a passkey.
    @MainActor
    func loginWithPasskey(
        authorizationController: AuthorizationController,
        email: String? = nil,
        phone: String? = nil
    ) async throws {
        try await loginWithPasskey(
            authorizationController: authorizationController,
            email: email,
            phone: phone,
            expectedUserId: nil
        )
    }
}

extension ParaManager {
    /// Passkey login that, given `expectedUserId`, refuses a passkey belonging to any other account. Used where
    /// the account is already known (an auth v2 flow parked on its passkey) but no email/phone narrows the list.
    @MainActor
    func loginWithPasskey(
        authorizationController: AuthorizationController,
        email: String?,
        phone: String?,
        expectedUserId: String?
    ) async throws {
        if let email {
            logger.debug("Passkey login with email: \(email)")
        } else if let phone {
            logger.debug("Passkey login with phone: \(phone)")
        } else {
            logger.debug("Passkey login without identifier")
        }

        // Create challenge payload
        let payload = GetWebChallengeArgs(email: email, phone: phone)
        let getWebChallengeResult = try await postMessage(method: "getWebChallenge", payload: payload)

        let challenge = try decodeDictionaryResult(
            getWebChallengeResult,
            expectedType: String.self,
            method: "getWebChallenge",
            key: "challenge"
        )

        // Get allowedPublicKeys from the bridge response
        let allowedPublicKeys = try decodeDictionaryResult(
            getWebChallengeResult,
            expectedType: [String]?.self,
            method: "getWebChallenge",
            key: "allowedPublicKeys"
        ) ?? []

        // Log the number of keys we received
        if allowedPublicKeys.isEmpty {
            logger.debug("No specific public keys provided for this account. Will show all available passkeys.")
        } else {
            logger.debug("Received \(allowedPublicKeys.count) specific public keys for this account.")
        }

        let signIntoPasskeyAccountResult = try await passkeysManager.signIntoPasskeyAccount(
            authorizationController: authorizationController,
            challenge: challenge,
            allowedPublicKeys: allowedPublicKeys
        )

        let id = signIntoPasskeyAccountResult.credentialID.base64URLEncodedString()
        let authenticatorData = signIntoPasskeyAccountResult.rawAuthenticatorData.base64URLEncodedString()
        let clientDataJSON = signIntoPasskeyAccountResult.rawClientDataJSON.base64URLEncodedString()
        let signature = signIntoPasskeyAccountResult.signature.base64URLEncodedString()

        let verifyArgs = VerifyWebChallengeArgs(
            publicKey: id,
            authenticatorData: authenticatorData,
            clientDataJSON: clientDataJSON,
            signature: signature
        )

        let verifyWebChallengeResult = try await postMessage(
            method: "verifyWebChallenge",
            payload: verifyArgs
        )

        let userId = try decodeResult(verifyWebChallengeResult, expectedType: String.self, method: "verifyWebChallenge")

        if let expectedUserId, userId != expectedUserId {
            // The challenge verification already bound this session to the other account; drop it.
            try? await logout()
            throw ParaError.error("That passkey belongs to a different account. Choose the passkey for this account.")
        }

        let loginArgs = LoginWithPasskeyArgs(
            userId: userId,
            credentialsId: id,
            userHandle: signIntoPasskeyAccountResult.userID.base64URLEncodedString()
        )

        let loginResult = try await postMessage(
            method: "loginWithPasskey",
            payload: loginArgs
        )
        if let _ = loginResult as? [String: Any] {
            logger.debug("loginWithPasskey bridge call returned wallet data")
        }

        // Mark transmission keyshares as loaded after successful passkey login
        // Passkey authentication automatically loads them on the backend
        transmissionKeysharesLoaded = true

        wallets = try await fetchWallets()
        sessionState = .activeLoggedIn
        await persistCurrentSession(reason: "loginWithPasskey")
    }
}

public extension ParaManager {
    /// Generate a new passkey for authentication
    /// - Parameters:
    ///   - identifier: The user identifier
    ///   - biometricsId: The biometrics ID for the passkey
    ///   - authorizationController: The controller to handle authorization UI
    func generatePasskey(identifier: String, biometricsId: String, authorizationController: AuthorizationController) async throws {
        try await ensureWebViewReady()
        var userHandle = Data(count: 32)
        _ = userHandle.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!)
        }

        let userHandleEncoded = userHandle.base64URLEncodedString()
        let result = try await passkeysManager.createPasskeyAccount(
            authorizationController: authorizationController,
            username: identifier,
            userHandle: userHandle
        )

        guard let rawAttestation = result.rawAttestationObject else {
            throw ParaError.bridgeError("Missing attestation object")
        }
        let rawClientData = result.rawClientDataJSON
        let credID = result.credentialID

        let attestationObjectEncoded = rawAttestation.base64URLEncodedString()
        let clientDataJSONEncoded = rawClientData.base64URLEncodedString()
        let credentialIDEncoded = credID.base64URLEncodedString()

        let generateArgs = GeneratePasskeyArgs(
            attestationObject: attestationObjectEncoded,
            clientDataJson: clientDataJSONEncoded,
            credentialsId: credentialIDEncoded,
            userHandle: userHandleEncoded,
            biometricsId: biometricsId
        )

        _ = try await postMessage(method: "generatePasskey", payload: generateArgs)
    }
}

// MARK: - Password Authentication

public extension ParaManager {
    @discardableResult
    func presentAuthUrl(
        _ url: String,
        context: String,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws -> URL? {
        let session: WebAuthenticationSession
        if let overrideSession {
            session = overrideSession
        } else if let defaultSession = defaultWebAuthenticationSession {
            session = defaultSession
        } else {
            logger.error("presentAuthUrl called without an available WebAuthenticationSession.")
            throw ParaError.error("Missing WebAuthenticationSession. Call setDefaultWebAuthenticationSession(_:) or pass one in.")
        }

        return try await presentWebAuthenticationUrl(
            url,
            context: context,
            loadTransmissionKeyshares: false,
            webAuthenticationSession: session
        )
    }

    /// Presents a password URL using a web authentication session and verifies authentication completion.
    /// The caller is responsible for handling subsequent steps like wallet creation if needed.
    ///
    /// - Parameters:
    ///   - url: The password authentication URL to present
    ///   - webAuthenticationSession: The session to use for presenting the URL
    /// - Returns: The callback URL if authentication was successful via direct callback, or a success placeholder URL if the window was closed (interpreted as success). Returns nil on failure.
    func presentPasswordUrl(
        _ url: String,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws -> URL? {
        let session: WebAuthenticationSession
        if let overrideSession {
            session = overrideSession
        } else if let defaultSession = defaultWebAuthenticationSession {
            session = defaultSession
        } else {
            logger.error("presentPasswordUrl called without an available WebAuthenticationSession.")
            throw ParaError.error("Missing WebAuthenticationSession. Call setDefaultWebAuthenticationSession(_:) or pass one in.")
        }

        let callbackURL = try await presentWebAuthenticationUrl(
            url,
            context: "password",
            loadTransmissionKeyshares: true,
            webAuthenticationSession: session
        )

        do {
            wallets = try await fetchWallets()
        } catch {
            logger.warning("Failed to refresh wallets after password auth: \(error.localizedDescription)")
        }

        return callbackURL
    }
}

/// Encode query values strictly so '+' never becomes space and special chars are preserved.
private extension CharacterSet {
    static var urlQueryValueAllowedStrict: CharacterSet = {
        var cs = CharacterSet.urlQueryAllowed
        // Remove characters that must be percent-encoded in query values
        cs.remove(charactersIn: "+&=/:?")
        return cs
    }()
}

private extension URLComponents {
    /// Replace a percent-encoded query item if it exists, otherwise append it.
    mutating func setOrAppendPercentEncodedQueryItem(
        name: String,
        value: String,
        valueAllowed: CharacterSet = .urlQueryValueAllowedStrict
    ) {
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: valueAllowed) ?? name
        let encodedValue = value.addingPercentEncoding(withAllowedCharacters: valueAllowed) ?? value

        var pairs = (percentEncodedQuery ?? "")
            .split(separator: "&", omittingEmptySubsequences: true)
            .map(String.init)

        var replaced = false
        for i in pairs.indices {
            if let eq = pairs[i].firstIndex(of: "=") {
                let key = String(pairs[i][..<eq])
                if key == encodedName {
                    pairs[i] = "\(encodedName)=\(encodedValue)"
                    replaced = true
                    break
                }
            } else if pairs[i] == encodedName {
                pairs[i] = "\(encodedName)=\(encodedValue)"
                replaced = true
                break
            }
        }

        if !replaced {
            pairs.append("\(encodedName)=\(encodedValue)")
        }

        percentEncodedQuery = pairs.joined(separator: "&")
    }
}

private extension ParaManager {
    func presentWebAuthenticationUrl(
        _ url: String,
        context: String,
        loadTransmissionKeyshares: Bool,
        webAuthenticationSession: WebAuthenticationSession
    ) async throws -> URL? {
        let logger = Logger(subsystem: "com.paraSwift", category: "WebAuthSession")

        guard let originalUrl = URL(string: url) else {
            throw ParaError.error("Invalid \(context) authentication URL")
        }

        // Build callback value/scheme without touching other existing query params.
        let callbackValue: String = appScheme.contains("://") ? appScheme : (appScheme + "://")
        let callbackScheme: String =
            URL(string: callbackValue)?.scheme
                ?? callbackValue.split(separator: ":").first.map(String.init)
                ?? appScheme

        // Preserve existing percent-encoding; only add/replace nativeCallbackUrl.
        var components = URLComponents(url: originalUrl, resolvingAgainstBaseURL: false)!
        components.setOrAppendPercentEncodedQueryItem(
            name: "nativeCallbackUrl",
            value: callbackValue
        )

        guard let finalUrl = components.url else {
            throw ParaError.error("Failed to construct \(context) URL with callback parameter")
        }

        // Avoid logging full query with secrets.
        if let host = finalUrl.host {
            logger.debug("Presenting \(context) URL host=\(host, privacy: .public) path=\(finalUrl.path, privacy: .public)")
        } else {
            logger.debug("Presenting \(context) URL path=\(finalUrl.absoluteString, privacy: .private)")
        }

        do {
            let callbackURL = try await webAuthenticationSession.authenticate(
                using: finalUrl,
                callbackURLScheme: callbackScheme
            )
            logger.debug("Received callback URL from \(context) authentication session")

            if loadTransmissionKeyshares {
                do {
                    try await ensureTransmissionKeysharesLoaded()
                } catch {
                    logger.warning("Failed to load transmission keyshares after \(context) auth: \(error.localizedDescription, privacy: .public)")
                }
            }

            return callbackURL
        } catch {
            let nsError = error as NSError
            if nsError.domain == ASWebAuthenticationSessionError.errorDomain,
               nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
            {
                logger.warning("\(context.capitalized) authentication was cancelled by the user")
                throw ParaError.error("Authentication cancelled")
            }

            logger.error("\(context.capitalized) authentication failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

// MARK: - External Wallet Authentication

public extension ParaManager {
    /// Logs in using an external wallet
    /// - Parameters:
    ///   - wallet: Information about the external wallet
    /// - Throws: ``ParaTwoFactorRequiredError`` when the account must complete two-factor authentication to sign in.
    func loginExternalWallet(wallet: ExternalWalletInfo) async throws {
        try await performLoginExternalWallet(wallet: wallet)
    }

    /// Logs in with an external wallet address (legacy version)
    /// - Parameters:
    ///   - externalAddress: The external wallet address
    ///   - type: The type of wallet (e.g. "EVM")
    /// - Throws: ``ParaTwoFactorRequiredError`` when the account must complete two-factor authentication to sign in.
    func loginExternalWallet(externalAddress: String, type: String) async throws {
        let walletType = ExternalWalletType(rawValue: type) ?? .evm
        let wallet = ExternalWalletInfo(address: externalAddress, type: walletType)
        try await loginExternalWallet(wallet: wallet)
    }
}

extension ParaManager {
    /// The stage-based external wallet login behind `loginExternalWallet(wallet:)`. Returns the parsed auth state
    /// for a sign-in wallet, nil for a connection-only one.
    @discardableResult
    func performLoginExternalWallet(wallet: ExternalWalletInfo) async throws -> AuthState? {
        try await ensureWebViewReady()

        // Create a payload with the wallet info wrapped in externalWallet property
        struct WalletLoginPayload: Encodable {
            let externalWallet: ExternalWalletInfo
        }

        let params = WalletLoginPayload(externalWallet: wallet)

        // Call the loginExternalWallet method
        let authStateResult = try await postMessage(method: "loginExternalWallet", payload: params)
        try await rejectIfTwoFactorRequired(authStateResult)

        // Process the result
        // For connection-only wallets, the response is just { userId: "EXTERNAL_WALLET_CONNECTION_ONLY" }
        // For full auth wallets, it would be a full AuthState object
        var authState: AuthState?
        if wallet.isConnectionOnly == true {
            // Connection-only mode - just verify we got a response
            if let resultDict = authStateResult as? [String: Any],
               let userId = resultDict["userId"] as? String
            {
                logger.debug("loginExternalWallet completed for connection-only wallet: \(wallet.address), userId: \(userId)")
            } else {
                logger.error("loginExternalWallet: Invalid response format for connection-only wallet")
                throw ParaError.bridgeError("Invalid response format for connection-only wallet")
            }
        } else {
            // Full auth mode - parse as AuthState
            do {
                authState = try parseAuthStateFromResult(authStateResult)
                logger.debug("loginExternalWallet completed for address: \(wallet.address)")
            } catch let parseError {
                logger.error("loginExternalWallet: Failed to parse result: \(parseError.localizedDescription)")
                throw parseError
            }
        }

        // Mark transmission keyshares as loaded after successful external wallet login
        // External wallet authentication automatically loads them on the backend
        transmissionKeysharesLoaded = true

        sessionState = .activeLoggedIn
        await persistCurrentSession(reason: "loginExternalWallet")
        return authState
    }
}

// MARK: - Two-Factor Authentication

public extension ParaManager {
    /// Setup two-factor authentication
    /// - Returns: Response indicating if 2FA is already set up or needs to be configured
    func setup2fa() async throws -> TwoFactorSetupResponse {
        try await ensureWebViewReady()
        let result = try await postMessage(method: "setup2fa", payload: EmptyPayload())
        guard let dict = result as? [String: Any] else {
            throw ParaError.bridgeError("Invalid result format from setup2fa")
        }

        if let isSetup = dict["isSetup"] as? Bool, isSetup {
            return .alreadySetup
        }

        let uri = try decodeDictionaryResult(result, expectedType: String.self, method: "setup2fa", key: "uri")
        return .needsSetup(uri: uri)
    }

    /// Enable two-factor authentication after setup
    /// - Parameter verificationCode: The code from the user's authenticator app.
    func enable2fa(verificationCode: String) async throws {
        try await ensureWebViewReady()
        struct Enable2faArgs: Encodable {
            let verificationCode: String
        }
        let payload = Enable2faArgs(verificationCode: verificationCode)
        _ = try await postMessage(method: "enable2fa", payload: payload)
    }

    /// Loads transmission keyshares into wallets after authentication
    /// This should be called after password authentication completes to ensure
    /// that wallet signers are properly loaded from the backend.
    func loadTransmissionKeyshares() async throws -> Int {
        try await ensureWebViewReady()
        let result = try await postMessage(method: "loadTransmissionKeyshares", payload: EmptyPayload())

        // Parse the result to get the number of shares loaded
        if let resultDict = result as? [String: Any],
           let sharesLoaded = resultDict["sharesLoaded"] as? Int
        {
            return sharesLoaded
        }
        return 0
    }
}

// MARK: - High-Level Auth Workflow Methods

public extension ParaManager {
    /// Handles the login process for an existing user with the specified method.
    /// Assumes the `authState.stage` is `.login`.
    /// - Parameters:
    ///   - authState: The current `AuthState` (must be in `.login` stage).
    ///   - method: The user's chosen login method (`.passkey` or `.password`).
    ///   - authorizationController: Required for passkey operations.
    ///   - webAuthenticationSession: Required for password operations.
    /// - Throws: Error if login fails or the chosen method is unavailable.
    @MainActor
    func handleLoginWithMethod(
        authState: AuthState,
        method: LoginMethod,
        authorizationController: AuthorizationController,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws {
        guard authState.stage == .login else {
            logger.error("handleLoginWithMethod called with invalid stage: \(authState.stage.rawValue)")
            throw ParaError.error("Invalid application state: Expected login stage.")
        }

        logger.debug("Handling login with method: \(method.description) for userId: \(authState.userId)")

        switch method {
        case .passkey:
            // Pass email or phone directly to loginWithPasskey
            logger.debug("Calling loginWithPasskey...")
            try await loginWithPasskey(
                authorizationController: authorizationController,
                email: authState.email,
                phone: authState.phone
            )
            logger.debug("loginWithPasskey successful.")
            // `loginWithPasskey` internally sets sessionState and fetches wallets.

        case .password:
            guard let passwordUrl = authState.passwordUrl else {
                logger.error("Password login selected but no passwordUrl found in AuthState.")
                throw ParaError.error("Password login option is unavailable.")
            }
            logger.debug("Calling presentPasswordUrl for login...")
            let resultUrl = try await presentPasswordUrl(
                passwordUrl,
                webAuthenticationSession: overrideSession
            )

            // Check if the result indicates success
            if resultUrl != nil {
                logger.debug("presentPasswordUrl successful for login.")
                // Password login success path requires explicit state update and wallet fetch
                // Ensure transmission keyshares are loaded (this is idempotent)
                do {
                    try await ensureTransmissionKeysharesLoaded()
                } catch {
                    // Log the error but continue - some wallets may work without transmission keyshares
                    logger.warning("Failed to load transmission keyshares after password login: \(error.localizedDescription)")
                }
                // Then fetch the populated wallets
                wallets = try await fetchWallets()
                sessionState = .activeLoggedIn
                await persistCurrentSession(reason: "handleLoginWithPassword")
            } else {
                // Should only happen if webAuthenticationSession throws internally and presentPasswordUrl catches/returns nil
                logger.warning("Password login flow seemed to fail (nil result from presentPasswordUrl).")
                throw ParaError.error("Password login failed or was cancelled.")
            }

        case .passkeyKnownDevice:
            logger.error("PasskeyKnownDevice login method not yet implemented.")
            throw ParaError.notImplemented("PasskeyKnownDevice login")
        }
        logger.info("Login successful via \(method.description). Session active.")
    }

    /// Handles the login process for an existing user by automatically determining
    /// and using the preferred login method.
    /// Assumes the `authState.stage` is `.login`.
    /// - Parameters:
    ///   - authState: The current `AuthState` (must be in `.login` stage).
    ///   - authorizationController: Required for passkey operations.
    ///   - webAuthenticationSession: Required for password operations.
    /// - Throws: Error if login fails or no login methods are available.
    /// - Note: This is a convenience method that uses `handleLoginWithMethod` with the best available method.
    @MainActor
    func handleLogin(
        authState: AuthState,
        authorizationController: AuthorizationController,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws {
        guard authState.stage == .login else {
            logger.error("handleLogin called with invalid stage: \(authState.stage.rawValue)")
            throw ParaError.error("Invalid application state: Expected login stage.")
        }

        // Determine the preferred login method automatically
        guard let preferredMethod = determinePreferredLoginMethod(authState: authState) else {
            logger.error("No login methods available for userId: \(authState.userId)")
            throw ParaError.error("No login methods available for this account.")
        }

        logger.debug("Automatically selected login method: \(preferredMethod.description) for userId: \(authState.userId)")

        // Use the method-specific implementation
        try await handleLoginWithMethod(
            authState: authState,
            method: preferredMethod,
            authorizationController: authorizationController,
            webAuthenticationSession: overrideSession
        )
    }

    /// Determines which signup method to use when a user is creating an account.
    /// This prioritizes passkeys for security when available.
    ///
    /// - Parameter authState: The current authentication state
    /// - Returns: The recommended signup method to use
    internal func determinePreferredSignupMethod(authState: AuthState) -> SignupMethod? {
        guard authState.stage == .signup else {
            logger.error("determinePreferredSignupMethod called with invalid stage: \(authState.stage.rawValue)")
            return nil
        }

        // Check for available signup options
        let hasPasskeyOption = authState.passkeyId != nil
        let hasPasswordOption = authState.passwordUrl != nil

        // Prioritize passkeys when available as they are more secure
        if hasPasskeyOption {
            return .passkey
        }

        // Fall back to password if passkey is not available
        if hasPasswordOption {
            return .password
        }

        return nil
    }

    /// Check if a specific signup method is available for the given authentication state.
    /// - Parameters:
    ///   - method: The signup method to check availability for.
    ///   - authState: The current authentication state.
    /// - Returns: Boolean indicating if the method is available.
    func isSignupMethodAvailable(method: SignupMethod, authState: AuthState) -> Bool {
        guard authState.stage == .signup else {
            return false
        }

        switch method {
        case .passkey:
            return authState.passkeyId != nil
        case .password:
            return authState.passwordUrl != nil
        }
    }

    /// Handles the signup process for a new user with the specified method.
    /// Assumes the `authState.stage` is `.signup`.
    /// - Parameters:
    ///   - authState: The current `AuthState` (must be in `.signup` stage).
    ///   - method: The user's chosen signup method (`.passkey` or `.password`).
    ///   - authorizationController: Required for passkey operations.
    ///   - webAuthenticationSession: Required for password operations.
    /// - Throws: Error if signup fails or the chosen method is unavailable.
    @MainActor
    func handleSignup(
        authState: AuthState,
        method: SignupMethod,
        authorizationController: AuthorizationController,
        webAuthenticationSession overrideSession: WebAuthenticationSession? = nil
    ) async throws {
        guard authState.stage == .signup else {
            logger.error("handleSignup called with invalid stage: \(authState.stage.rawValue)")
            throw ParaError.error("Invalid application state: Expected signup stage.")
        }

        // Get identifier from email or phone
        let identifier: String
        if let email = authState.email {
            identifier = email
        } else if let phone = authState.phone {
            identifier = phone
        } else {
            logger.error("Cannot perform signup without email or phone in AuthState.")
            throw ParaError.error("Missing user identifier for signup.")
        }

        logger.debug("Handling signup with method: \(method.description) for userId: \(authState.userId)")

        // Execute the signup workflow based on the specified method
        switch method {
        case .passkey:
            guard let passkeyId = authState.passkeyId else {
                logger.error("Passkey signup selected but no passkeyId found in AuthState.")
                throw ParaError.error("Passkey signup option is unavailable.")
            }
            logger.debug("Generating passkey with id: \(passkeyId)")
            try await generatePasskey(
                identifier: identifier, // Use identifier from authState
                biometricsId: passkeyId,
                authorizationController: authorizationController
            )
            logger.debug("Passkey generated successfully.")
            // Passkey signup - mark keyshares as loaded (they're loaded automatically)
            transmissionKeysharesLoaded = true

        case .password:
            guard let passwordUrl = authState.passwordUrl else {
                logger.error("Password signup selected but no passwordUrl found in AuthState.")
                throw ParaError.error("Password signup option is unavailable.")
            }
            logger.debug("Calling presentPasswordUrl for signup...")
            let resultUrl = try await presentPasswordUrl(
                passwordUrl,
                webAuthenticationSession: overrideSession
            )

            // Check if the result indicates success
            if resultUrl != nil {
                logger.debug("presentPasswordUrl successful for signup.")
                // Load transmission keyshares after password signup
                let sharesLoaded = try await loadTransmissionKeyshares()
                logger.debug("Loaded \(sharesLoaded) transmission keyshares after signup.")
                transmissionKeysharesLoaded = true
            } else {
                logger.warning("Password signup flow seemed to fail (nil result from presentPasswordUrl).")
                throw ParaError.error("Password setup failed or was cancelled.")
            }
        }

        // Common success path for both methods: Update state and fetch wallets
        wallets = try await fetchWallets()
        sessionState = .activeLoggedIn
        await persistCurrentSession(reason: "handleSignup")
        logger.info("Signup successful via \(method.description). Session active.")

        // Synchronize required wallets for new users
        logger.info("Synchronizing required wallets for new user...")
        do {
            let newWallets = try await synchronizeRequiredWallets()
            if !newWallets.isEmpty {
                logger.info("Created \(newWallets.count) required wallets for new user")
            }
        } catch {
            // Don't fail the signup if wallet creation fails
            logger.error("Failed to synchronize required wallets: \(error.localizedDescription)")
        }
    }
}
