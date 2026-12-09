# Release 2.12.0 (Wed Dec 09 2026)

### Features
- Added hosted on-ramp and off-ramp orders. `createHostedOnRampOrder(_:)` creates the order and returns the purchase with its `portalUrl`, `launchOnRampPortal(portalUrl:callbackURLScheme:webAuthenticationSession:)` opens the portal in a web authentication session and returns the callback URL (`nil` if the user cancels), and `ParaManager.parseOnRampPortalCallback(_:)` reads the status, purchase ID and error from it (#58)
- Added `getOnRampConfig(walletTypes:)` and `getOnRampCatalog(search:networkId:limit:offset:testMode:)` for the app's ramp settings and asset catalog, `getOnRampOrder(walletId:purchaseId:externalWalletAddress:walletType:address:)` to check a purchase, and `sendOffRampDeposit(_:)` to sign and send the deposit for an off-ramp order (#58)
- Added Brale ACH bank-transfer on-ramp: `createBraleAchCheckout(_:)`, `linkBraleAchBank(checkoutId:publicToken:)` with a Plaid public token, `getBraleAchAuthorization(amountLabel:bankLabel:)`, `submitBraleAchDeposit(checkoutId:authorizationTextVersion:)`, `getBraleAchCheckout(checkoutId:)` and `listBraleAchTransfers()` (#58)
- Added Coinbase headless on-ramp: `createCoinbaseOnrampOrder(_:)`, `checkCoinbaseOnrampLimits(_:)`, `createCoinbaseOnrampLimitUpgrade(_:)` and `settleCoinbaseOnrampPurchase(purchaseId:walletId:externalWalletAddress:)`, plus `ParaManager.parseCoinbaseApplePayEvent(_:origin:allowedOrigins:)`, which turns a message from Coinbase's Apple Pay page into a `ParaCoinbaseApplePayEvent` (#58)
- Added `onRampEvents`, an `AsyncStream<ParaOnRampEvent>` on `ParaManager` that reports when an on-ramp launches (`.launched`) and completes (`.completed`) (#58)
- Added headless card and Apple Pay on-ramp: `getHeadlessOnRampQuote(_:)`, `getHeadlessOnRampRequirements(_:)`, `acceptHeadlessOnRampAgreements(_:)` and `createHeadlessOnRampOrder(_:)`. `ParaHeadlessOnRampCheckout` is an `ObservableObject` that runs the whole checkout (quote, requirements, agreements, order, then status polling) through `start()`, `confirm()`, `retry()` and `cancel()` and publishes its `step` (#59)
- Added reusable identity verification: `getKycStatus()`, `createKycSession()` and `shareKyc(_:)` (#59)
- Added `ParaSwiftMeld`, an optional library product with `ParaHeadlessOnRampPaymentView`, a SwiftUI view that shows Meld's native card or Apple Pay form for a headless order. Add the `ParaSwiftMeld` product to your target to use it. It depends on Meld's iOS SDK (`meldsdk-ios`); the `ParaSwift` product does not (#59)

### Fixes
- `logout()` and `deleteAccount()` now work right after app launch. They used to throw "WebView is not ready to accept requests", or run before the launch-time session restore, which then brought the session back so the next sign-in failed with "A user is already signed in". Both now wait for the bridge and the restore to finish (#62)
- `logout()` and `deleteAccount()` now throw a `ParaError` if the saved session can't be removed from the Keychain, instead of ignoring it and letting the next launch restore the session. When this happens the remote logout or deletion has already succeeded and the rest of the local state is cleared (#63)
- One-click sign-in through `initiateAuthFlow(auth:webAuthenticationSession:)`, and the existing-flow path of `authenticateWithEmailOrPhone(...)`, no longer reports success when the bridge doesn't confirm the login or signup; it throws `ParaError.bridgeError`. `waitForSignup()` now returns `false` for a reply that isn't a Bool (#63)
- `fetchWallets()` throws `ParaError.bridgeError` for a wallet without a string `id` instead of crashing the app (#63)
- `SolanaTransaction(to:sol:)` throws `SolanaTransactionError.invalidAmount` for a negative, NaN, infinite or too-large amount instead of crashing (#63)
- `MetaMaskConnector.sendTransaction(_:account:)` now sends the transaction's `data` (or `smartContractByteCode`), so contract calls no longer reach MetaMask as plain transfers. It throws, before opening MetaMask, for a transaction that sets `smartContractAbi`, `smartContractFunctionName`, `smartContractFunctionArgs` or a non-empty `accessList`; pass ABI-encoded calldata in `data` instead (#64)
- Cancelling the task awaiting `MetaMaskConnector.connect()`, `signMessage(_:account:)` or `sendTransaction(_:account:)` now ends it with `CancellationError` and frees the connector. A request MetaMask never answered used to block every later request with `alreadyProcessing` (#64)
- Decoding an `EVMTransaction` now throws `DecodingError.dataCorrupted` for a numeric field that isn't valid hex, such as `"0xzz"`, instead of treating it as missing. `"0x"` and `""` still decode as nil (#64)
- Printing a `Wallet` or `JwtResponse` (`print`, string interpolation, `String(describing:)`) shows `[REDACTED]` for `signer` and `token`. `dump()` still shows the raw values (#60)
- Fixed initialization against a bridge page with several module scripts, such as a local bridge served by Vite in `.dev`. The SDK now waits for all of them before sending its init message (#54)

### Changes
- `ParaError.bridgeError` messages now include the bridge's error code and HTTP status when it sends them, as `<message> (code: <code>, status: <status>)`. Update any code that compares the message text exactly. `ParaBridgeErrorPayload` and `ParaWebView.parseBridgeError(_:)` read the same fields (#58)
- Cancelling a task while it waits for a bridge reply now ends it at once with `CancellationError` instead of waiting for the reply or the request timeout. The bridge isn't told, so an operation it already started, such as a signature, can still complete (#58)
- The bridge web view can be inspected in Safari Web Inspector only in Debug builds (#60)

# Release 2.11.0 (Tue Nov 17 2026)

### Features
- Added `authenticateWithEmailOrPhone(...)`, a single call that signs a user up or in with email or phone and returns an `AuthenticationResult` (`userId`, `isNewUser`). Where Para's new sign-in flow is enabled for the app, the code, password and two-factor steps run on Para's hosted pages and passkeys stay native; otherwise it uses the existing flow and asks the app for the one-time code through `verificationCodeProvider` (#48)
- Added `authenticateWithOAuth(...)` and `authenticateWithExternalWallet(...)`, which run social and external-wallet sign-in to completion the same way. External-wallet sign-in verifies wallet ownership only and does not give access to embedded Para wallets (#48)
- Added `ParaTwoFactorRequiredError`, thrown by `initiateAuthFlow`, `handleVerificationCode`, `handleOAuth` and `loginExternalWallet` when the account must complete two-factor authentication, which those methods cannot host. They previously failed with "Missing required fields" (#49)

### Fixes
- Fixed an intermittent "WebView failed to initialize" error on app launch. The SDK could send its init message before the bridge page was ready to receive it, leaving every call failing until the app was relaunched (#52)

### Changes
- `postMessage(method:payload:)` accepts an optional `timeout:` for a single request (#48)

# Release 2.10.0 (Mon Aug 31 2026)

### Features
- Expanded bridge-backed signing across EVM, Solana, Cosmos, Stellar, and Sui while preserving the existing `signMessage` and `signTransaction` entry points (#45)
- Added typed payloads for EIP-712 data, standalone EIP-7702 authorizations, serialized transactions, Stellar Soroban authorizations, and Sui intent signing (#45)
- Added support for EVM transaction types 0 through 2 and complete signature metadata, including the canonical Sui wallet address returned by Para (#45)

# Release 2.9.0 (Fri Jun 05 2026)

### Features
- Added Stellar wallet support — `STELLAR` is now a recognized wallet and external-wallet type, so bridge-backed Stellar wallets decode correctly and can be created, displayed, and signed with through the existing signing path (#44)
- Added Stellar address helpers that derive a Stellar `G...` address from an Ed25519 public key or a Solana-style base58 key (#44)
- Added minimal Stellar transaction, memo, and network models that encode into the existing bridge signing flow, letting apps build and sign Stellar payloads without custom serialization (#44)

# Release 2.8.0 (Fri Apr 24 2026)

### Features
- Added Account Abstraction support via Alchemy — `createSmartAccount(...)` provisions an EIP-4337 (or EIP-7702) smart account for a Para wallet, then `sendSmartAccountTransaction(...)` and `sendSmartAccountBatchTransaction(...)` dispatch sponsored (gasless) transactions on EVM chains (#42)
- Added `SmartAccountInfo`, `AATransactionReceipt`, and `SmartAccountCall` types for AA flows (#42)
- `createSmartAccount(...)` accepts either `walletId` or `address` to select the EOA signer; falls back to the active EVM wallet when neither is provided (#42)

### Changes
- `ParaWebView` default request timeout raised from 30s to 120s to accommodate AA UserOp inclusion times (~75s observed on Sepolia). Per-request, so non-AA calls finish in their usual time; pass a custom `requestTimeout` to `ParaWebView.init` to keep the previous bound (#42)

# Release 2.7.0 (Wed Mar 26 2026)

### Features
- Added `setTransactionReviewHandler()` to register a callback that auto-opens the transaction review URL when a permissions policy blocks a signing operation (#41)
- Added `ParaError.transactionDenied` error case with `pendingTransactionId` and `transactionReviewUrl` — thrown when signing is denied by a permissions policy, making denial handling straightforward with standard `do/catch` (#41)

# Release 2.6.1 (Tue Feb 25 2026)

### Fixes
- Fixed authentication flow for SLO/enclave users where `initiateAuthFlow` did not handle `stage: .done`, causing apps to fall through to verification UI and trigger "Account already exists" errors (#39)
- Fixed `handleVerificationCode` to return auth state for all stages instead of throwing when the resulting stage is not `.signup`, allowing apps to route appropriately (#39)

### Documentation
- Updated SPM install instructions to use semver-based version pinning

# Release 2.6.0 (Thu Dec 11 2025)

### Features
- Added `issueJwt()` method for server-side authentication - issue JWTs that can be verified server-side using Para's JWKS endpoint at `/.well-known/jwks.json` (#37)
- Added `JwtResponse` struct containing the signed token and key ID for JWKS lookup (#37)

# Release 2.5.0 (Tue Nov 05 2025)

### Features
- Added account deletion capability, allowing users to permanently delete their Para account and associated data (#36)
- Simplified quick login flow by introducing optional default web authentication session, reducing boilerplate code for repeated OAuth operations

### Changes
- Migrated quick login logic from bridge to SDK for improved maintainability and direct control over authentication flows
- Added `setDefaultWebAuthenticationSession()` method to set a default session for hosted auth flows
- Made `webAuthenticationSession` parameter optional in `handleOAuth()` when a default session is configured

# Release 2.4.0 (Mon Oct 20 2025)

### Features
- Added automatic session persistence across app launches, allowing users to remain authenticated after closing and reopening the app (#35)

# Release 2.3.0 (Tue Oct 14 2025)

### Features
- Added Single Logout (SLO) support with dedicated bridge layer architecture (#34)

### Fixes
- Fixed login URL encoding to properly handle special characters and query parameters

# Release 2.2.0 (Tue Jan 03 2025)

### Features
- Added support for returning complete RLP-encoded signed transactions for EVM chains, enabling direct submission to blockchain networks (#33)
- Extended `SignatureResult` struct with `signedTransaction` field for full EVM transaction data (#33)

### Fixes
- Fixed duplicate loading of transmission keyshares which could cause performance issues

### Changes
- Enhanced EVM transaction signing to provide both signature and complete signed transaction while maintaining backward compatibility (#33)

# Release 2.1.0 (Tue Aug 27 2025)

### Breaking Changes
- Removed chain-specific signer classes - `ParaEvmSigner`, `ParaSolanaWeb3Signer`, `ParaCosmosSigner` have been removed in favor of unified methods on `ParaManager` (#32)
- Updated signing method signatures - `signMessage()` now returns `SignatureResult` instead of `String`, `signTransaction()` now accepts transaction model objects instead of RLP-encoded strings (#32)

### Features
- Unified wallet architecture - All signing and formatting logic moved to bridge, reducing SDK complexity (#32)
- Type-safe transaction models - New `EVMTransaction`, `SolanaTransaction`, and `CosmosTransaction` classes with builders (#32)
- Enhanced signature results - Signing methods now return metadata including wallet ID and type (#32)
- Improved error messages - Clearer, actionable error descriptions without technical prefixes (#30)

### Improvements
- Reduced package size - Removed `solana-swift` dependency, all blockchain formatting handled by bridge (#32)

### Fixes
- Fixed password authentication wallet persistence issue (#31)

### Migration Guide
```swift
// Signer classes migration:
// Before: let evmSigner = ParaEvmSigner(...)
// After: Use para.signTransaction() directly

// Transaction signing:
// Before: para.signTransaction(walletId, rlpEncodedTx, chainId)
// After: para.signTransaction(walletId, EVMTransaction(...))
```

# Release 2.0.1 (Thu Aug 14 2025)

### Features
- Added comprehensive error tracking system for development and staging environments (#29)

### Fixes
- Fixed password login wallet persistence to resolve "wallet with id does not exist" errors after authentication (#31)

# Release 2.0.0 (Thu Aug 07 2025)

## Package Version
- para-swift@2.0.0

### Breaking Changes
- **BREAKING CHANGE** Implement V2 Authentication Bridge with improved OAuth support and API simplification
- **BREAKING CHANGE** Rename `deeplinkUrl` to `appScheme` in OAuth parameters for clarity

### Features
- Add Cosmos blockchain support to Swift SDK
- Add Solana blockchain integration support 
- Add password authentication support
- Add AuthInfo getter for mobile SDKs
- Pass `isPasskeySupported` boolean to bridge initializer
- Support for alpha bridge on beta/prod environments
- OAuth improvements with better error handling

### Fixes
- Fix external wallet authentication for alpha environment
- Simplify MetaMask authentication flow
- Phone number formatting improvements

### Chores
- Add changelog generation script for Swift SDK releases
- Add Claude Code GitHub workflow for automated assistance
- Add E2E tests with GitHub Actions CI
- Update ParaBump configuration
- Add PR reminders workflow
- Don't create EVM wallet automatically
- Add production-ready logging for API key debugging
- Run swiftformat on codebase

### Documentation
- Update README and workflow documentation


# Release 1.2.1 (Wed Aug 06 2025)

## Package Version
- para-swift@1.2.1

### Features
- always enable error reporting in Swift SDK
- add error reporting client for Swift SDK
- add automatic wallet creation after signup (#26)
- add persistent session management to SwiftUI ParaManager

### Fixes
- implement getCurrentUserId() to return actual user ID from wallets
- correct production API URL for error reporting

### Chores
- Rename deepLink to appScheme for clarity
