// The Sessions tab (plan Phase 3b): the list, a session's page, and a night's log —
// the app's twins of the Svelte /sessions, /sessions/<path> and (read-only, until the
// logger in Phase 5) /sessions/<path>/<date>, from the same payloads.

import CeolAPI
import CeolDesign
import CeolLogic
import CeolSession
import Foundation
import SwiftUI

typealias SessionsPayload = Components.Schemas.SessionsDirectory
typealias SessionDetailPayload = Components.Schemas.SessionDetail
typealias SessionLogsPayload = Components.Schemas.SessionLogs
typealias SessionPeoplePayload = Components.Schemas.SessionPeople
typealias LiveBootstrapPayload = Components.Schemas.LiveBootstrap
typealias SessionTunePayload = Components.Schemas.SessionTune

/// "YYYY-MM-DD" in the device's time zone.
func localToday() -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date())
}

/// The screens a tab's navigation stack can push. Each takes its route as its identity:
/// a stack replaced whole (a night of another session opened from a tune's history,
/// with a session and a night in the same two places) is then a fresh screen, not the
/// old one keeping the log it had already loaded.
struct SessionDestinations: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: Route.self) { route in
            Group {
                switch route {
                case .session(let path, let name): SessionDetailView(path: path, name: name)
                case .night(let id, let title, let highlight): NightView(sessionInstanceID: id, title: title, highlight: highlight)
                case .festival(let slug, let name): FestivalView(slug: slug, name: name)
                case .place(let slug, let name): PlaceView(slug: slug, name: name)
                }
            }
            .id(route)
        }
    }
}

// MARK: - The list

struct SessionsView: View {
    @Environment(AppModel.self) private var model
    private var state: Resource<SessionsPayload> { model.sessions }
    @State private var scope: SessionsRules.Scope = .mine
    @State private var status: SessionsRules.Status = .active
    @State private var search = ""
    @State private var decidedDefault = false
    @State private var sort: SessionsRules.Sort = .name
    @State private var country = ""
    @State private var filtering = false
    @State private var adding = false

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.sessionsPath) {
            Resourced(resource: state) { payload in list(payload) }
                .background(CeolTokens.bgColor)
                .ceolKept(state)
                .ceolRootBar(tr("Sessions"), sharePath: "/sessions")
                .modifier(SessionDestinations())
                .sheet(isPresented: $filtering) {
                    SessionsFilterSheet(
                        scope: $scope, status: $status, sort: $sort, country: $country,
                        // Only countries with sessions under the other choices, so none is empty.
                        countries: SessionsRules.countries((state.value?.sessions ?? []).map(\.entry).filter {
                            SessionsRules.matches($0, scope: scope, status: status, search: search, today: localToday())
                        }),
                        guest: model.isGuest)
                }
                .sheet(isPresented: $adding) {
                    AddSessionView { path, name in
                        model.sessionsPath.append(.session(path: path, name: name))
                        Task { await load() }
                    }
                }
                .task {
                    decideDefault()
                    await state.refresh(ifOlderThan: 20)
                    decideDefault()
                }
        }
    }

    private func load() async {
        await state.refresh()
        decideDefault()
    }

    /// Not a member of anything yet: start on All Active, not an empty list. Decided
    /// on the first list seen, kept or fresh.
    private func decideDefault() {
        guard !decidedDefault, let payload = state.value else { return }
        decidedDefault = true
        if !payload.sessions.contains(where: \.userIsMember) { scope = .all }
    }

    @ViewBuilder private func list(_ payload: SessionsPayload) -> some View {
        let today = localToday()
        let passing = payload.sessions.filter {
            SessionsRules.matches($0.entry, scope: scope, status: status, search: search, today: today)
                && SessionsRules.inCountry($0.entry, country)
        }
        let shown = SessionsRules.sorted(passing.map(\.entry), by: sort) { !passing[$0].activeInstances.isEmpty }
            .map { passing[$0] }
        List {
            VStack(alignment: .leading, spacing: 8) {
                SearchRow(
                    text: $search, prompt: tr("Search by name or location…"), fieldID: "sessions.search",
                    onAdd: { if model.isGuest { model.askToSignIn() } else { adding = true } },
                    addID: "sessions.add", addLabel: tr("Add a session"),
                    onFilter: { filtering = true },
                    filterCount: (scope != (model.isGuest ? .all : .mine) ? 1 : 0) + (status != .active ? 1 : 0) + (sort != .name ? 1 : 0) + (country.isEmpty ? 0 : 1))
                Text(SessionsL10n.sessionsCount(shown.count, scope, status)).font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(CeolTokens.bgColor)
            .listRowSeparator(.hidden)
            ForEach(shown, id: \.sessionId) { s in
                SessionListRow(session: s, viewerCountry: payload.viewerCountry)
            }
            VStack(spacing: 4) {
                if shown.isEmpty { Text("No sessions found.").foregroundStyle(CeolTokens.textMuted) }
                (Text("Don't see your session?\n")
                    + Text("Search all sessions").foregroundStyle(CeolTokens.primary)
                    + Text(" or ")
                    + Text("add it!").foregroundStyle(CeolTokens.primary))
                    .font(.ceol(size: 17))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(CeolTokens.textMuted)
                    .onTapGesture {
                        if scope == .all && status == .all { adding = true } else { scope = .all; status = .all }
                    }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .listRowBackground(CeolTokens.bgColor)
            .listRowSeparator(.hidden)
        }
        .ceolPlainList()
        .refreshable { await load() }
    }
}

/// A session's row in a list of sessions: the directory's, and a place's page. Its
/// name, "On Now" when a night is on, and where it is. A long press offers the town's
/// page (spec 055), except on that place's own page (`scope`).
struct SessionListRow: View {
    @Environment(AppModel.self) private var model
    let session: SessionsPayload.SessionsPayloadPayload
    let viewerCountry: String?
    /// The slug of the place whose page this row is on, if any.
    var scope: String? = nil

    var body: some View {
        let s = session
        ZStack {
            // A festival's row is the festival, not a session (spec 056).
            NavigationLink(value: s.kind == .festival
                ? Route.festival(slug: s.path, name: s.name)
                : Route.session(path: s.path, name: s.name)) { EmptyView() }.opacity(0)
            HStack(spacing: 10) {
                Text(s.name).font(.ceol(size: 19, weight: .medium)).foregroundStyle(CeolTokens.textColor).lineLimit(1)
                Spacer(minLength: 6)
                if s.activeInstances.count > 1, let night = s.activeInstances.first {
                    // Several rooms at once (a festival): the session's screen lists
                    // them by room; picking the first here sent everyone to one room.
                    Button {
                        model.sessionsPath.append(.session(path: night.path ?? s.path, name: s.name))
                    } label: {
                        Pill(text: tr("\(s.activeInstances.count) on now"), style: .filled, color: CeolTokens.primaryFill)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(s.name) has \(s.activeInstances.count) sessions on now: open the list")
                } else if let night = s.activeInstances.first {
                    // As on the web: straight into tonight's log.
                    Button {
                        // A festival row gathers its years' nights: each says whose it is.
                        model.sessionsPath.append(.session(path: night.path ?? s.path, name: s.name))
                        model.sessionsPath.append(.night(id: night.sessionInstanceId, title: tr("\(s.name) · Tonight")))
                    } label: {
                        Pill(text: tr("On Now"), style: .filled, color: CeolTokens.primaryFill)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(s.name) is on now: open tonight's log")
                }
                // On a place's page the place is already said: only the town, and only
                // when it is another one (a region's page).
                let location = Text(scope == nil
                    ? SessionsL10n.location(SessionsRules.locationLabel(
                        city: s.place?.name, state: s.place?.area, country: s.place?.country,
                        viewerCountry: viewerCountry))
                    : (s.place?.slug == scope ? "" : s.place?.name ?? ""))
                    .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted).lineLimit(1)
                location
            }
        }
        // The town's page (spec 055/062) from a long press, not a tap on the town: a
        // tap target inside the row took taps meant for the session (the town's text
        // can reach the middle of the row).
        .contextMenu {
            if let place = linkedPlace {
                Button {
                    model.sessionsPath.append(.place(slug: place.slug, name: place.name))
                } label: {
                    Label(tr("Sessions and tunes: \(place.name)"), systemImage: "mappin.and.ellipse")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if let place = linkedPlace {
                Button(tr("Sessions and tunes: \(place.name)")) {
                    model.sessionsPath.append(.place(slug: place.slug, name: place.name))
                }
            }
        }
        .ceolRow()
    }

    /// The row's town, when it has a page to open that isn't the one the row is on.
    private var linkedPlace: Components.Schemas.Place? {
        guard let place = session.place, place.kind == .place, place.slug != scope else { return nil }
        return place
    }
}

// MARK: - A session

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let path: String
    let name: String

    enum Tab: String, CaseIterable {
        case tunes = "Tunes", logs = "Logs", people = "People"

        var label: String {
            switch self {
            case .tunes: tr("Tunes")
            case .logs: tr("Logs")
            case .people: tr("People")
            }
        }
    }

    // The page's payloads are kept on the phone (Phase 6, Payloads.swift): the detail,
    // the tunes after its first 20, the logs and the people.
    private var state: Resource<SessionDetailPayload> { model.sessionDetail(path) }
    private var rest: Resource<SessionTunesRestPayload> { model.sessionTunesRest(path) }
    private var logs: Resource<SessionLogsPayload> { model.sessionLogs(path) }
    private var people: Resource<SessionPeoplePayload> { model.sessionPeople(path) }
    @State private var tab: Tab = .tunes
    /// The tab and the logs view the first detail seen chose (once).
    @State private var defaultsApplied = false
    @State private var addingNight = false
    @State private var editingRole = false
    @State private var aboutOpen = false
    /// The session's details, folded under its band until tapped (as on the web).
    @State private var infoOpen = false
    // The pinned chrome (spec 052 §B8 Stage 3, as the web's sticky layers): whether the
    // tab strip has scrolled off the top, its height, where each Logs group's header
    // is in the scroll view, and the pinned header's height.
    @State private var tabsPinned = false
    @State private var tabsHeight: CGFloat = 0
    @State private var groupHeaderY: [String: CGFloat] = [:]
    @State private var pinnedHeaderHeight: CGFloat = 0
    @State private var openTune: TuneRef?
    @State private var newNight: NewNight?

    // Each tab's search and filter row, as on the web (SessionPage holds the rules).
    // Tunes: every tune once the rest arrive (the detail carries the first 20), and
    // your tunebook once the status filter asks for it.
    @State private var tuneSearch = ""
    @State private var tuneFilters = SessionPage.Filters()
    @State private var tuneSort = SessionPage.Sort()
    @State private var filteringTunes = false
    @State private var tunebookFailed = false
    /// Tunes whose notes match a search that looks like notes (the server's answer).
    @State private var abcIDs: Set<Int>?
    @State private var addingTune = false
    @State private var addingPerson = false
    @State private var openPerson: PersonRef?
    // Logs: a tune search over what's been logged here, and which nights.
    @State private var logSearch = ""
    @State private var logView = SessionPage.LogView.logged
    @State private var loggedTunes: [SessionPage.LoggedTune]?
    @State private var chosenTune: SessionPage.LoggedTune?
    @State private var tuneNights: LoadState<TuneNights>?
    @State private var filteringLogs = false
    @FocusState private var searchingLogs: Bool
    @FocusState private var searchingTunes: Bool
    @FocusState private var searchingPeople: Bool
    // People.
    @State private var peopleSearch = ""
    @State private var peopleView = SessionPage.PeopleView.members
    @State private var peopleSort = SessionPage.PeopleSort()
    @State private var filteringPeople = false

    /// Every tune, once the rest have arrived: the detail's first 20 and the remainder
    /// (less any the two have in common, when one is older than the other).
    private var allTunes: [SessionTunePayload]? {
        guard let d = state.value else { return nil }
        guard d.hasMoreTunes else { return d.tunes }
        guard let r = rest.value else { return nil }
        var seen = Set(d.tunes.map(\.tuneId))
        return d.tunes + r.tunes.filter { seen.insert($0.tuneId).inserted }
    }

    private var remainingFailed: Bool {
        state.value?.hasMoreTunes == true && rest.value == nil && rest.failure != nil && !rest.refreshing
    }

    /// Your tunebook, for the Tunes tab's status filter, from the kept list.
    private var tunebook: Tunebook? { model.myTunes.value?.tunebook }

    /// Export mode (the web's /sessions/<path>?export=1): this page's own filters, an
    /// export bar in place of the tab bar, and the tab deciding what the file holds.
    private var exporting: Bool { model.exporting == .session(path: path) }

    /// The Tunes tab's rows as filtered and sorted: what the list shows, and what an
    /// export sends, in that order.
    private func shownTunes(_ d: SessionDetailPayload) -> [SessionPage.Row] {
        let all = (allTunes ?? d.tunes).map {
            SessionPage.Tune(tuneID: $0.tuneId, name: $0.tuneName, type: $0.tuneType, playCount: $0.playCount,
                             tunebookCount: $0.tunebookCount ?? 0, attendedPlayCount: $0.attendedPlayCount ?? 0)
        }
        var f = tuneFilters
        f.search = tuneSearch
        return SessionPage.filterAndSortTunes(all, filters: f, sort: tuneSort, status: myStatus, abcIDs: abcIDs)
    }

    /// What the export bar offers on the tab that is up: the tunes, the nights, or
    /// nothing (People).
    private var exportKind: ExportRules.Kind? {
        switch tab {
        case .tunes: .sessionTunes(path: path)
        case .logs: .sessionLogs(path: path)
        case .people: nil
        }
    }

    private var exportIDs: [Int] {
        switch tab {
        case .tunes: state.value.map { shownTunes($0).map(\.tune.tuneID) } ?? []
        case .logs: logs.value.map { filteredGroups($0).flatMap { $0.nights.map(\.sessionInstanceId) } } ?? []
        case .people: []
        }
    }

    private var exportLines: [ExportRules.Line] {
        var f = tuneFilters
        f.search = tuneSearch
        switch tab {
        case .tunes: return ExportRules.sessionTunesLines(filters: f, sort: tuneSort)
        case .logs: return ExportRules.sessionLogsLines(view: logView, tuneName: chosenTune?.name)
        case .people: return []
        }
    }

    /// The nights the chosen tune was played, and where in each ("Set 2, tune 1").
    struct TuneNights {
        let ids: Set<Int>
        let positions: [Int: [String]]
    }

    /// A night just added, to go straight to.
    struct NewNight: Identifiable, Hashable {
        let id: Int
        let title: String
    }

    var body: some View {
        Resourced(resource: state) { d in content(d) }
            .background(CeolTokens.bgColor)
            .ceolKept(state)
            // The web's Share: a link to this page, for someone without the app too.
            .ceolPushedBar(name) { PageMenu(path: "/sessions/\(path)/\(tab.rawValue.lowercased())", subject: name) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if exporting {
                    ExportBar(kind: exportKind, ids: exportIDs, lines: exportLines, onDone: { model.exporting = nil })
                }
            }
            .navigationDestination(item: $newNight) { NightView(sessionInstanceID: $0.id, title: $0.title) }
            .sheet(isPresented: $editingRole) {
                if let p = state.value?.permissions, let relationship = p.relationship {
                    RoleSheet(path: path, relationship: relationship, isAdmin: p.isSessionAdmin) {
                        await load()
                        await people.refresh()
                    }
                }
            }
            .sheet(item: $openTune) { TuneSheet(tune: $0) }
            // A tune tapped mid-search: the keyboard would otherwise stay up under its
            // sheet (as the Tunes tab's list already does).
            .onChange(of: openTune) { _, tune in if tune != nil { searchingTunes = false } }
            .sheet(isPresented: $filteringTunes) {
                SessionTunesFilterSheet(
                    filters: $tuneFilters, sort: $tuneSort,
                    types: Set((allTunes ?? state.value?.tunes ?? []).compactMap(\.tuneType)).sorted(),
                    signedIn: state.value?.permissions.isLoggedIn == true,
                    instruments: (tunebook?.instruments ?? []).map(\.name),
                    tunebookFailed: tunebookFailed)
            }
            .sheet(isPresented: $filteringLogs) {
                SessionTabFilterSheet(
                    label: tr("Show"),
                    options: SessionPage.LogView.options(signedIn: state.value?.permissions.isLoggedIn == true).map { ($0, SessionsL10n.label($0)) },
                    selection: $logView, initial: .logged, oneLine: true)
            }
            .sheet(isPresented: $filteringPeople) {
                SessionPeopleFilterSheet(
                    view: $peopleView, sort: $peopleSort, trackAttendance: state.value?.session.trackAttendance ?? true)
            }
            .sheet(isPresented: $addingTune) {
                AddSessionTuneSheet(path: path, initialQuery: tuneSearch) { _, name in
                    // Searched to the new one, so you see where it landed.
                    tuneSearch = name
                    Task { await load() }
                } onAlready: { id, name, type in
                    openTune = TuneRef(id: id, name: name, type: type, sessionPath: path, statusKnown: false)
                }
            }
            .sheet(item: $openPerson) { ref in
                if let d = state.value, let row = people.value?.people.first(where: { $0.personId == ref.id }) {
                    SessionPersonSheet(
                        path: path, sessionName: d.session.name, row: row,
                        isSessionAdmin: d.permissions.isSessionAdmin, trackAttendance: d.session.trackAttendance
                    ) {
                        await loadPeople()
                    }
                }
            }
            .sheet(isPresented: $addingPerson) {
                AddSessionPersonSheet(path: path, people: people.value?.people ?? []) {
                    Task {
                        await loadPeople()
                        await load()
                    }
                }
            }
            .task(id: "\(tuneSearch)#\(allTunes?.count ?? 0)") { await matchNotation() }
            // The status filter needs your tunebook; a failure turns it off and says so.
            .task(id: tuneFilters.myStatus != .off) { await loadTunebook() }
            .sheet(isPresented: $addingNight) {
                AddNightView(path: path, usualVenue: state.value?.session.locationName) { id, date in
                    newNight = NewNight(id: id, title: "\(name) · \(SessionsL10n.shortDate(date))")
                    Task {
                        await load()
                        await logs.refresh()
                    }
                }
            }
            .task {
                applyDefaults()
                await load(ifOlderThan: 20)
            }
    }

    /// Fetch the detail, then the tunes after its first 20, so the search and filters
    /// cover them all. A kept copy younger than `age` stands.
    private func load(ifOlderThan age: TimeInterval = 0) async {
        await state.refresh(ifOlderThan: age)
        applyDefaults()
        if state.value?.hasMoreTunes == true { await rest.refresh(ifOlderThan: age) }
    }

    /// Once, on the first detail seen (kept or fresh): the tab it opens on, and a
    /// festival's list is its schedule, so hiding the nights with nothing logged yet
    /// would hide the festival (the web defaults it to "all" too).
    private func applyDefaults() {
        guard !defaultsApplied, let d = state.value else { return }
        defaultsApplied = true
        if d.defaultTab == .logs { tab = .logs }
        if d.session.sessionType == "festival" { logView = .all }
        // Opened from the Export chooser: the tab it asked for, over the page's own default.
        if exporting, let wanted = model.exportTab {
            model.exportTab = nil
            tab = wanted == "logs" ? .logs : .tunes
        }
    }

    /// A search that looks like notes asks the server which of the session's tunes have
    /// them (the list carries no notation), after a pause in typing. Name typing costs
    /// nothing; a failure leaves the search to names, as on the web.
    private func matchNotation() async {
        guard !ABCQuery.abcNeedle(tuneSearch).isEmpty, let ids = allTunes?.map(\.tuneId), !ids.isEmpty else {
            abcIDs = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        do {
            let r = try await model.auth.client.filterTunesByAbc(body: .json(.init(q: tuneSearch, tuneIds: ids))).ok.body.json
            if !Task.isCancelled { abcIDs = Set(r.tuneIds) }
        } catch {
            if !Task.isCancelled { abcIDs = nil }
        }
    }

    private func loadTunebook() async {
        guard tuneFilters.myStatus != .off else { return }
        tunebookFailed = false
        if !(await model.myTunes.refresh(ifOlderThan: 60)) {
            tunebookFailed = true
            tuneFilters.myStatus = .off
        }
    }

    private func loadLoggedTunes() async {
        guard loggedTunes == nil else { return }
        do {
            let r = try await model.auth.client.getSessionLoggedTunes(path: .init(sessionPath: path)).ok.body.json
            loggedTunes = r.tunes.map { .init(tuneID: $0.tuneId, name: $0.name, logCount: $0.logCount) }
        } catch {}
    }

    private func choose(_ t: SessionPage.LoggedTune) async {
        chosenTune = t
        logSearch = t.name
        searchingLogs = false
        tuneNights = .loading
        do {
            let r = try await model.auth.client.getSessionTuneLogInstances(
                path: .init(sessionPath: path, tuneId: t.tuneID)).ok.body.json
            guard chosenTune == t else { return }
            var positions: [Int: [String]] = [:]
            for night in r.instances {
                positions[night.sessionInstanceId] = night.positions.map { tr("Set \($0.setNumber), tune \($0.positionInSet)") }
            }
            tuneNights = .loaded(TuneNights(ids: Set(r.sessionInstanceIds), positions: positions))
        } catch {
            if chosenTune == t { tuneNights = .failed(loadFailureMessage(error)) }
        }
    }

    private func loadLogs() async {
        await logs.refresh()
    }

    private func loadPeople() async {
        await people.refresh()
    }

    /// A festival year's other years (spec 056), as the web's year select beside the
    /// name: the year you are on, and a menu of them all, newest first. A year picked
    /// takes this screen's place, so Back still leaves the festival.
    private func yearSwitcher(_ f: Components.Schemas.FestivalBlock) -> some View {
        let current = f.years.first { $0.path == path }
        return Menu {
            ForEach(f.years.reversed(), id: \.sessionId) { y in
                Button {
                    guard y.path != path, let i = model.sessionsPath.lastIndex(of: .session(path: path, name: name)) else { return }
                    model.sessionsPath[i] = .session(path: y.path, name: y.name ?? "\(f.place.name) \(y.year)")
                } label: {
                    if y.path == path { Label(String(y.year), systemImage: "checkmark") } else { Text(String(y.year)) }
                }
                .accessibilityIdentifier("session.year.\(y.year)")
            }
        } label: {
            HStack(spacing: 6) {
                Text(current.map { String($0.year) } ?? tr("Year"))
                    .font(.ceol(size: 15, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(CeolTokens.textColor)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .overlay(Capsule().strokeBorder(Color(red: 0.204, green: 0.208, blue: 0.239), lineWidth: 1))
            .contentShape(Capsule())
        }
        .accessibilityIdentifier("session.year")
        .accessibilityLabel(tr("\(f.place.name): year"))
        .accessibilityValue(current.map { String($0.year) } ?? "")
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func content(_ d: SessionDetailPayload) -> some View {
        // A festival leads with its schedule, called "Sessions" (spec 004, as the web does).
        let festival = d.session.sessionType == "festival"
        let order: [Tab] = festival ? [.logs, .tunes, .people] : [.tunes, .logs, .people]
        let tabs: [Tab] = order.filter { $0 != .people || d.permissions.canViewPeople }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // The session's band, in the style of a night's header: its name and a
                // chevron. The details fold away under it so the tabs sit right below
                // the name; a tap opens them. The web's session page is the same.
                Button { withAnimation(.easeOut(duration: 0.2)) { infoOpen.toggle() } } label: {
                    HStack(spacing: 10) {
                        Text(d.session.name).font(.ceol(size: 24, weight: .semibold, relativeTo: .title2))
                            .foregroundStyle(CeolTokens.textColor)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(CeolTokens.textMuted)
                            .rotationEffect(.degrees(infoOpen ? 90 : 0))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Color(red: 0.11, green: 0.114, blue: 0.133), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(red: 0.204, green: 0.208, blue: 0.239), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.band")
                .accessibilityValue(infoOpen ? "details shown" : "details hidden")
                .accessibilityHint("Shows the session's details")
                .padding(.horizontal, 20)
                if let f = d.festival, f.years.count >= 2 { yearSwitcher(f) }
                if exporting {
                    ExportBanner(
                        label: tr("Exporting \(d.session.name)"),
                        hint: tr("The tab you are on is what gets exported. Tunes exports the repertoire, Logs exports the nights."))
                        { model.exporting = nil }
                }
                if festival {
                    FestivalJoinBanner(
                        path: path, name: d.session.name, belongs: d.permissions.relationship != nil,
                        signedIn: d.permissions.isLoggedIn
                    ) {
                        await load()
                        await people.refresh()
                    }
                    .padding(.horizontal, 20)
                }
                if infoOpen {
                    about(d)
                        .padding(.horizontal, 20)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                // The one thing you came for mid-session: tonight's log.
                ForEach(d.activeInstances, id: \.sessionInstanceId) { night in
                    // At a festival several rooms are on at once, each a night of this
                    // session: the row leads with the room, or it is a column of "On now".
                    let room = night.locationOverride.flatMap { $0.isEmpty ? nil : $0 }
                    let title = room.map { "\(tr("On now")) · \($0)" } ?? tr("On now")
                    NavigationLink(value: Route.night(id: night.sessionInstanceId, title: room ?? tr("\(d.session.name) · Tonight"))) {
                        HStack(spacing: 12) {
                            Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(CeolTokens.primary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).font(.ceol(size: 17, weight: .semibold)).foregroundStyle(CeolTokens.textColor)
                                Text(SessionsL10n.timeRange(start: night.startTime, end: night.endTime))
                                    .font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(CeolTokens.textMuted)
                        }
                        .padding(14)
                        .background(CeolTokens.primaryFill.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CeolTokens.primaryFill, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                }
                if !festival {
                    JoinPrompt(path: path, permissions: d.permissions) {
                        await load()
                        await people.refresh()
                    }
                    .padding(.horizontal, 20)
                }
                VStack(spacing: 0) {
                    tabStrip(tabs, d, festival: festival)
                        // Scrolled off the top, the pinned copy takes over (and speaks for it).
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < 0 } action: { tabsPinned = $0 }
                        .accessibilityHidden(tabsPinned)
                    switch tab {
                    case .tunes: tunes(d)
                    case .logs: logsSection(d)
                    case .people: peopleSection()
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        // The tab strip stays at the top once the band has scrolled away, and under it,
        // on Logs, the header of the day or year you are in: one at a time, the next
        // pushing it up as it arrives, as the web's sticky layers do (spec 052 §B8
        // Stage 3). SwiftUI's own pinned section headers cannot nest, so it is drawn here.
        .overlay(alignment: .top) {
            if tabsPinned {
                ZStack(alignment: .top) {
                    if tab == .logs, let l = logs.value, let pin = pinnedGroup(filteredGroups(l)) {
                        groupHeader(pin.group, festival: l.sessionType == "festival")
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pinnedHeaderHeight = $0 }
                            .padding(.top, tabsHeight)
                            .offset(y: -pin.shift)
                    }
                    tabStrip(tabs, d, festival: festival)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tabsHeight = $0 }
                }
                .clipped()
            }
        }
        .refreshable {
            loggedTunes = nil
            await load()
            if tab == .logs { await loadLogs() }
            if tab == .people { await loadPeople() }
        }
    }

    private func tabStrip(_ tabs: [Tab], _ d: SessionDetailPayload, festival: Bool) -> some View {
        UnderlineTabs(items: tabs.map { ($0, festival && $0 == .logs ? tr("Sessions") : $0.label, count($0, d)) },
                      selection: $tab)
            // Opaque: pinned, the list scrolls under it.
            .background(CeolTokens.bgColor)
    }

    /// The Logs group whose header sits at or above the line under the pinned tab
    /// strip (the last such group is the one you are in), and how far the next
    /// group's header, arriving, has pushed it up.
    private func pinnedGroup(_ groups: [LogGroup]) -> (group: LogGroup, shift: CGFloat)? {
        let line = tabsHeight
        guard let i = groups.lastIndex(where: { (groupHeaderY[$0.key] ?? .infinity) <= line }) else { return nil }
        var shift: CGFloat = 0
        if i + 1 < groups.count, let next = groupHeaderY[groups[i + 1].key] {
            shift = max(0, line + pinnedHeaderHeight - next)
        }
        return (groups[i], shift)
    }

    private func count(_ t: Tab, _ d: SessionDetailPayload) -> Int? {
        switch t {
        case .tunes: d.totalTunesCount
        case .logs: d.totalLogsCount
        case .people: d.totalPeopleCount
        }
    }

    /// The web's info card: your role, then Location, Schedule and About with bold
    /// labels, the about text folded to two lines with "more".
    @ViewBuilder private func about(_ d: SessionDetailPayload) -> some View {
        let s = d.session
        VStack(alignment: .leading, spacing: 10) {
            if let relationship = d.permissions.relationship {
                let role = d.permissions.isSessionAdmin ? SessionsL10n.adminRole : relationship == "visitor" ? tr("Visitor") : tr("Member")
                Button { editingRole = true } label: {
                    Pill(
                        text: role,
                        style: .filled,
                        color: relationship == "visitor" && !d.permissions.isSessionAdmin
                            ? Color(red: 0.55, green: 0.45, blue: 0.15) : CeolTokens.primaryFill,
                        size: 15)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.role")
                .accessibilityLabel("You're \(role)")
            }
            if let venue = s.locationName, !venue.isEmpty {
                labelled(tr("Location:"), venue)
            }
            // The session's town (spec 055): its name, area and country.
            let place = [s.locationStreet, s.place?.name, s.place?.area, s.place?.country]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if !place.isEmpty || s.locationWebsite != nil {
                HStack(spacing: 6) {
                    if !place.isEmpty { Text(place.joined(separator: ", ")).foregroundStyle(CeolTokens.textColor) }
                    if let site = s.locationWebsite, let url = URL(string: site) {
                        if !place.isEmpty { Text("•").foregroundStyle(CeolTokens.textMuted) }
                        Link("Web", destination: url).foregroundStyle(CeolTokens.primary)
                    }
                }
                .font(.ceol(size: 16))
            }
            // The town's page: its other sessions, and what they play (spec 055/062).
            if let town = s.place, town.kind == .place {
                Button(tr("Sessions and tunes: \(town.name)")) {
                    model.sessionsPath.append(.place(slug: town.slug, name: town.name))
                }
                .buttonStyle(.plain)
                .font(.ceol(size: 16)).foregroundStyle(CeolTokens.primary)
                .accessibilityIdentifier("session.place")
            }
            if let schedule = s.recurrenceReadable, !schedule.isEmpty {
                labelled(tr("Schedule:"), schedule)
            }
            if let about = s.comments, !about.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    labelled(tr("About this session:"), about).lineLimit(aboutOpen ? nil : 2)
                    Button(aboutOpen ? "less" : "more …") { aboutOpen.toggle() }
                        .font(.ceol(size: 16)).foregroundStyle(CeolTokens.primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if d.permissions.relationship != nil && !d.permissions.isConfirmed && d.session.showPeopleList {
                Text("A session admin can confirm you to show you who else plays here.")
                    .font(.ceol(size: 13)).foregroundStyle(CeolTokens.textMuted)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CeolTokens.headerBg, in: RoundedRectangle(cornerRadius: 10))
    }

    private func labelled(_ label: String, _ value: String) -> Text {
        (Text(verbatim: "\(label) ").font(.ceol(size: 16, weight: .semibold)) + Text(value).font(.ceol(size: 16)))
            .foregroundStyle(CeolTokens.textColor)
    }

    @ViewBuilder private func tunes(_ d: SessionDetailPayload) -> some View {
        let all = allTunes ?? d.tunes
        let shown = shownTunes(d)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SearchRow(
                    text: $tuneSearch, prompt: tr("Search by name or notes"), fieldID: "session.tunes.search",
                    onAdd: exporting ? nil : d.permissions.isLoggedIn ? {
                        searchingTunes = false
                        addingTune = true
                    } : model.isGuest ? { model.askToSignIn() } : nil,
                    addID: "session.addTune", addLabel: tr("Add a tune to this session"),
                    focused: $searchingTunes,
                    // The keyboard would otherwise stay up over the drawer.
                    onFilter: {
                        searchingTunes = false
                        filteringTunes = true
                    },
                    filterCount: (tuneFilters.active ? 1 : 0) + (tuneSort == .init() ? 0 : 1))
                HStack(spacing: 8) {
                    Text(tunesCountText(shown: shown.count, loaded: all.count, total: d.totalTunesCount))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                    if remainingFailed {
                        Button("Retry") { Task { await rest.refresh() } }
                            .font(.ceol(size: 15)).foregroundStyle(CeolTokens.primary)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Hairline()
            ForEach(shown, id: \.tune.tuneID) { row in
                let t = row.tune
                Button {
                    openTune = TuneRef(id: t.tuneID, name: t.name, type: t.type, sessionPath: path, statusKnown: false)
                } label: {
                    HStack(spacing: 8) {
                        // My tunebook on: each tune's status (none for one not on your list).
                        if let status = myStatus?(t.tuneID) {
                            if status == SessionPage.MyStatus.notOnList.rawValue {
                                Color.clear.frame(width: 20, height: 1).accessibilityHidden(true)
                            } else {
                                StatusGlyph(status: status)
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name).font(.ceol(size: 19, weight: .medium)).foregroundStyle(CeolTokens.textColor).lineLimit(1)
                            // Here for its notes, not its name: say so.
                            if row.abcOnly { Text("♪ notes match").font(.ceol(size: 12)).foregroundStyle(CeolTokens.warning) }
                        }
                        Spacer(minLength: 6)
                        if let type = t.type { TypeChip(label: type, size: 15) }
                        // Filtered to nights you were there, the count is those plays.
                        CountBox(count: tuneFilters.attended ? t.attendedPlayCount : t.playCount)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.tune")
                Hairline()
            }
            if shown.isEmpty && !tuneSearch.isEmpty {
                Text("No tunes found matching \"\(tuneSearch)\"")
                    .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                    .frame(maxWidth: .infinity)
                    .padding(24)
            }
        }
    }

    /// The People tab with no one under the filter.
    private var noPeople: String {
        switch peopleView {
        case .members: tr("No members.")
        case .visitors: tr("No visitors.")
        case .archived: tr("No archived.")
        }
    }

    /// Your status for a tune, under the filter's instrument; nil until your tunebook loads.
    private var myStatus: ((Int) -> String)? {
        guard tuneFilters.myStatus != .off, let tunebook else { return nil }
        let scope = tuneFilters.myStatusInstrument
        return { SessionPage.resolveStatus(tunebook.entries[$0], instruments: tunebook.instruments, scope: scope) }
    }

    private func tunesCountText(shown: Int, loaded: Int, total: Int) -> String {
        if tuneFilters.myStatus != .off && tunebook == nil && !tunebookFailed { return tr("Loading your tunebook…") }
        if remainingFailed { return tr("Showing \(shown) of the first \(loaded) of \(total) tunes") }
        if allTunes == nil && loaded < total { return tr("Loading all tunes… (\(loaded)/\(total))") }
        return SessionsL10n.resultsCount(shown, loaded)
    }

    @ViewBuilder private func logsSection(_ d: SessionDetailPayload) -> some View {
        Group {
            if let l = logs.value {
                logsBody(d, l)
            } else if let message = logs.failure, !logs.refreshing {
                VStack(spacing: 8) {
                    Text(message).foregroundStyle(CeolTokens.textMuted)
                    Button("Retry") { Task { await loadLogs() } }
                }
                .padding(24)
            } else {
                ProgressView().padding(24)
            }
        }
        .task { await logs.refresh(ifOlderThan: 20) }
    }

    @ViewBuilder private func logsBody(_ d: SessionDetailPayload, _ l: SessionLogsPayload) -> some View {
        Group {
            let years = filteredGroups(l)
            let festival = l.sessionType == "festival"
            VStack(alignment: .leading, spacing: 0) {
                logsSearch(d)
                Hairline()
                if years.isEmpty && (chosenTune == nil || tuneNights?.value != nil) {
                    Text(chosenTune == nil && logView != .all
                         ? (logView == .attended ? tr("No attended nights.") : tr("No logged nights."))
                         : tr("No nights found."))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(24)
                }
                ForEach(years, id: \.key) { group in
                    groupHeader(group, festival: festival)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { groupHeaderY[group.key] = $0 }
                    ForEach(group.nights, id: \.sessionInstanceId) { night in
                        // At a festival a night is named by its session (the room, the leader),
                        // and its day is the group's header; elsewhere the date names it.
                        let title = festival
                            ? (night.locationOverride ?? d.session.locationName ?? tr("Session"))
                            : longDay(night.date)
                        NavigationLink(value: Route.night(
                            id: night.sessionInstanceId,
                            title: festival ? title : "\(d.session.name) · \(SessionsL10n.shortDate(night.date))")) {
                            HStack(spacing: 14) {
                                if !festival {
                                    DateBlock(weekday: SessionsL10n.weekdayShort(night.date), day: HomeRules.dayOfMonth(night.date),
                                              color: CeolTokens.textMuted)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    // A cancelled night is struck through and says so beneath
                                    // (a line alone can pass for a rendering fault), as on the web.
                                    let cancelled = night.isCancelled ?? false
                                    Text(title).font(.ceol(size: 18, weight: .medium))
                                        .foregroundStyle(CeolTokens.primary)
                                        .strikethrough(cancelled)
                                    Text([cancelled ? tr("Cancelled") : "",
                                          SessionsL10n.timeRange(start: night.startTime, end: night.endTime),
                                          night.tuneCount == 1 ? tr("1 tune logged") : tr("\(night.tuneCount) tunes logged")]
                                        .filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.ceol(size: 14)).foregroundStyle(cancelled ? CeolTokens.errorText : CeolTokens.textMuted)
                                    // Searched for a tune: where it came round that night.
                                    if let spots = tuneNights?.value?.positions[night.sessionInstanceId], !spots.isEmpty {
                                        Text(spots.joined(separator: " · ")).font(.ceol(size: 14))
                                            .foregroundStyle(CeolTokens.textColor)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(title), \(night.tuneCount) tunes")
                        Hairline()
                    }
                }
            }
        }
    }

    typealias LogNight = Components.Schemas.SessionLogNight
    typealias LogGroup = (key: String, title: String, nights: [LogNight])

    /// A group's header: the day (a festival) or the year, and how many nights.
    private func groupHeader(_ group: LogGroup, festival: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(group.title).font(.ceol(size: festival ? 20 : 24, weight: .semibold, relativeTo: .title2))
                    .foregroundStyle(CeolTokens.textColor)
                let n = group.nights.count
                Text(festival ? (n == 1 ? tr("1 session") : tr("\(n) sessions"))
                              : (n == 1 ? tr("1 log") : tr("\(n) logs"))).font(.ceol(size: 16))
                    .foregroundStyle(CeolTokens.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            Hairline()
        }
        .background(CeolTokens.bgColor)
    }

    /// The groups left after the filter, each with its nights; a group left empty goes.
    /// A session's nights are grouped by year, newest first; a festival's by day,
    /// earliest first ("Friday, October 23"), as the web groups them.
    private func filteredGroups(_ l: SessionLogsPayload) -> [LogGroup] {
        // Searched for a tune: its nights, whatever the filter (they are all logged ones).
        let ids: Set<Int>? = chosenTune == nil ? nil : tuneNights?.value?.ids ?? []
        let festival = l.sessionType == "festival"
        let groups: [LogGroup] = festival
            ? l.sortedDays.map { ($0, festivalDay($0), l.instancesByDay.additionalProperties[$0] ?? []) }
            : l.sortedYears.map { (String($0), String($0), l.instancesByYear.additionalProperties[String($0)] ?? []) }
        return groups.compactMap { group in
            let kept = group.nights.filter {
                SessionPage.keepInstance(tuneCount: $0.tuneCount, attended: $0.attended ?? false, view: logView,
                                         tuneInstanceIDs: ids, id: $0.sessionInstanceId)
            }
            return kept.isEmpty ? nil : (group.key, group.title, kept)
        }
    }

    /// The Logs tab's row: search for a tune to see the nights it was played, the
    /// filter (logged, attended or all), and + to add a night.
    @ViewBuilder private func logsSearch(_ d: SessionDetailPayload) -> some View {
        let suggestions = chosenTune == nil ? SessionPage.matchLoggedTunes(loggedTunes ?? [], query: logSearch) : []
        VStack(alignment: .leading, spacing: 8) {
            SearchRow(
                text: $logSearch, prompt: tr("Search for a tune"), fieldID: "logs.search",
                onAdd: exporting ? nil : d.permissions.isLoggedIn ? { addingNight = true } : model.isGuest ? { model.askToSignIn() } : nil,
                addID: "session.addNight", addLabel: tr("Add a night"),
                focused: $searchingLogs,
                onFilter: {
                    searchingLogs = false
                    filteringLogs = true
                },
                // Counted against the default: "all" for a festival, "logged" otherwise.
                filterCount: logView == (d.session.sessionType == "festival" ? .all : .logged) ? 0 : 1)
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.tuneID) { t in
                        Button { Task { await choose(t) } } label: {
                            HStack {
                                Text(t.name).font(.ceol(size: 17)).foregroundStyle(CeolTokens.textColor).lineLimit(1)
                                Spacer()
                                Text("\(t.logCount)").font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("logs.suggestion")
                        .accessibilityLabel("\(t.name), \(t.logCount) nights")
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(CeolTokens.borderColor, lineWidth: 1))
            } else if chosenTune == nil && loggedTunes != nil && !logSearch.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("No tune by that name has been logged here.")
                    .font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
            }
            if let t = chosenTune {
                switch tuneNights {
                case .failed(let message):
                    HStack {
                        Text(message).font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
                        Button("Retry") { Task { await choose(t) } }.font(.ceol(size: 14))
                    }
                case .loaded(let n):
                    Text(n.ids.count == 1 ? tr("1 night with \(t.name)") : tr("\(n.ids.count) nights with \(t.name)"))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                default:
                    ProgressView()
                }
            }
        }
        .padding(16)
        // The tunes logged here, fetched once you start a search.
        .task(id: searchingLogs || !logSearch.isEmpty) {
            if searchingLogs || !logSearch.isEmpty { await loadLoggedTunes() }
        }
        .onChange(of: logSearch) { _, q in
            // Typing past the chosen tune starts a new search.
            if let t = chosenTune, q != t.name {
                chosenTune = nil
                tuneNights = nil
            }
        }
    }

    @ViewBuilder private func peopleSection() -> some View {
        Group {
            if let p = people.value {
                peopleBody(p)
            } else if let message = people.failure, !people.refreshing {
                VStack(spacing: 8) {
                    Text(message).foregroundStyle(CeolTokens.textMuted)
                    Button("Retry") { Task { await loadPeople() } }
                }
                .padding(24)
            } else {
                ProgressView().padding(24)
            }
        }
        .task { await people.refresh(ifOlderThan: 20) }
    }

    @ViewBuilder private func peopleBody(_ p: SessionPeoplePayload) -> some View {
        Group {
            let trackAttendance = state.value?.session.trackAttendance ?? true
            // Without attendance the only order is the name (as on the web).
            let sort = trackAttendance ? peopleSort : SessionPage.PeopleSort(mode: .name)
            let rows = p.people.map {
                SessionPage.Person(name: "\($0.firstName) \($0.lastName)", instruments: $0.instruments,
                                   relationship: $0.relationship, archived: $0.archived ?? false,
                                   recentAttendanceCount: $0.recentAttendanceCount ?? 0,
                                   attendanceCount: $0.attendanceCount ?? 0, lastAttended: $0.lastAttended)
            }
            let shown = SessionPage.sortPeople(
                rows, SessionPage.filterPeople(rows, view: peopleView, search: peopleSearch), by: sort
            ).map { p.people[$0] }
            let filterCount = (peopleView == .members ? 0 : 1) + (trackAttendance && peopleSort != .init() ? 1 : 0)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    SearchRow(
                        text: $peopleSearch, prompt: tr("Search people…"), fieldID: "people.search",
                        onAdd: exporting ? nil : {
                            searchingPeople = false
                            addingPerson = true
                        },
                        addID: "session.addPerson", addLabel: tr("Add someone to this session"),
                        focused: $searchingPeople,
                        onFilter: {
                            searchingPeople = false
                            filteringPeople = true
                        },
                        filterCount: filterCount)
                    Text(shown.count == 1 ? tr("1 person") : tr("\(shown.count) people"))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Hairline()
                ForEach(shown, id: \.personId) { person in
                    Button { openPerson = PersonRef(id: person.personId) } label: {
                        PersonRow(person: person, trackAttendance: trackAttendance, showLastHere: sort.mode == .last)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(person.hasUserAccount == true ? Text("On Ceol") : Text("Not on Ceol"))
                    .accessibilityIdentifier("session.person")
                    Hairline()
                }
                if shown.isEmpty {
                    Text(peopleSearch.isEmpty ? noPeople : tr("No one found."))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(24)
                }
            }
        }
    }
}

/// A festival day's header, "Friday, October 23" from "2026-10-23" (in Irish, the
/// language's own order: "Dé hAoine 23 Deireadh Fómhair").
func festivalDay(_ date: String) -> String {
    dayHeader(date, english: "EEEE, MMMM d", template: "EEEEMMMMd")
}

/// "Tuesday, Jan 27" from "2026-01-27".
func longDay(_ date: String) -> String {
    dayHeader(date, english: "EEEE, MMM d", template: "EEEEMMMd")
}

private func dayHeader(_ date: String, english: String, template: String) -> String {
    let parse = DateFormatter()
    parse.locale = Locale(identifier: "en_US_POSIX")
    parse.dateFormat = "yyyy-MM-dd"
    guard let d = parse.date(from: date) else { return date }
    let out = DateFormatter()
    if AppLanguage.code == "ga" {
        out.locale = AppLanguage.locale
        out.setLocalizedDateFormatFromTemplate(template)
    } else {
        out.locale = Locale(identifier: "en_US_POSIX")
        out.dateFormat = english
    }
    return out.string(from: d)
}

private struct PersonRow: View {
    let person: SessionPeoplePayload.PeoplePayloadPayload
    let trackAttendance: Bool
    /// Sorted by the last night, the row says which night it was (else how many).
    let showLastHere: Bool

    private var onCeol: Bool { person.hasUserAccount == true }

    var body: some View {
        HStack(spacing: 12) {
            // Coloured when they're on Ceol, as on the web: only they can be confirmed,
            // or have tunes in common with you.
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(onCeol ? CeolTokens.primary : CeolTokens.textMuted.opacity(0.6))
                // Said after the name, as the row's value (see peopleSection).
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.displayName).font(.ceol(size: 18, weight: .medium)).foregroundStyle(CeolTokens.textColor)
                if !person.instruments.isEmpty {
                    Text(person.instruments.map(SessionsL10n.instrument).joined(separator: ", ")).font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
                }
            }
            Spacer()
            // A search reaches everyone, so say who's a visitor or has gone.
            if person.archived == true {
                Pill(text: tr("Archived"), size: 12)
            } else if person.relationship == "visitor" {
                Pill(text: tr("Visitor"), style: .filled, color: Color(red: 0.55, green: 0.45, blue: 0.15), size: 12)
            }
            if person.isAdmin { Pill(text: SessionsL10n.adminRole, style: .filled, color: CeolTokens.primaryFill, size: 12) }
            if trackAttendance {
                if showLastHere {
                    Text(person.lastAttended.map { SessionsL10n.shortDate($0) } ?? "—")
                        .font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
                        .accessibilityLabel(Text("Last here"))
                } else {
                    Text("\(person.attendanceCount ?? 0)")
                        .font(.ceol(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(CeolTokens.textMuted)
                        .frame(minWidth: 26)
                        .padding(.vertical, 3)
                        .background(CeolTokens.borderColor.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityLabel(Text("Nights attended: \(person.attendanceCount ?? 0)"))
                }
            }
        }
    }
}

// MARK: - A night

/// A night's log, live: its sets as the referee has them, kept current by the stream
/// (NightModel), with the connection's state in the header. Ordered and split by the
/// rules the live logger uses (CeolLogic.LogState). "Edit" turns it into the logger
/// (NightEditing.swift).
struct NightView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let sessionInstanceID: Int
    let title: String
    /// A record to scroll to and flash once the log is here (a link's ?highlight=).
    var highlight: RecordID? = nil
    @State private var highlighted = false
    /// The linked record's row, in the log's scroll space, for centring it.
    @State private var highlightFrame: CGRect?
    @State private var model: NightModel?
    @State private var deepSearching = false
    @FocusState private var composerFocused: Bool
    @State private var infoTune: TuneRef?
    @State private var assigning = false
    @State private var showingDetails = false
    @State private var managingAttendance = false
    @State private var openTray: RecordID?
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var scrollGeometry = ScrollGeometry(
        contentOffset: .zero, contentSize: .zero, contentInsets: .init(), containerSize: .zero)
    // Finding a tune (spec 052 Phase 7), as the web logger's pull-down filter and its
    // ★ highlight: the search row sits under the pinned header, scrolled just out of
    // sight until the log is pulled down; the tunebook filter is remembered on the phone.
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var filtering = false
    @AppStorage("night.myStatus") private var myStatusRaw = ""
    @AppStorage("night.myStatusInstrument") private var myStatusInstrument = "all"
    @State private var searchRowHeight: CGFloat = 0
    // The menu's actions.
    @State private var confirmComplete = false
    @State private var confirmReopen = false
    @State private var showingRecordings = false
    @State private var settingListStatus = false
    @State private var actionFailure: String?
    /// Joined the festival from this night's banner: it goes until the next bootstrap says so.
    @State private var joinedHere = false

    private var myStatus: SessionPage.MyStatus { SessionPage.MyStatus(rawValue: myStatusRaw) ?? .off }
    /// The linked record has arrived in the log (and so has a row to scroll to).
    private var highlightReady: Bool {
        guard let highlight, let records = model?.log?.records else { return false }
        return records.contains { $0.recordID == highlight }
    }

    /// Scroll so the linked row sits in the middle of the visible log (the web's
    /// scrollIntoView block: center).
    private func centreHighlight() {
        guard let f = highlightFrame else { return }
        let g = scrollGeometry
        let centre = (g.contentInsets.top + g.containerSize.height - g.contentInsets.bottom) / 2
        let maxY = max(0, g.contentSize.height - g.containerSize.height + g.contentInsets.bottom)
        let y = min(max(g.contentOffset.y + f.midY - centre, -g.contentInsets.top), maxY)
        withAnimation(.easeOut(duration: 0.3)) { scroll.scrollTo(y: y) }
    }
    private var tunebook: Tunebook? { app.myTunes.value?.tunebook }
    private var tunebookFailed: Bool { app.myTunes.value == nil && app.myTunes.failure != nil && !app.myTunes.refreshing }

    /// Your status for a tune under the filter's instrument; nil with the filter off, or
    /// until your tunebook is here.
    private var statusOf: ((Int) -> String)? {
        guard !app.isGuest, myStatus != .off, let tunebook else { return nil }
        let scope = myStatusInstrument
        return { SessionPage.resolveStatus(tunebook.entries[$0], instruments: tunebook.instruments, scope: scope) }
    }

    /// The status the log is narrowed to; "Show my status" narrows nothing.
    private var filterStatus: String? {
        switch myStatus {
        case .off, .all: nil
        default: statusOf == nil ? nil : myStatus.rawValue
        }
    }

    /// The recorder is listening for this night: its strip across the bottom says so.
    private var listeningHere: Bool { app.recorder?.logsTo?.instanceID == sessionInstanceID }

    /// The top bar: Done while editing or selecting, and the "⋯" menu, which holds the rest.
    @ViewBuilder private var nightActions: some View {
        HStack(spacing: 14) {
            if let model, model.log != nil, !deepSearching {
                if model.selecting {
                    Button("Done") { model.setSelecting(false) }
                        .font(.ceol(size: 16, weight: .semibold))
                        .accessibilityIdentifier("select.done")
                } else if model.editing {
                    Button("Done") { finishEditing() }
                        .font(.ceol(size: 16, weight: .semibold))
                        .accessibilityIdentifier("night.done")
                }
                nightMenu(model)
            }
        }
    }

    /// "If you're looking for some other ability, it's probably here."
    private func nightMenu(_ model: NightModel) -> some View {
        let complete = model.log?.meta["log_complete"] == true
        // A guest reads the log, and logs nothing (spec 060).
        let canLog = !app.isGuest && model.status != .finished && !complete
        return Menu {
            SignInMenuItem()
            if canLog {
                if model.editing {
                    if !model.selecting {
                        Button {
                            model.setSelecting(true)
                            composerFocused = false
                        } label: { Label("Select", systemImage: "checkmark.circle") }
                            .accessibilityIdentifier("night.select")
                    }
                } else {
                    Button { model.setEditing(true) } label: { Label("Edit log", systemImage: "pencil") }
                        .accessibilityIdentifier("night.edit")
                    if !listeningHere {
                        Button { app.openListen(logging: (sessionInstanceID, title)) } label: {
                            Label { Text("Listen and log") } icon: { Image("TabListen").renderingMode(.template) }
                        }
                        .accessibilityIdentifier("night.record")
                    }
                }
            }
            Button { showingDetails = true } label: { Label("Log details", systemImage: "info.circle") }
                .accessibilityIdentifier("night.details")
            if app.isGuest {
                // nothing to mark: a guest changes nothing
            } else if complete {
                Button { confirmReopen = true } label: { Label("Re-open log", systemImage: "lock.open") }
                    .accessibilityIdentifier("night.reopen")
            } else if model.status != .finished {
                Button { confirmComplete = true } label: { Label("Mark complete", systemImage: "checkmark.seal") }
                    .accessibilityIdentifier("night.complete")
            }
            if model.night?["can_manage_recordings"]?.boolValue == true {
                Button { showingRecordings = true } label: { Label("Recordings", systemImage: "waveform") }
                    .accessibilityIdentifier("night.recordings")
            }
            if let night = model.night, let path = night["session_path"]?.stringValue {
                // A night's page is its date — or its id when other nights of the session
                // share the date (a festival's rooms), since the date URL would send
                // whoever scans the code to whichever room has the lowest id.
                let url = app.webURL(HomeRules.nightPath(
                    sessionPath: path, date: night["instance_date"]?.stringValue, id: sessionInstanceID,
                    multipleOnDate: night["multiple_on_date"]?.boolValue ?? false))
                Divider()
                Button {
                    app.sharing = app.shareOverride ?? ShareTarget(
                        url: url, title: "\(night["session_name"]?.stringValue ?? ""), \(night["session_date"]?.stringValue ?? "")")
                } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("share")
                ReportButton(url: url)
            } else {
                Divider()
                ReportButton(url: nil)
            }
        } label: {
            MoreTapTarget()
        }
        .ceolMoreIcon()
        .accessibilityLabel("More")
        .accessibilityIdentifier("night.menu")
    }

    var body: some View {
        Group {
            if let model, let log = model.log, let night = model.night {
                content(log, night, model)
            } else if let error = model?.loadError {
                ContentUnavailableView {
                    Label("Couldn't load this", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await model?.start() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(CeolTokens.bgColor)
        .ceolPushedBar(title) { nightActions }
        .task {
            // the recorder may already have this night open: the same model, so a tune
            // "this is it" logs shows here even with no connection
            if model == nil { model = app.openNight(sessionInstanceID) }
        }
        .onDisappear {
            if let model {
                app.closeNight(model)
                self.model = nil
            }
        }
        // The tunebook filter needs your tunebook: fetched when it's asked for, kept after.
        .task(id: myStatusRaw) {
            if myStatus != .off { await app.myTunes.refresh(ifOlderThan: 60) }
        }
        .sheet(item: $infoTune) { TuneSheet(tune: $0) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let model, model.editing, let log = model.log {
                VStack(spacing: 6) {
                    if let recorder = app.recorder { RecorderBar(recorder: recorder) }
                    if model.player.isPlaying {
                        PlayerBar(player: model.player, name: playingName(model)).padding(.horizontal, 16)
                    }
                    LogToasts(model: model)
                    if model.selecting {
                        SelectionBar(
                            model: model, trackStarters: trackStarters(model.night), onAssign: { assigning = true },
                            statusOf: tunebook.map { tb in { SessionPage.resolveStatus(tb.entries[$0], instruments: tb.instruments, scope: "all") } },
                            onListStatus: { settingListStatus = true })
                    } else {
                        LogComposer(
                            model: model, endIsOpen: !(log.ordered.last?.isBreak ?? true),
                            focused: $composerFocused, onDone: finishEditing, onDeepSearch: { deepSearching = true })
                    }
                }
            }
        }
        .onChange(of: model?.revealCursor) { _, _ in
            // Keep the insertion point in view, just above the composer. A beat later, so
            // the row just logged (and the composer) have taken their places.
            guard let model, model.editing, model.selected == nil else { return }
            let key = LogState.seamKey(for: model.cursor)
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(id: seamScrollID(key), anchor: .bottom) }
            }
        }
        .onChange(of: highlightReady, initial: true) { _, ready in
            // The linked record is on screen (spec 052 A7, as the web's highlightFromUrl):
            // scroll to it and flash it, once, a beat after the search row has tucked
            // itself away so that scroll doesn't take this one's place.
            guard ready, let highlight, !highlighted else { return }
            highlighted = true
            // In two moves: the scroll by id only brings the row into view (at the
            // bottom, when it was below), and the rows are still sliding into place; once
            // they have settled, the row's measured frame centres it.
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                scroll.scrollTo(id: rowScrollID(highlight), anchor: .center)
                try? await Task.sleep(for: .milliseconds(500))
                centreHighlight()
                try? await Task.sleep(for: .milliseconds(300))
                model?.highlight(highlight)
            }
        }
        .onChange(of: model?.selected) { _, id in
            // A selected row's actions sit under it: lower the keyboard and bring the row
            // into view so they aren't hidden behind the composer.
            guard let id else { return }
            composerFocused = false
            withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(id: rowScrollID(id), anchor: .center) }
        }
        .onChange(of: model?.selecting) { _, on in
            // Selecting needs your tunebook for "By status" and "My list".
            if on == true { Task { await app.myTunes.refresh(ifOlderThan: 60) } }
        }
        .sheet(isPresented: Binding(get: { model?.review != nil }, set: { if !$0 { model?.review = nil } })) {
            if let items = model?.review { ReviewSheet(items: items) }
        }
        // Deep search: the same sheet as adding a tune to a session or to your list.
        .sheet(isPresented: $deepSearching) {
            if let model {
                DeepSearchSheet(
                    model: model, initialQuery: model.composer.text,
                    preferType: Composer.setTuneType(model.cursorSegment),
                    onClose: { deepSearching = false }
                ) { payload in
                    if model.composer.editingID != nil {
                        // Searching while editing a logged tune: the pick relinks it.
                        model.composer.relink(to: payload)
                    } else {
                        model.composer.text = ""
                        model.logTune(payload)
                    }
                }
                .ceolDrawer(interactive: false)
            }
        }
        .sheet(isPresented: $showingDetails) {
            if let model { LogDetailsSheet(model: model) { managingAttendance = true } }
        }
        .sheet(isPresented: $managingAttendance) {
            if let model { PersonPicker(model: model, mode: .attendance) }
        }
        .sheet(isPresented: $assigning) {
            if let model {
                PersonPicker(model: model, mode: .assign)
            }
        }
        .sheet(isPresented: $filtering) {
            NightFilterSheet(
                status: Binding(get: { myStatus }, set: { myStatusRaw = $0.rawValue }),
                instrument: $myStatusInstrument,
                instruments: (tunebook?.instruments ?? []).map(\.name),
                tunebookFailed: tunebookFailed)
        }
        .sheet(isPresented: $showingRecordings) {
            NightRecordingsSheet(instanceID: sessionInstanceID)
        }
        .sheet(isPresented: $settingListStatus) {
            if let model {
                ListStatusSheet(
                    count: model.picked.count, instruments: (tunebook?.instruments ?? []).map(\.name),
                    loaded: tunebook != nil, failed: tunebookFailed
                ) { status, scope in
                    Task { await applyListStatus(model, status, scope: scope) }
                }
            }
        }
        .confirmationDialog("Mark this session log as completely logged?", isPresented: $confirmComplete, titleVisibility: .visible) {
            Button("Mark complete") { Task { actionFailure = await model?.markComplete() } }
        } message: {
            Text("This hides the editing controls.")
        }
        .confirmationDialog("Re-open this session log for editing?", isPresented: $confirmReopen, titleVisibility: .visible) {
            Button("Re-open log") { Task { actionFailure = await model?.reopen() } }
        }
        .alert("That didn't work", isPresented: Binding(get: { actionFailure != nil }, set: { if !$0 { actionFailure = nil } })) {
            Button("OK") {}
        } message: {
            Text(actionFailure ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model?.resume() } }
        }
    }

    @ViewBuilder private func content(_ log: LiveLog, _ b: JSONValue, _ model: NightModel) -> some View {
        let sets = LogState.segmentByBreaks(log.ordered)
        let tuneCount = sets.reduce(0) { $0 + $1.tunes.count }
        // As the web logger: starters only where the session tracks them, which needs
        // attendance too (spec 039). An older server doesn't say: on, as the web's default.
        let trackStarters = (b["track_set_starters"]?.boolValue ?? true) && (b["track_attendance"]?.boolValue ?? true)
        let notes = log.meta["notes"]?.stringValue ?? ""
        let timeZone = b["timezone"]?.stringValue.flatMap(TimeZone.init(identifier:))
        let complete = log.meta["log_complete"] == true
        let finding = !model.editing && (!search.trimmingCharacters(in: .whitespaces).isEmpty || myStatus != .off)
        let shown = model.editing ? sets : NightFinding.filterSets(sets, query: search, status: filterStatus, statusOf: { statusOf?($0) })
        VStack(spacing: 0) {
            // The web's night header, pinned: the session, the date and a tally, the
            // notes, and how the connection is.
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(b["session_name"]?.stringValue ?? "").font(.ceol(size: 24, weight: .semibold, relativeTo: .title2))
                        .foregroundStyle(CeolTokens.textColor)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    PresenceAvatars(roster: model.roster)
                    LiveStatusPill(status: model.status)
                }
                if let name = log.meta["instance_name"]?.stringValue, !name.isEmpty {
                    Text(name).font(.ceol(size: 15, weight: .semibold)).foregroundStyle(CeolTokens.textColor).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline) {
                    // Called off: the date struck through, the word beside it (as on the web).
                    let cancelled = log.meta["is_cancelled"] == true
                    (Text(log.meta["session_date"]?.stringValue ?? "").strikethrough(cancelled)
                     + Text(cancelled ? " " + tr("Cancelled") : "").foregroundStyle(CeolTokens.errorText).fontWeight(.semibold)
                     + Text(tuneCount == 0 ? "" : " · " + tally(tunes: tuneCount, sets: sets.count)))
                        .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                    Spacer(minLength: 4)
                    // Tap the header for the log's details, as on the web (spec 052 §B15).
                    Button { showingDetails = true } label: {
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CeolTokens.textMuted)
                            .frame(width: 32, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Log details")
                    .accessibilityIdentifier("night.header")
                }
                if !notes.isEmpty {
                    Text(notes).font(.ceolItalic(size: 15)).foregroundStyle(CeolTokens.textMuted).lineLimit(1)
                }
                if !model.editing && model.queuedCount > 0 { QueuedBanner(model: model).padding(.top, 4) }
                if AppModel.testHooks {
                    Toggle("Simulate offline", isOn: Binding(get: { app.simulatedOffline }, set: { model.setSimulatedOffline($0) }))
                        .font(.ceol(size: 13)).foregroundStyle(CeolTokens.textMuted)
                        .accessibilityIdentifier("debug.offline")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CeolTokens.headerBg.opacity(0.5))
            .contentShape(Rectangle())
            .onTapGesture { showingDetails = true }
            // A festival night asks whoever doesn't belong to the festival yet (spec 056).
            if b["session_type"]?.stringValue == "festival", let path = b["session_path"]?.stringValue {
                FestivalJoinBanner(
                    path: path, name: b["session_name"]?.stringValue ?? "",
                    belongs: joinedHere || (b["viewer_is_member"]?.boolValue ?? true),
                    signedIn: b["can_edit"]?.boolValue ?? false
                ) { joinedHere = true }
                .padding(.horizontal, 20).padding(.top, 10)
            }
            if finding {
                // What the log is narrowed to, and how much of it that is.
                NightPills(
                    search: search, status: myStatus, instrument: myStatusInstrument,
                    scoped: (tunebook?.instruments.count ?? 0) >= 2,
                    tunebookLoaded: tunebook != nil, tunebookFailed: tunebookFailed,
                    shown: shown.count, total: sets.count,
                    onClearSearch: { search = "" },
                    onClearStatus: {
                        myStatusRaw = ""
                        myStatusInstrument = "all"
                    })
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.editing {
                        // Pull down to find a tune (the web's pull-down filter bar).
                        SearchRow(
                            text: $search, prompt: tr("Find a tune in the log"), fieldID: "night.search",
                            filterMenu: { EmptyView() },
                            focused: $searching,
                            // The filter is by your tunebook's status: none for a guest.
                            onFilter: app.isGuest ? nil : {
                                searching = false
                                filtering = true
                            },
                            filterCount: myStatus == .off ? 0 : 1)
                        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 2)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { searchRowHeight = $0 }
                        .onAppear { tuckSearch() }
                    }
                    if model.editing {
                        EditableLog(
                            model: model, log: log, trackStarters: trackStarters,
                            timeZone: timeZone,
                            onFocusComposer: { composerFocused = true },
                            onInfo: { t in openInfo(t, b) },
                            autoScroll: { dy in
                                let g = scrollGeometry
                                let maxY = max(0, g.contentSize.height - g.containerSize.height + g.contentInsets.bottom)
                                let y = min(max(g.contentOffset.y + dy, -g.contentInsets.top), maxY)
                                scroll.scrollTo(y: y)
                            },
                            visible: scrollGeometry.contentInsets.top...max(
                                scrollGeometry.contentInsets.top,
                                scrollGeometry.containerSize.height - scrollGeometry.contentInsets.bottom)
                        )
                        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
                        .animation(.easeOut(duration: 0.2), value: log.records)
                        if !complete && !listeningHere && !model.selecting {
                            // Hand the logging to the phone's ear; the recorder's strip then
                            // sits across the bottom.
                            NightCapsule(id: "night.listenBottom", action: { app.openListen(logging: (sessionInstanceID, title)) }) {
                                EarGlyph(size: 17)
                                Text("Listen and log")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        // Room under the last set, and a tap there leaves seam mode.
                        Color.clear.frame(height: 160)
                            .contentShape(Rectangle())
                            .onTapGesture { model.leaveSeam() }
                            .accessibilityHidden(true)
                    } else {
                        VStack(spacing: 12) {
                            if sets.isEmpty {
                                Text("No tunes logged yet.").font(.ceol(size: 16)).foregroundStyle(CeolTokens.textMuted)
                                    .frame(maxWidth: .infinity).padding(.vertical, 32)
                            } else if shown.isEmpty {
                                Text("No tunes match.").font(.ceol(size: 16)).foregroundStyle(CeolTokens.textMuted)
                                    .frame(maxWidth: .infinity).padding(.vertical, 32)
                                    .accessibilityIdentifier("night.noMatch")
                            }
                            ForEach(Array(shown.enumerated()), id: \.offset) { i, set in
                                let first = set.tunes.first?.recordID
                                SetCard(
                                    label: SessionsL10n.setLabel(LogState.setLabel(set.tunes)), starter: trackStarters ? setStarter(set.tunes) : nil,
                                    onLabelTap: { withAnimation(.easeOut(duration: 0.15)) { openTray = openTray == first ? nil : first } },
                                    play: model.player.queueFor(set.tunes).isEmpty
                                        ? nil : (model.player.setIsPlaying(set.tunes), { model.player.toggleSet(set.tunes) })
                                ) {
                                    if openTray == first {
                                        SetTray(tunes: set.tunes, trackStarters: trackStarters, timeZone: timeZone)
                                    }
                                    ForEach(Array(set.tunes.enumerated()), id: \.element) { _, t in
                                        // Tap a tune for its details, as on the web; ▶ where it has audio.
                                        HStack(spacing: 0) {
                                            if let statusOf {
                                                // Your status, as the Tunes tab marks it; a tune not on
                                                // your list gets a hollow mark, since spotting those is
                                                // the point.
                                                NightStatusMark(status: t["tune_id"]?.intValue.map(statusOf))
                                            }
                                            Button { openInfo(t, b) } label: {
                                                Text(highlighted(t["name"]?.stringValue ?? tr("Unknown tune")))
                                                    .font(.ceol(size: 19))
                                                    .foregroundStyle(CeolTokens.textColor)
                                                    .multilineTextAlignment(.leading)
                                                    .padding(.vertical, 9)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("night.tune")
                                            if let id = t.recordID, model.player.resolved[id] != nil {
                                                TunePlayButton(
                                                    playing: model.player.playingID == id, paused: model.player.paused,
                                                    action: { model.player.toggleTune(set.tunes, id) })
                                            }
                                        }
                                        .padding(.horizontal, 4)
                                        .nowPlaying(t.recordID != nil && model.player.playingID == t.recordID)
                                        .remoteFlash(model, t.recordID)
                                        .id(t.recordID.map(rowScrollID))
                                        .onGeometryChange(for: CGRect?.self) {
                                            highlight != nil && t.recordID == highlight ? $0.frame(in: .named(nightScrollSpace)) : nil
                                        } action: { if let f = $0 { highlightFrame = f } }
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                    }
                                }
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel("Set \(i + 1) · \(SessionsL10n.setLabel(LogState.setLabel(set.tunes)))")
                            }
                            if complete {
                                Text("✓ This session has been fully logged").font(.ceol(size: 16, weight: .medium))
                                    .foregroundStyle(CeolTokens.textMuted).padding(.top, 12)
                            } else if app.isGuest {
                                SignInPrompt(text: tr("Sign in to log tunes"), id: "night.signIn")
                                    .padding(.top, 12)
                            } else if model.status != .finished {
                                // Reading along is the usual thing; logging starts here, under the
                                // last set, where a live log grows (and in the menu).
                                NightCapsule(id: "night.editBottom", action: { model.setEditing(true) }) {
                                    Image(systemName: "pencil")
                                    Text("Edit log")
                                }
                                .padding(.top, 12)
                            }
                        }
                        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
                        .animation(.easeOut(duration: 0.25), value: log.records)
                    }
                }
                // Always enough to scroll the search row out of sight, as the web's list
                // always overflows by its bar.
                .frame(minHeight: model.editing ? 0 : scrollGeometry.containerSize.height + searchRowHeight, alignment: .top)
            }
            .scrollDismissesKeyboard(.interactively)
            // A tap on empty space in the log (between the sets, or below them when it's
            // short) leaves seam mode, as on the web.
            .background {
                if model.editing {
                    Color.clear.contentShape(Rectangle()).onTapGesture { model.leaveSeam() }
                }
            }
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, g in scrollGeometry = g }
            .coordinateSpace(name: nightScrollSpace)
            .overlay(alignment: .bottom) {
                // Watching, the player sits above the tab bar (editing, above the composer).
                if !model.editing && model.player.isPlaying {
                    PlayerBar(player: model.player, name: playingName(model))
                        .padding(.horizontal, 16).padding(.bottom, CeolTabBar.height(landscape: verticalSizeClass == .compact) + 8)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.player.isPlaying)
            // Just below the night's header, as the web's sit below its own.
            .overlay(alignment: .top) { ActivityLines(model: model) }
            .overlay(alignment: .topLeading) {
                // What a drag carries, under the finger.
                if let d = model.drag, d.started {
                    Text(d.label)
                        .font(.ceol(size: 16, weight: .semibold))
                        .foregroundStyle(CeolTokens.textColor)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(CeolTokens.headerBg, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(CeolTokens.primary, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.5), radius: 8)
                        .position(x: d.location.x - 70, y: d.location.y - 34)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("drag.ghost")
                }
            }
            .scrollDisabled(model.drag?.started == true)
            .refreshable { await model.start() }
        }
    }

    /// Scroll the search row out of sight (a beat later, and once more, so the list has
    /// its size by then), as the web hides its bar until the list is pulled down.
    private func tuckSearch() {
        Task {
            for wait in [60, 300] {
                try? await Task.sleep(for: .milliseconds(wait))
                if searchRowHeight > 0, scrollGeometry.contentOffset.y < searchRowHeight - 1, !searching {
                    scroll.scrollTo(y: searchRowHeight)
                }
            }
        }
    }

    /// A tune's name with the search lit, as the web lights the match.
    private func highlighted(_ name: String) -> AttributedString {
        var a = AttributedString(name)
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty, let r = a.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            a[r].foregroundColor = CeolTokens.primary
            a[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }

    /// The web's bulk "My list" (frontend/src/App.svelte applyListStatus): the picked
    /// tunes to `target` under `scope`, one plan per tune, each kept at once and sent
    /// in order (queued with no signal). The selection stays, to layer another change on.
    private func applyListStatus(_ model: NightModel, _ target: String, scope: String) async {
        guard let tunebook, let log = model.log else { return }
        let rows = log.records.filter { $0.recordID.map(model.picked.contains) ?? false }
        var tuneIDs: [Int] = []
        var names: [Int: (String?, String?)] = [:]
        var unlinked = 0
        for r in rows {
            guard let id = r["tune_id"]?.intValue else {
                unlinked += 1
                continue
            }
            if names[id] == nil {
                tuneIDs.append(id)
                names[id] = (r["name"]?.stringValue, r["tune_type"]?.stringValue)
            }
        }
        let plans = SessionPage.planStatusOps(tuneIDs, entries: tunebook.entries, instruments: tunebook.instruments, scope: scope, target: target)
        if plans.isEmpty {
            model.say(unlinked > 0 ? tr("No change — unlinked tunes can’t be added to your list") : tr("Already up to date"))
            return
        }
        var done = 0
        var failed = 0
        for p in plans {
            do {
                for op in p.ops { try await app.applyStatusOp(op, tuneID: p.tuneID, name: names[p.tuneID]?.0, tuneType: names[p.tuneID]?.1) }
                done += 1
            } catch {
                failed += 1
            }
        }
        let word = MyTunesStatusLabel.label(target)
        let skipped = tuneIDs.count - plans.count
        if failed > 0 {
            model.say(tr("Set \(done) of \(plans.count) tunes to “\(word)” — \(failed) failed"))
        } else {
            var text = done == 1 ? tr("Set 1 tune to “\(word)”") : tr("Set \(done) tunes to “\(word)”")
            if skipped > 0 { text += " · " + tr("\(skipped) already there") }
            model.say(text)
        }
    }

    /// "12 tunes in 4 sets".
    private func tally(tunes: Int, sets: Int) -> String {
        if sets == 1 { return tunes == 1 ? tr("1 tune in 1 set") : tr("\(tunes) tunes in 1 set") }
        return tr("\(tunes) tunes in \(sets) sets")
    }

    /// As the web logger: starters only where the session tracks them, which needs
    /// attendance too (spec 039).
    private func trackStarters(_ b: JSONValue?) -> Bool {
        (b?["track_set_starters"]?.boolValue ?? true) && (b?["track_attendance"]?.boolValue ?? true)
    }

    /// A tune's details; a tune logged as text has none yet, and says so (the web's words).
    private func openInfo(_ t: LogRecord, _ b: JSONValue) {
        guard let id = t["tune_id"]?.intValue else {
            model?.say(tr("Logged as text — link it to a catalog tune to see details, notation, and stats."))
            return
        }
        infoTune = TuneRef(
            id: id, name: t["name"]?.stringValue ?? "", type: t["tune_type"]?.stringValue,
            sessionPath: b["session_path"]?.stringValue, instanceID: sessionInstanceID, statusKnown: false)
    }

    private func playingName(_ model: NightModel) -> String {
        guard let id = model.player.playingID else { return tr("Playing") }
        return model.log?.records.first { $0.recordID == id }?["name"]?.stringValue ?? tr("Playing")
    }

    private func finishEditing() {
        composerFocused = false
        model?.setEditing(false)
    }
}

/// How the night's live connection is: a green "Live", amber "Reconnecting", grey
/// "Offline". Nothing for a finished log, which has nothing to stream.
struct LiveStatusPill: View {
    let status: NightModel.Status

    var body: some View {
        let (label, color): (String?, Color) =
            switch status {
            case .live: (tr("Live"), CeolTokens.primary)
            case .connecting: (tr("Connecting"), CeolTokens.textMuted)
            case .reconnecting: (tr("Reconnecting"), CeolTokens.warning)
            case .offline: (tr("Offline"), CeolTokens.textMuted)
            case .finished: (nil, .clear)
            }
        if let label {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(label).font(.ceol(size: 13, weight: .medium)).foregroundStyle(color)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(color.opacity(0.6), lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("night.status")
        }
    }
}

/// A set's starter: the first of its tunes that names one (the web logger's
/// setStarterName).
func setStarter(_ tunes: [JSONValue]) -> String? {
    tunes.lazy.compactMap { $0["started_by_name"]?.stringValue }.first
}

extension JSONValue {
    /// Any Encodable value as JSON (a generated record, for the ported logic).
    init?<T: Encodable>(encoding value: T) {
        guard let data = try? JSONEncoder().encode(value),
            let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        self = json
    }
}

extension SessionsPayload.SessionsPayloadPayload {
    var entry: SessionsRules.Entry {
        .init(name: name, city: place?.name, state: place?.area, country: place?.country,
              terminationDate: terminationDate,
              isMember: userIsMember, relationship: userRelationship)
    }
}

// MARK: - Words the logic gives in English (spec 057)
//
// CeolLogic is held to the web's fixtures, so its labels stay English there; these put
// them in the app's language where a screen shows them. English is byte-for-byte what
// the logic returns.

enum SessionsL10n {
    static var irish: Bool { AppLanguage.code == "ga" }

    /// "Admin" as a person's role here (a session admin: "bainisteoir"), not the Admin
    /// menu item ("Riarachán"), so it has a key of its own.
    static var adminRole: String {
        String(localized: "Admin (a session's)", defaultValue: "Admin", bundle: AppLanguage.bundle, locale: AppLanguage.locale)
    }

    private static func ymd(_ s: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    private static func format(_ date: Date, _ template: String) -> String {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.timeZone = .current
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }

    /// "Sep 16" (HomeRules.shortDate with no year), in the app's language.
    static func shortDate(_ date: String) -> String {
        guard irish else { return HomeRules.shortDate(date, currentYear: nil) }
        return ymd(date).map { format($0, "MMMd") } ?? ""
    }

    /// "Tue, Sep 3, 2024": the whole date, for a list that spans years (a tune's
    /// history). Both languages come from the locale here; the web has no twin label.
    static func fullDate(_ date: String) -> String {
        ymd(date).map { format($0, "EEEMMMdy") } ?? date
    }

    /// "Tue", for a row's date block.
    static func weekdayShort(_ date: String) -> String {
        guard irish else { return HomeRules.dayOfWeek(date) }
        return ymd(date).map { format($0, "EEE") } ?? ""
    }

    /// A night's times: "7:00pm-10:00pm" in English; Irish pages use the 24-hour clock.
    static func timeRange(start: String?, end: String?) -> String {
        guard irish else { return HomeRules.instanceTimeLabel(start: start, end: end) }
        guard let start, !start.isEmpty else { return "" }
        if let end, !end.isEmpty { return "\(start.prefix(5))–\(end.prefix(5))" }
        return "\(start.prefix(5)) – ?"
    }

    /// A tune type as a chip or choice shows it ("Reel"); the words are TunesWords'.
    static func typeName(_ type: String) -> String { TunesWords.type(type.capitalized) }

    /// A set's label from LogState.setLabel ("Reels", "Mixed", "Unknown").
    static func setLabel(_ label: String) -> String {
        guard irish else { return label }
        switch label.lowercased() {
        case "jigs": return tr("Jigs")
        case "reels": return tr("Reels")
        case "slip jigs": return tr("Slip Jigs")
        case "hornpipes": return tr("Hornpipes")
        case "polkas": return tr("Polkas")
        case "slides": return tr("Slides")
        case "waltzes": return tr("Waltzes")
        case "barndances": return tr("Barndances")
        case "airs": return tr("Airs")
        case "marches": return tr("Marches")
        case "mazurkas": return tr("Mazurkas")
        case "strathspeys": return tr("Strathspeys")
        case "three-twos": return tr("Three-Twos")
        case "mixed": return tr("Mixed")
        case "unknown": return tr("Unknown")
        default: return label
        }
    }

    /// An instrument name (stored in Title Case); one Ceol doesn't know stays as written.
    static func instrument(_ name: String) -> String { TunesWords.instrument(name) }

    /// The sessions list's tally ("3 sessions in your list"), as SessionsRules words it.
    static func sessionsCount(_ n: Int, _ scope: SessionsRules.Scope, _ status: SessionsRules.Status) -> String {
        switch (scope, status) {
        case (.mine, .active): tr("\(n) active sessions in your list")
        case (.mine, .inactive): tr("\(n) inactive sessions in your list")
        case (.mine, .all): tr("\(n) sessions in your list")
        case (.visited, .active): tr("\(n) active sessions you've visited")
        case (.visited, .inactive): tr("\(n) inactive sessions you've visited")
        case (.visited, .all): tr("\(n) sessions you've visited")
        case (.all, .active): tr("\(n) active sessions")
        case (.all, .inactive): tr("\(n) inactive sessions")
        case (.all, .all): tr("\(n) sessions")
        }
    }

    static func label(_ s: SessionsRules.Scope) -> String {
        switch s {
        case .mine: tr("Mine")
        case .visited: tr("Visited")
        case .all: tr("All")
        }
    }

    static func label(_ s: SessionsRules.Status) -> String {
        switch s {
        case .active: tr("Active")
        case .inactive: tr("Inactive")
        case .all: tr("All")
        }
    }

    static func label(_ s: SessionsRules.Sort) -> String {
        switch s {
        case .name: tr("Name")
        case .place: tr("Place")
        case .onNow: tr("On now first")
        }
    }

    static func label(_ v: SessionPage.LogView) -> String {
        switch v {
        case .all: tr("All")
        case .logged: tr("Logged")
        case .attended: tr("Attended")
        }
    }

    static func label(_ m: SessionPage.PeopleSortMode) -> String {
        switch m {
        case .regular: tr("Regulars")
        case .last: tr("Last here")
        case .name: tr("Name")
        }
    }

    static func label(_ v: SessionPage.PeopleView) -> String {
        switch v {
        case .members: tr("Members")
        case .visitors: tr("Visitors")
        case .archived: tr("Archived")
        }
    }

    /// "3 of 12 sets", the night's count under a search or a filter.
    static func setsShown(_ shown: Int, _ total: Int) -> String {
        if shown == total { return total == 1 ? tr("1 set") : tr("\(total) sets") }
        return tr("\(shown) of \(total) sets")
    }

    static func label(_ s: SessionPage.MyStatus) -> String {
        switch s {
        case .off: tr("Off")
        case .all: tr("Show my status")
        case .notOnList: tr("Not on my list")
        case .wantToLearn: tr("Want to learn")
        case .learning: tr("Learning")
        case .learned: tr("Learned")
        }
    }

    static func label(_ m: SessionPage.SortMode) -> String {
        switch m {
        case .alpha: tr("Name")
        case .session: tr("Popularity Here")
        case .everywhere: tr("Popularity Anywhere")
        }
    }

    /// The My Tunes sort modes (MyTunesList.sortModes).
    static func myTunesSortLabel(_ id: String) -> String { TunesWords.sortMode(id) }

    /// SessionsRules.locationLabel, whose "Unknown" is the only word it adds.
    static func location(_ label: String) -> String { label == "Unknown" ? tr("Unknown") : label }

    /// SessionPage.resultsCountLabel.
    static func resultsCount(_ filtered: Int, _ total: Int) -> String {
        if filtered < total { return tr("Showing \(filtered) of \(total) tunes") }
        return total == 1 ? tr("1 tune") : tr("\(total) tunes")
    }
}
