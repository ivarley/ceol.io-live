// Which build this is and what the server says of builds (Updates.swift).

import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import CeolAPI

private func build(_ n: Int?) -> ClientBuild { ClientBuild(version: "1.1", build: n) }

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [UpdateState] = []
    var states: [UpdateState] { lock.withLock { _states } }
    func append(_ s: UpdateState) { lock.withLock { _states.append(s) } }
}

/// Answers every request with `status` and `body`.
private struct FixedTransport: ClientTransport {
    let status: HTTPResponse.Status
    let body: Data

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(self.body))
    }
}

@Suite("Updates")
struct UpdatesTests {
    @Test("says what it is as the server reads it")
    func header() {
        #expect(build(66).header == "ios/1.1 (build 66)")
        #expect(build(nil).header == "ios/1.1 (build dev)")
        #expect(ClientBuild(platform: "ios", version: "1.0", build: 52).label == "1.0 (52)")
        #expect(build(nil).label == "1.1 (dev)")
    }

    @Test("current, a newer build, and below the cutoff")
    func states() {
        let release = Release(latest: 9, min: 7, url: "https://example.test/update")
        #expect(Updates.state(build(9), release) == .current)
        #expect(Updates.state(build(12), release) == .current)
        #expect(Updates.state(build(8), release) == .available(url: "https://example.test/update"))
        #expect(Updates.state(build(7), release) == .available(url: "https://example.test/update"))
        #expect(Updates.state(build(6), release) == .required(url: "https://example.test/update"))
        #expect(Updates.state(build(6), nil) == .current)
        // No build has gone out yet: nothing to say.
        #expect(Updates.state(build(1), Release(latest: 0, min: 0)) == .current)
    }

    @Test("a development build is never refused and never told to update")
    func development() {
        #expect(Updates.state(build(nil), Release(latest: 9, min: 7)) == .current)
    }

    @Test("tells its listener only when the state changes")
    func listener() {
        let updates = Updates(client: build(6))
        let heard = Heard()
        updates.onChange { heard.append($0) }

        updates.heard(nil)
        updates.heard(Release(latest: 6, min: 0))
        #expect(heard.states.isEmpty)
        updates.heard(Release(latest: 9, min: 0, url: "u"))
        updates.heard(Release(latest: 10, min: 0, url: "u"))
        updates.heard(Release(latest: 10, min: 7, url: "u"))
        updates.heard(Release(latest: 10, min: 0, url: "u"))
        #expect(heard.states == [.available(url: "u"), .required(url: "u"), .available(url: "u")])
        #expect(updates.state == .available(url: "u"))
        #expect(updates.latest == 10)
    }

    @Test("what was heard is kept, and a newer build reading it is no longer refused")
    func kept() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("release-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        Updates(client: build(6), file: file).heard(Release(latest: 9, min: 7, url: "u"))
        // Opened again, with no connection.
        #expect(Updates(client: build(6), file: file).state == .required(url: "u"))
        // The update, opened for the first time.
        #expect(Updates(client: build(9), file: file).state == .current)
    }

    @Test("reads app-config's app and a 426's body")
    func decoding() throws {
        let config = try JSONDecoder().decode(
            Components.Schemas.AppConfig.self,
            from: Data(
                #"""
                {"success": true, "streaming_base_url": "s", "web_base_url": "w", "min_client_version": {},
                 "force_upgrade": true, "client": {"platform": "ios", "version": "1.1"}, "features": {},
                 "app": {"latest": 9, "min": 7, "url": "https://example.test/update"}}
                """#.utf8))
        #expect(Release(config.app) == Release(latest: 9, min: 7, url: "https://example.test/update"))
        #expect(Release(nil) == nil)

        let refusal = Data(
            #"{"success": false, "error": "x", "message": "x", "code": "upgrade_required", "app": {"latest": 9, "min": 7, "url": null}}"#.utf8)
        #expect(Release(refusal: refusal) == Release(latest: 9, min: 7))
        #expect(Release(refusal: Data(#"{"success": false, "error": "x"}"#.utf8)) == nil)
    }

    @Test("a 426 to any request is heard, and fails as no connection does")
    func refused() async throws {
        let refusal = Data(
            #"{"success": false, "error": "too old", "message": "too old", "code": "upgrade_required", "app": {"latest": 9, "min": 7, "url": "u"}}"#.utf8)
        let updates = Updates(client: build(6))
        let client = Client.ceol(
            clientID: updates.client.header, token: { "tok" }, updates: updates,
            transport: FixedTransport(status: .init(code: 426), body: refusal))

        do {
            _ = try await client.getMe()
            Issue.record("a 426 is not an answer")
        } catch let error as ClientError {
            #expect(error.underlyingError is OutdatedBuild)
        }
        #expect(updates.state == .required(url: "u"))
        #expect(updates.url == "u")
    }

    @Test("any other answer says nothing of builds")
    func notRefused() async throws {
        let updates = Updates(client: build(6))
        let body = Data(#"{"success": false, "error": "x", "message": "x", "code": "unauthenticated", "app": {"latest": 9, "min": 7}}"#.utf8)
        let client = Client.ceol(
            clientID: updates.client.header, token: { nil }, updates: updates,
            transport: FixedTransport(status: .unauthorized, body: body))
        _ = try? await client.getMe()
        #expect(updates.state == .current)
    }
}
