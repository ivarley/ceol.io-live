// The Me tab (plan Phase 3d), the app's twin of /me: your profile, then the account
// rows (Admin for system admins, Help — the web, in a Safari view), then Sign out, and Delete Account last and on
// its own. Created / last login stay on the web; nobody checks when they signed up.
//
// Edit opens the profile form from first sign-in (ProfileSetupView, editing).

import CeolAPI
import CeolDesign
import CeolLogic
import CeolSession
import SwiftUI

struct MeView: View {
    @Environment(AppModel.self) private var model
    private var state: Resource<ProfilePayload> { model.profile }
    @State private var editing = false
    @State private var confirmSignOut = false
    @State private var showingRecordings = false
    /// The Export chooser (the web's /export): what to take with you.
    @State private var showingExport = false
    @State private var deleting = false
    @State private var page: WebPage?
    @State private var opening: String?
    @State private var webFailure: String?
    @State private var instrumentsOpen = false
    @State private var detailsOpen = false
    @State private var savingEmails = false
    @State private var savingLanguage = false
    @State private var saveFailure: String?

    var body: some View {
        if model.isGuest { GuestMeView() } else { signedIn }
    }

    private var signedIn: some View {
        NavigationStack {
            Resourced(resource: state) { p in list(p) }
                .background(CeolTokens.bgColor)
                .ceolKept(state)
                .ceolRootBar(tr("Me"), sharePath: "/me")
                .sheet(isPresented: $editing) {
                    ProfileSetupView(editing: true) { Task { await load() } }
                }
                .sheet(item: $page) { SafariView(url: $0.url).ignoresSafeArea() }
                .sheet(isPresented: $showingRecordings) { RecordingsView() }
                .sheet(isPresented: $showingExport) { ExportChooserView() }
                .alert("Couldn't open that page", isPresented: Binding(get: { webFailure != nil }, set: { if !$0 { webFailure = nil } })) {
                    Button("OK") {}
                } message: {
                    Text(webFailure ?? "")
                }
                .confirmationDialog("Sign out of Ceol on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                }
                .task { await state.refresh(ifOlderThan: 20) }
        }
    }

    private func load() async {
        await state.refresh()
    }

    /// A web page, signed in: mint the one-time link, then open it. The handoff also
    /// tells the web it is inside the app, so it leaves out its own tab bar. A public
    /// page (Help) still opens, plainly, when the handoff can't be made.
    private func openWeb(_ path: String, needsSignIn: Bool) async {
        opening = path
        defer { opening = nil }
        do {
            page = WebPage(url: try await model.auth.webSession(next: path))
        } catch where !needsSignIn {
            page = WebPage(url: model.webURL(path))
        } catch let f as AuthFailure {
            webFailure = f.message
        } catch {
            webFailure = tr("Couldn't reach Ceol. Check your connection and try again.")
        }
    }

    @ViewBuilder private func list(_ p: Profile) -> some View {
        let profile = p.profile
        let user = model.user
        let place = [profile.city, profile.state, profile.country].filter { !$0.isEmpty }.joined(separator: ", ")
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // The web's identity header: initials, name and role, handle and place, Edit.
                HStack(alignment: .center, spacing: 16) {
                    InitialsAvatar(first: profile.firstName, last: profile.lastName)
                    VStack(alignment: .leading, spacing: 2) {
                        // The badge sits beside the name when both fit, else under it, so a
                        // long name or a long badge ("BAINISTEOIR") never breaks a word.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                nameText("\(profile.firstName) \(profile.lastName)").lineLimit(1)
                                adminBadge(user)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                nameText("\(profile.firstName) \(profile.lastName)").fixedSize(horizontal: false, vertical: true)
                                adminBadge(user)
                            }
                        }
                        let line = [user.map { "@\($0.username)" }, place.isEmpty ? nil : place].compactMap { $0 }
                        if !line.isEmpty {
                            Text(line.joined(separator: " · ")).font(.ceol(size: 15)).foregroundStyle(CeolTokens.textMuted)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Edit") { editing = true }
                        .font(.ceol(size: 17, weight: .medium)).foregroundStyle(CeolTokens.primary)
                        .lineLimit(1).fixedSize()
                        .accessibilityIdentifier("me.edit")
                }
                KitGroup {
                    instrumentsRow(profile.instruments)
                    KitRow(tr("Location"), value: place.isEmpty ? tr("Not provided") : place, muted: place.isEmpty)
                    let sms = profile.smsNumber ?? ""
                    KitRow(tr("SMS"), value: sms.isEmpty ? tr("Not provided") : sms, muted: sms.isEmpty)
                    if let member = profile.thesessionUserId {
                        Link(destination: URL(string: "https://thesession.org/members/\(member)")!) {
                            KitRow(label: "thesession.org") {
                                // As text, not a number: an ID takes no thousands separators.
                                Text(tr("Member \(String(member))")).font(.ceol(size: 18)).foregroundStyle(CeolTokens.primary)
                            }
                        }
                    } else {
                        KitRow("thesession.org", value: tr("Not a member"), muted: true)
                    }
                }
                // Spec 057: each language named in itself, whatever the app is in.
                KitGroup(title: tr("Language")) {
                    Picker("Language", selection: Binding(
                        get: { model.language },
                        set: { code in Task { await setLanguage(code) } })
                    ) {
                        Text(verbatim: "English").tag("en")
                        Text(verbatim: "Gaeilge").tag("ga")
                    }
                    .pickerStyle(.segmented)
                    .disabled(savingLanguage)
                    .accessibilityIdentifier("me.language")
                    .padding(.vertical, 6)
                }
                KitGroup(title: tr("Account")) {
                    if let a = p.account {
                        KitRow(tr("Username"), value: a.username)
                        if let email = a.email { KitRow(tr("Email"), value: email) }
                    } else if let user {
                        KitRow(tr("Username"), value: user.username)
                    }
                    KitRow(tr("Time zone"), value: shortZone(p))
                    if let a = p.account {
                        KitRow(label: tr("Update emails")) {
                            if savingEmails { ProgressView() }
                            Toggle("", isOn: Binding(get: { a.receiveUpdateEmails }, set: { on in Task { await setUpdateEmails(on) } }))
                                .labelsHidden()
                                .tint(CeolTokens.primaryFill)
                                .disabled(savingEmails)
                                .accessibilityLabel("Update emails")
                                .accessibilityIdentifier("me.updateEmails")
                        }
                        Button { Task { await openWeb("/change-password", needsSignIn: true) } } label: {
                            KitRow(label: a.hasPassword ? tr("Change my password") : tr("Create a password")) {
                                WebMark(busy: opening == "/change-password")
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(opening != nil)
                        Button { withAnimation { detailsOpen.toggle() } } label: {
                            KitRow(label: tr("Details")) {
                                Image(systemName: detailsOpen ? "chevron.up" : "chevron.down").foregroundStyle(CeolTokens.textMuted)
                            }
                        }
                        .buttonStyle(.plain)
                        if detailsOpen {
                            KitRow(tr("Created"), value: dateLabel(a.createdAt), muted: true)
                            KitRow(tr("Last login"), value: dateLabel(a.lastLogin), muted: true)
                        }
                    }
                }
                if let saveFailure {
                    Text(saveFailure).font(.ceol(size: 14)).foregroundStyle(CeolTokens.danger)
                }
                KitGroup {
                    if user?.isSystemAdmin == true {
                        // Nights recorded with the app (spec 053), and their uploads.
                        Button { showingRecordings = true } label: {
                            KitRow(label: tr("Recordings on this phone")) {
                                Image(systemName: "chevron.right").foregroundStyle(CeolTokens.textMuted)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("me.recordings")
                        Button { Task { await openWeb("/admin", needsSignIn: true) } } label: {
                            KitRow(label: tr("Admin")) { WebMark(busy: opening == "/admin") }
                        }
                        .buttonStyle(.plain)
                        .disabled(opening != nil)
                        .accessibilityIdentifier("me.admin")
                    }
                    Button { Task { await openWeb("/help", needsSignIn: false) } } label: {
                        KitRow(label: tr("Help")) { WebMark(busy: opening == "/help") }
                    }
                    .buttonStyle(.plain)
                    .disabled(opening != nil)
                    .accessibilityIdentifier("me.help")
                    // Your tunes, a session's tunes or its logs as a file (the web's
                    // Me → Export my data), chosen here, exported from the screen itself.
                    Button { showingExport = true } label: {
                        KitRow(label: tr("Export my data")) {
                            Image(systemName: "chevron.right").foregroundStyle(CeolTokens.textMuted)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("me.export")
                    Button { Task { await openWeb("/support", needsSignIn: false) } } label: {
                        KitRow(label: tr("Contact & Support")) { WebMark(busy: opening == "/support") }
                    }
                    .buttonStyle(.plain)
                    .disabled(opening != nil)
                    .accessibilityIdentifier("me.support")
                    Button { Task { await openWeb("/privacy", needsSignIn: false) } } label: {
                        KitRow(label: tr("Privacy Policy")) { WebMark(busy: opening == "/privacy") }
                    }
                    .buttonStyle(.plain)
                    .disabled(opening != nil)
                    .accessibilityIdentifier("me.privacy")
                    Button { confirmSignOut = true } label: {
                        KitRow(label: tr("Log Out"), labelColor: CeolTokens.danger) { EmptyView() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("me.signout")
                    .accessibilityLabel("Sign out")
                }
                AppVersionGroup()
                // Last, and on its own. Not offered to system admins, whom the server
                // refuses: removing an admin is another admin's decision.
                if let user, let email = user.email, !user.isSystemAdmin {
                    KitGroup {
                        Button { deleting = true } label: {
                            KitRow(label: tr("Delete Account"), labelColor: CeolTokens.danger) { EmptyView() }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("me.delete")
                    }
                    .sheet(isPresented: $deleting) { DeleteAccountView(email: email) }
                }
            }
            .padding(20)
        }
        .refreshable { await load() }
    }

    /// Instruments on one line; when they don't fit, "Banjo, +2 more", and a tap shows
    /// them all.
    private func nameText(_ name: String) -> some View {
        // A name is data: shown as entered, never looked up in the catalog.
        Text(verbatim: name)
            .font(.ceol(size: 24, weight: .semibold, relativeTo: .title2))
            .foregroundStyle(CeolTokens.textColor)
            .accessibilityIdentifier("me.name")
    }

    @ViewBuilder private func adminBadge(_ user: User?) -> some View {
        if user?.isSystemAdmin == true {
            Text("ADMIN").font(.ceolItalic(size: 12)).tracking(0.8)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(CeolTokens.primaryFill, in: Capsule())
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder private func instrumentsRow(_ instruments: [String]) -> some View {
        if instruments.isEmpty {
            KitRow(tr("Instruments"), value: tr("None yet"), muted: true)
        } else if instrumentsOpen {
            Button { withAnimation { instrumentsOpen = false } } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Instruments").font(.ceol(size: 18)).foregroundStyle(CeolTokens.textColor)
                        Spacer()
                        Image(systemName: "chevron.up").foregroundStyle(CeolTokens.textMuted)
                    }
                    FlowLayout(spacing: 8) {
                        ForEach(instruments, id: \.self) { Pill(text: instrumentName($0), color: CeolTokens.textColor, size: 15) }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            let names = instruments.map(instrumentName)
            let all = names.joined(separator: ", ")
            let short = names.count > 1 ? tr("\(names[0]), +\(names.count - 1) more") : all
            KitRow(label: tr("Instruments")) {
                ViewThatFits(in: .horizontal) {
                    Text(all).font(.ceol(size: 18)).lineLimit(1)
                    Text(short).font(.ceol(size: 18)).lineLimit(1)
                }
                .foregroundStyle(CeolTokens.textColor)
            }
            .onTapGesture { if instruments.count > 1 { withAnimation { instrumentsOpen = true } } }
            .accessibilityAddTraits(instruments.count > 1 ? .isButton : [])
            .accessibilityLabel("Instruments: \(all)")
        }
    }

    private func setLanguage(_ code: String) async {
        guard code != model.language else { return }
        savingLanguage = true
        saveFailure = nil
        defer { savingLanguage = false }
        do {
            state.replace(try await model.auth.updateProfile(.init(language: code == "ga" ? .ga : .en)))
            model.setLanguage(code)
        } catch let f as AuthFailure {
            saveFailure = f.message
        } catch {
            saveFailure = tr("Couldn't save that. Check your connection and try again.")
        }
    }

    private func setUpdateEmails(_ on: Bool) async {
        savingEmails = true
        saveFailure = nil
        defer { savingEmails = false }
        do {
            state.replace(try await model.auth.updateProfile(.init(receiveUpdateEmails: on)))
        } catch let f as AuthFailure {
            saveFailure = f.message
        } catch {
            saveFailure = tr("Couldn't save that. Check your connection and try again.")
        }
    }

    /// "Sep 28, 2026" from an ISO timestamp, in the app's language.
    private func dateLabel(_ iso: String?) -> String {
        guard let iso, let d = ISO8601DateFormatter.flexible(iso) else { return "—" }
        return localizedDate(d, Date.FormatStyle(date: .abbreviated, time: .omitted))
    }

    /// "US Central" from the option "US Central (UTC-05:00)", as the web's row shows it.
    private func shortZone(_ p: Profile) -> String {
        let label = p.timezoneOptions.first { $0.value == p.profile.timezone }?.label ?? p.profile.timezone
        return label.components(separatedBy: " (").first ?? label
    }
}

/// Opens on the web: a Safari mark, or a spinner while the link is made.
private struct WebMark: View {
    let busy: Bool

    var body: some View {
        if busy {
            ProgressView()
        } else {
            Image(systemName: "chevron.right").foregroundStyle(CeolTokens.textMuted)
        }
    }
}

extension ISO8601DateFormatter {
    /// An ISO timestamp with or without fractional seconds.
    static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// Which build this is, and, when the server knows a newer one, the way to it
/// (specs/current/logic/app-builds.md). On Me for an account and for a guest.
struct AppVersionGroup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        KitGroup {
            KitRow(tr("Version"), value: model.updates.client.label, muted: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("me.version")
            if case .available(let url) = model.update, let link = url.flatMap(URL.init(string:)) {
                Button { openURL(link) } label: {
                    KitRow(label: tr("Update available"), labelColor: CeolTokens.primary) {
                        Image(systemName: "arrow.up.forward.app").foregroundStyle(CeolTokens.primary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("me.update")
            }
        }
    }
}

/// Me for a guest (spec 060): sign in, and the parts of Me that aren't about an account.
/// The web pages open plainly, with no sign-in to hand over; the language is kept on
/// the phone until you sign in, when your profile's takes over.
struct GuestMeView: View {
    @Environment(AppModel.self) private var model
    @State private var page: WebPage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("You're not signed in. With an account you can keep your own list of tunes, join sessions and log what's played.")
                            .font(.ceol(size: 17)).foregroundStyle(CeolTokens.textColor)
                        Button { model.askToSignIn() } label: {
                            Text("Sign in or create an account")
                                .font(.ceol(size: 17, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(CeolTokens.primary)
                        .accessibilityIdentifier("me.signIn")
                    }
                    // Spec 057: each language named in itself, whatever the app is in.
                    KitGroup(title: tr("Language")) {
                        Picker("Language", selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                            Text(verbatim: "English").tag("en")
                            Text(verbatim: "Gaeilge").tag("ga")
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("me.language")
                        .padding(.vertical, 6)
                    }
                    KitGroup {
                        webRow(tr("Help"), "/help", id: "me.help")
                        webRow(tr("Contact & Support"), "/support", id: "me.support")
                        webRow(tr("Privacy Policy"), "/privacy", id: "me.privacy")
                    }
                    AppVersionGroup()
                }
                .padding(20)
            }
            .background(CeolTokens.bgColor)
            .ceolRootBar(tr("Me"), sharePath: "/")
            .sheet(item: $page) { SafariView(url: $0.url).ignoresSafeArea() }
        }
    }

    private func webRow(_ label: String, _ path: String, id: String) -> some View {
        Button { page = WebPage(url: model.webURL(path)) } label: {
            KitRow(label: label) { WebMark(busy: false) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
