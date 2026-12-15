import Foundation

public enum ParaEnvironment: Hashable {
    case dev(relyingPartyId: String, jsBridgeUrl: URL?)
    case sandbox
    case beta
    case prod

    private var config: (relyingPartyId: String, jsBridgeUrl: URL, name: String) {
        switch self {
        case let .dev(relyingPartyId, jsBridgeUrl):
            (
                relyingPartyId,
                jsBridgeUrl ?? URL(string: "http://localhost:5173")!,
                "DEV"
            )
        case .sandbox:
            (
                "app.sandbox.usecapsule.com",
                URL(string: "https://alpha-js-bridge.sandbox.getpara.com/")!,
                "SANDBOX"
            )
        case .beta:
            (
                "app.beta.usecapsule.com",
                URL(string: "https://alpha-js-bridge.beta.getpara.com/")!,
                "BETA"
            )
        case .prod:
            (
                "app.usecapsule.com",
                URL(string: "https://alpha-js-bridge.prod.getpara.com/")!,
                "PROD"
            )
        }
    }

    var relyingPartyId: String {
        config.relyingPartyId
    }

    var jsBridgeUrl: URL {
        config.jsBridgeUrl
    }

    public var name: String {
        config.name
    }

    /// Origin of Para's hosted portal pages, matching core's `getPortalBaseURL` (js-monorepo
    /// packages/core-sdk/src/utils/url.ts) for the same environment.
    var portalBaseUrl: String {
        switch self {
        case .dev: "http://localhost:3003"
        case .sandbox: "https://app.sandbox.getpara.com"
        case .beta: "https://app.beta.getpara.com"
        case .prod: "https://app.getpara.com"
        }
    }
}
