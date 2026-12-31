// A place's page (spec 055/062): the web's /sessions/<town-or-metro-or-region>. Two
// tabs: the sessions there and in the places under it, and the tunes they play, most
// common first (the server's ranking, every session weighing the same). Reached from
// a long press on a session's row, from a session's details, from a place's link, and
// from one place to the next (a region's towns, a town's region).
//
// i18n-converted (spec 057).

import CeolAPI
import CeolDesign
import CeolLogic
import SwiftUI

typealias PlaceTunesPayload = Components.Schemas.PlaceTunes
typealias PlaceHeading = Components.Schemas.PlaceHeading

struct PlaceView: View {
    @Environment(AppModel.self) private var model
    let slug: String
    let name: String

    enum Tab: Hashable { case sessions, tunes }

    private var sessions: Resource<SessionsPayload> { model.placeSessions(slug) }
    private var tunes: Resource<PlaceTunesPayload> { model.placeTunes(slug) }
    @State private var tab: Tab = .sessions
    @State private var sessionSearch = ""
    /// The sessions that have stopped are folded away until asked for.
    @State private var showEnded = false
    @State private var tuneSearch = ""
    @State private var tuneType = ""
    /// The tune whose row is open, showing which sessions play it.
    @State private var openTuneID: Int?
    @State private var sheetTune: TuneRef?

    var body: some View {
        // The heading and the tabs stay put over the list. (Inside a List row the tabs'
        // plain buttons would share the row's tap, so one tap would press both.)
        VStack(spacing: 0) {
            heading
            UnderlineTabs(
                items: [(Tab.sessions, tr("Sessions"), nil), (Tab.tunes, tr("Tunes"), nil)],
                selection: $tab)
                .accessibilityIdentifier("place.tabs")
            List {
                switch tab {
                case .sessions: sessionsTab
                case .tunes: tunesTab
                }
            }
            .ceolPlainList()
            .refreshable {
                await sessions.refresh()
                if tab == .tunes { await tunes.refresh() }
            }
        }
        .background(CeolTokens.bgColor)
        .ceolPushedBar(name) { PageMenu(path: "/sessions/\(slug)\(tab == .tunes ? "/tunes" : "")", subject: name) }
        .sheet(item: $sheetTune) { TuneSheet(tune: $0) }
        .task { await sessions.refresh(ifOlderThan: 20) }
        // The ranking is the heavier query and most visits are for the sessions: it is
        // fetched when its tab is first opened, as on the web.
        .task(id: tab) { if tab == .tunes { await tunes.refresh(ifOlderThan: 300) } }
    }

    // MARK: The heading

    /// The place as the sessions payload names it (the tunes payload's, until that
    /// arrives; the link's name before either).
    private var place: PlaceHeading? { sessions.value?.place ?? tunes.value?.place }

    @ViewBuilder private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(place?.name ?? name).font(.ceol(size: 24, weight: .semibold, relativeTo: .title2))
                .foregroundStyle(CeolTokens.textColor)
                .accessibilityAddTraits(.isHeader)
            if let p = place {
                let whereLine = [p.area, p.country].compactMap { $0 }.filter { !$0.isEmpty && $0 != p.name }.joined(separator: ", ")
                if !whereLine.isEmpty || p.parent != nil {
                    FlowLayout(spacing: 6) {
                        if !whereLine.isEmpty { Text(whereLine).foregroundStyle(CeolTokens.textMuted) }
                        if let parent = p.parent {
                            Text(whereLine.isEmpty ? tr("in") : "· \(tr("in"))").foregroundStyle(CeolTokens.textMuted)
                            placeLink(slug: parent.slug, name: parent.name)
                        }
                    }
                    .font(.ceol(size: 15))
                }
                if !p.children.isEmpty {
                    FlowLayout(spacing: 6) {
                        Text("Includes").foregroundStyle(CeolTokens.textMuted)
                        ForEach(Array(p.children.enumerated()), id: \.element.slug) { i, child in
                            HStack(spacing: 0) {
                                placeLink(slug: child.slug, name: child.name)
                                if i < p.children.count - 1 { Text(",").foregroundStyle(CeolTokens.textMuted) }
                            }
                        }
                    }
                    .font(.ceol(size: 15))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 16))
    }

    private func placeLink(slug: String, name: String) -> some View {
        Button { model.sessionsPath.append(.place(slug: slug, name: name)) } label: {
            Text(name).foregroundStyle(CeolTokens.primary)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("place.link.\(slug)")
    }

    // MARK: Sessions

    @ViewBuilder private var sessionsTab: some View {
        if let payload = sessions.value {
            let today = localToday()
            let found = payload.sessions.filter {
                SessionsRules.matches($0.entry, scope: .all, status: .all, search: sessionSearch, today: today)
            }
            let going = found.filter {
                SessionsRules.matches($0.entry, scope: .all, status: .active, search: "", today: today)
            }
            let ended = found.count - going.count
            let passing = showEnded ? found : going
            let shown = SessionsRules.sorted(passing.map(\.entry), by: .name) { !passing[$0].activeInstances.isEmpty }
                .map { passing[$0] }
            VStack(alignment: .leading, spacing: 8) {
                SearchRow(text: $sessionSearch, prompt: tr("Search by name or location…"), fieldID: "place.sessions.search")
                Text(SessionsL10n.sessionsCount(shown.count, .all, showEnded ? .all : .active))
                    .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(CeolTokens.bgColor)
            .listRowSeparator(.hidden)
            ForEach(shown, id: \.sessionId) { s in
                SessionListRow(session: s, viewerCountry: payload.viewerCountry, scope: slug)
            }
            VStack(spacing: 10) {
                if shown.isEmpty { Text("No sessions found.").foregroundStyle(CeolTokens.textMuted) }
                if ended > 0 {
                    Button(showEnded ? tr("Hide inactive sessions") : tr("Show inactive sessions too")) {
                        showEnded.toggle()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(CeolTokens.primary)
                    .accessibilityIdentifier("place.sessions.ended")
                }
            }
            .font(.ceol(size: 16))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .listRowBackground(CeolTokens.bgColor)
            .listRowSeparator(.hidden)
        } else {
            waiting(sessions.failure, refreshing: sessions.refreshing) { await sessions.refresh() }
        }
    }

    // MARK: Tunes

    @ViewBuilder private var tunesTab: some View {
        if let d = tunes.value {
            if d.tunes.isEmpty || !d.sessions.contains(where: { $0.loggedNights > 0 }) {
                note(tr("No logged nights here yet.")).accessibilityIdentifier("place.tunes.empty")
            } else {
                tunesList(d)
            }
        } else {
            waiting(tunes.failure, refreshing: tunes.refreshing) { await tunes.refresh() }
        }
    }

    @ViewBuilder private func tunesList(_ d: PlaceTunesPayload) -> some View {
        let entries = d.tunes.map { PlaceTunesRules.Entry(tuneID: $0.tuneId, name: $0.name, type: $0._type) }
        let types = PlaceTunesRules.typesPresent(entries)
        let shown = PlaceTunesRules.filter(entries, type: tuneType, search: tuneSearch).map { d.tunes[$0] }
        let names = Dictionary(d.sessions.map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 10) {
            SearchRow(text: $tuneSearch, prompt: tr("Search tunes"), fieldID: "place.tunes.search")
            if types.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        typeChip("", tr("All"))
                        ForEach(types, id: \.self) { typeChip($0, tuneTypeName($0.capitalized)) }
                    }
                }
                .accessibilityLabel(tr("Tune type"))
            }
            Text(shown.count == 1 ? tr("1 tune") : tr("\(shown.count) tunes"))
                .font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                .accessibilityIdentifier("place.tunes.count")
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(CeolTokens.bgColor)
        .listRowSeparator(.hidden)
        ForEach(shown, id: \.tuneId) { t in
            tuneRow(t, names: names)
        }
        note(tr("Ordered by how often each tune is played at the sessions here with at least \(d.minLoggedNights) logged nights, each session counting the same."))
            .accessibilityIdentifier("place.tunes.note")
    }

    private func typeChip(_ id: String, _ label: String) -> some View {
        let on = tuneType == id
        return Button { tuneType = id } label: {
            Text(label).font(.ceol(size: 15, weight: on ? .semibold : .regular))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .foregroundStyle(on ? .white : CeolTokens.textColor)
                .background(on ? CeolTokens.primaryFill : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? .clear : CeolTokens.borderColor, lineWidth: 1))
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("place.tunes.type.\(id.isEmpty ? "all" : id)")
    }

    /// A tune: its name, type and how many sessions here play it. Tapped, it opens to
    /// say which, each with the share of its logged nights, and offers the tune's sheet.
    @ViewBuilder private func tuneRow(_ t: PlaceTunesPayload.TunesPayloadPayload, names: [String: String]) -> some View {
        let open = openTuneID == t.tuneId
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { openTuneID = open ? nil : t.tuneId }
            } label: {
                HStack(spacing: 8) {
                    Text(t.name).font(.ceol(size: 19, weight: .medium)).foregroundStyle(CeolTokens.textColor).lineLimit(1)
                    Spacer(minLength: 6)
                    if let type = t._type, !type.isEmpty { TypeChip(label: type) }
                    Text(t.sessions == 1 ? tr("at 1 session") : tr("at \(t.sessions) sessions"))
                        .font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CeolTokens.textMuted)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("place.tune.\(t.tuneId)")
            .accessibilityValue(open ? "open" : "closed")
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(t.bySession ?? [], id: \.path) { b in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Button {
                                model.sessionsPath.append(.session(path: b.path, name: names[b.path] ?? b.path))
                            } label: {
                                Text(names[b.path] ?? b.path).foregroundStyle(CeolTokens.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.borderless)
                            Spacer(minLength: 6)
                            Text(tr("on \(PlaceTunesRules.sharePercent(b.share))% of nights"))
                                .foregroundStyle(CeolTokens.textMuted)
                        }
                        .font(.ceol(size: 15))
                    }
                    Button(tr("Tune details")) {
                        sheetTune = TuneRef(id: t.tuneId, name: t.name, type: t._type, statusKnown: false)
                    }
                    .buttonStyle(.borderless)
                    .font(.ceol(size: 15, weight: .medium))
                    .foregroundStyle(CeolTokens.primary)
                    .accessibilityIdentifier("place.tune.\(t.tuneId).details")
                }
                .padding(.top, 10).padding(.leading, 4)
            }
        }
        .ceolRow()
    }

    // MARK: Shared

    private func note(_ text: String) -> some View {
        Text(text).font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 24, trailing: 16))
            .listRowBackground(CeolTokens.bgColor)
            .listRowSeparator(.hidden)
    }

    /// A tab before its payload: a spinner, or why it didn't load, with Retry.
    @ViewBuilder private func waiting(_ failure: String?, refreshing: Bool, retry: @escaping () async -> Void) -> some View {
        VStack(spacing: 10) {
            if let failure, !refreshing {
                Text(failure).foregroundStyle(CeolTokens.textMuted).multilineTextAlignment(.center)
                Button("Retry") { Task { await retry() } }.buttonStyle(.borderless).foregroundStyle(CeolTokens.primary)
            } else {
                ProgressView()
            }
        }
        .font(.ceol(size: 16))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .listRowBackground(CeolTokens.bgColor)
        .listRowSeparator(.hidden)
    }
}
