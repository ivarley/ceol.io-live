// The payloads the app keeps (spec 052 Phase 6), one Resource each, by name. A screen
// and the prefetcher ask for the same instance, so one fetch serves both. Every fetch
// honours the offline test hook, as getJSON does.

import CeolAPI
import CeolLogic
import CeolSession
import Foundation

typealias ProfilePayload = Components.Schemas.Profile
typealias SessionTunesRestPayload = Components.Schemas.SessionTunesRemaining

extension AppModel {
    /// The one Resource for a key, made on first use with `fetch`.
    func resource<Value: Codable & Sendable>(_ key: String, fetch: @escaping @MainActor () async throws -> Value) -> Resource<Value> {
        if let r = resources[key] as? Resource<Value> { return r }
        let r = Resource<Value>(key: key) { [weak self] in
            guard let self else { throw URLError(.cancelled) }
            if simulatedOffline { throw URLError(.notConnectedToInternet) }
            return try await fetch()
        }
        resources[key] = r
        return r
    }

    /// Forget every kept payload (signing out): the instances and the files.
    func forgetPayloads() {
        resources = [:]
        PayloadStore.clearAll()
    }

    var home: Resource<HomePayload> {
        resource("home") { [auth] in try await auth.client.getHome().ok.body.json }
    }

    var sessions: Resource<SessionsPayload> {
        resource("sessions") { [auth] in try await auth.client.listSessions().ok.body.json }
    }

    /// The sessions in a place and under it (spec 055): a place page's list.
    func placeSessions(_ slug: String) -> Resource<SessionsPayload> {
        resource("place/\(slug)/sessions") { [auth] in
            try await auth.client.listSessions(query: .init(place: slug)).ok.body.json
        }
    }

    /// What a place's sessions play, best first, with who plays each (spec 062).
    func placeTunes(_ slug: String) -> Resource<PlaceTunesPayload> {
        resource("place/\(slug)/tunes") { [auth] in
            try await auth.client.getPlaceTunes(path: .init(slug: slug), query: .init(limit: 1000, detail: .sessions)).ok.body.json
        }
    }

    var myTunes: Resource<MyTunesPayload> {
        resource("my-tunes") { [auth] in try await auth.client.getMyTunes().ok.body.json }
    }

    /// The most common tunes: a guest's Tunes tab (spec 060).
    var topTunes: Resource<TopTunesPayload> {
        resource("tunes-top") { [auth] in try await auth.client.getTopTunes(query: .init(limit: 100)).ok.body.json }
    }

    var profile: Resource<ProfilePayload> {
        resource("profile") { [auth] in try await auth.profile() }
    }

    func sessionDetail(_ path: String) -> Resource<SessionDetailPayload> {
        resource("session/\(path)/detail") { [auth] in
            try await auth.client.getSessionDetail(path: .init(sessionPath: path)).ok.body.json
        }
    }

    /// The tunes after the detail's first 20.
    func sessionTunesRest(_ path: String) -> Resource<SessionTunesRestPayload> {
        resource("session/\(path)/tunes-rest") { [auth] in
            try await auth.client.getSessionTunesRemaining(path: .init(sessionPath: path)).ok.body.json
        }
    }

    func sessionLogs(_ path: String) -> Resource<SessionLogsPayload> {
        resource("session/\(path)/logs") { [auth] in
            try await auth.client.getSessionLogs(path: .init(sessionPath: path)).ok.body.json
        }
    }

    func sessionPeople(_ path: String) -> Resource<SessionPeoplePayload> {
        resource("session/\(path)/people") { [auth] in
            try await auth.client.getSessionPeople(path: .init(sessionPath: path)).ok.body.json
        }
    }
}

/// Your tunebook as the status filters read it (a session's Tunes tab, a night's log):
/// each tune's status and overrides, and your instruments.
struct Tunebook {
    let entries: [Int: SessionPage.TunebookEntry]
    let instruments: [MyTunesList.Instrument]
}

extension MyTunesPayload {
    var tunebook: Tunebook {
        var entries: [Int: SessionPage.TunebookEntry] = [:]
        for t in tunes {
            entries[t.tuneId] = .init(status: t.learnStatus, instrumentStatus: t.instrumentStatus.additionalProperties)
        }
        return Tunebook(entries: entries, instruments: instruments.map { .init(name: $0.instrument, isAuto: $0.isAuto) })
    }
}
