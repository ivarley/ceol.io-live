// Which build of the app this is, and what the server says of builds
// (specs/current/logic/app-builds.md). The server keeps, per platform, the newest build,
// a cutoff and where to update (clients.json). It tells an app in /api/app-config
// (`app`), and answers every other request from a build below the cutoff with 426,
// whose body carries the same `app`.

import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Which build of the app this is, as every request says it:
/// `X-Ceol-Client: ios/1.1 (build 66)`.
public struct ClientBuild: Sendable, Equatable {
    public var platform: String
    /// The version people read ("1.1"). It is not compared with anything.
    public var version: String
    /// One number that only goes up (CURRENT_PROJECT_VERSION). None for a development
    /// build, which is never refused and never told to update.
    public var build: Int?

    public init(platform: String = "ios", version: String, build: Int?) {
        self.platform = platform; self.version = version; self.build = build
    }

    public var header: String { "\(platform)/\(version) (build \(build.map(String.init) ?? "dev"))" }

    /// "1.1 (66)": what a person is shown.
    public var label: String { "\(version) (\(build.map(String.init) ?? "dev"))" }
}

/// What the server says about the builds of this platform's app.
public struct Release: Sendable, Equatable, Codable {
    /// The newest build people can install.
    public var latest: Int
    /// The oldest build the server still answers. Below it, everything is 426.
    public var min: Int
    /// Where a person goes to update.
    public var url: String?

    public init(latest: Int, min: Int, url: String? = nil) {
        self.latest = latest; self.min = min; self.url = url
    }

    /// From /api/app-config's `app`.
    public init?(_ app: Components.Schemas.AppConfig.AppPayload?) {
        guard let app else { return nil }
        self.init(latest: app.latest, min: app.min, url: app.url)
    }

    /// From the body of a 426: `{"app": {...}}`.
    public init?(refusal: Data) {
        struct Refusal: Decodable { let app: Release }
        guard let told = try? JSONDecoder().decode(Refusal.self, from: refusal) else { return nil }
        self = told.app
    }
}

public enum UpdateState: Sendable, Equatable {
    /// The newest build, or nobody has said otherwise.
    case current
    /// There is a newer build. Nothing stops; the Me tab says so.
    case available(url: String?)
    /// The server no longer answers this build. Nothing is lost: what the phone kept
    /// and what it has yet to send stay on it, and nothing can be done until the app
    /// is updated.
    case required(url: String?)

    public var isRequired: Bool {
        if case .required = self { return true }
        return false
    }
}

/// What this build is and what the server last said about builds, for the whole app.
///
/// What was heard is kept in a file, so an app that was told to update is still told so
/// when it is opened with no connection; a newer build reads the same file and finds it
/// is no longer below the cutoff.
public final class Updates: @unchecked Sendable {
    public let client: ClientBuild
    private let file: URL?
    private let lock = NSLock()
    private var release: Release?
    private var listener: (@Sendable (UpdateState) -> Void)?

    public init(client: ClientBuild, file: URL? = nil) {
        self.client = client
        self.file = file
        if let file, let data = try? Data(contentsOf: file) {
            release = try? JSONDecoder().decode(Release.self, from: data)
        }
    }

    public static func state(_ client: ClientBuild, _ release: Release?) -> UpdateState {
        guard let build = client.build, let release else { return .current }
        if build < release.min { return .required(url: release.url) }
        if build < release.latest { return .available(url: release.url) }
        return .current
    }

    public var state: UpdateState {
        lock.withLock { Updates.state(client, release) }
    }

    /// The newest build there is, as last said.
    public var latest: Int? {
        lock.withLock { release?.latest }
    }

    /// Where a person goes to update, as last said.
    public var url: String? {
        lock.withLock { release?.url }
    }

    /// Called, on no particular thread, whenever `state` changes.
    public func onChange(_ listener: (@Sendable (UpdateState) -> Void)?) {
        lock.withLock { self.listener = listener }
    }

    /// The server said which builds there are: in /api/app-config or in a 426.
    /// Nothing said is not news.
    public func heard(_ next: Release?) {
        guard let next else { return }
        let told: (UpdateState, (@Sendable (UpdateState) -> Void)?)? = lock.withLock {
            guard next != release else { return nil }
            let before = Updates.state(client, release)
            release = next
            if let file, let data = try? JSONEncoder().encode(next) { try? data.write(to: file, options: .atomic) }
            let after = Updates.state(client, next)
            return after == before ? nil : (after, listener)
        }
        if let told { told.1?(told.0) }
    }
}

/// The server no longer answers this build. Thrown in place of the 426, so a caller
/// sees what it sees with no connection: nothing was refused for what it was, and
/// whatever was being sent waits for the update.
public struct OutdatedBuild: Error, Equatable {
    public init() {}
}

/// A 426 says this build is below the cutoff, and what the cutoff is: `updates` hears
/// it, whatever the request was, and the request fails with `OutdatedBuild`.
public struct OutdatedMiddleware: ClientMiddleware {
    public let updates: Updates

    public init(updates: Updates) {
        self.updates = updates
    }

    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard response.status.code == 426, let responseBody else { return (response, responseBody) }
        let data = try await Data(collecting: responseBody, upTo: 1 << 20)
        updates.heard(Release(refusal: data))
        throw OutdatedBuild()
    }
}
