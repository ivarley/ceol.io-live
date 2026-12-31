//
//  ContentView.swift
//  Ceol
//
//  Created by Ian Varley on 6/29/26.
//

import CeolAPI
import CeolDesign
import CeolSession
import SwiftUI

/// The screen for where the app is: splash while launching, then the tabs (signed in or
/// as a guest, spec 060) or profile setup (AppModel.Phase).
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var minimumSplashDone = false

    var body: some View {
        ZStack {
            if (model.phase == .launching && !model.mustUpdate) || !minimumSplashDone {
                SplashView().transition(.opacity)
            } else if model.mustUpdate {
                // The server no longer answers this build. Nothing behind this is drawn,
                // so nothing more can be done that the server will not take.
                UpgradeRequiredView().transition(.opacity)
            } else {
                Group {
                    switch model.phase {
                    case .profileSetup: ProfileSetupView().transition(.opacity)
                    case .guest, .signedIn, .launching:
                        // Signing out starts the tabs over (tabsGeneration); signing in
                        // from the sheet keeps you where you were.
                        MainTabView().id(model.tabsGeneration).transition(.opacity)
                    }
                }
                // Spec 057: the id rebuilds the screens when the language changes, so text
                // from tr() follows too. It sits here, not on the root, so the launch tasks
                // below run once (rebuilding the root re-ran start() and re-opened links).
                .id(model.language)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: model.phase)
        .animation(.easeInOut(duration: 0.4), value: model.mustUpdate)
        .animation(.easeInOut(duration: 0.4), value: minimumSplashDone)
        // The web is dark-only (static/css/theme.css), and the tokens are its palette.
        .preferredColorScheme(.dark)
        .task { await model.start() }
        // A tapped link that opened nothing says why (AppModel.open), over any screen.
        .alert(
            tr("Couldn't open that link"),
            isPresented: Binding(get: { model.linkNotice != nil }, set: { if !$0 { model.linkNotice = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkNotice ?? "")
        }
        // Back in the foreground: fetch what changed, send what waited (Phase 6).
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.appCameForward() } }
        .task {
            // Long enough to read as a splash, not a flicker, when launch is instant.
            try? await Task.sleep(for: .seconds(1))
            minimumSplashDone = true
        }
    }
}

/// The server no longer answers this build (AppModel.mustUpdate). Everything on the
/// phone is kept, what waits to be sent included, and the build that replaces this one
/// sends it. Coming back to the app asks again (AppModel.appCameForward): after the
/// update this screen is never seen, and a cutoff taken back lets the app in.
struct UpgradeRequiredView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.app").font(.system(size: 56)).foregroundStyle(CeolTokens.primary)
            Text("Time to update").font(.ceol(.title2, weight: .semibold))
            Text("This version of Ceol is too old to talk to the server. Update it from the App Store to carry on.")
                .multilineTextAlignment(.center)
                .foregroundStyle(CeolTokens.textMuted)
            if let link = model.updates.url.flatMap(URL.init(string:)) {
                Button { openURL(link) } label: {
                    Text("Update").font(.ceol(size: 17, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(CeolTokens.primary)
                .padding(.top, 8)
                .accessibilityIdentifier("update.open")
            }
            Text(verbatim: model.updates.client.label)
                .font(.ceol(size: 14)).foregroundStyle(CeolTokens.textMuted)
                .accessibilityIdentifier("update.version")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CeolTokens.bgColor)
    }
}

/// The four tabs the web's phone tab bar has (spec 052 §B1): Home, Sessions, Tunes, Me,
/// and between them Listen (spec 059), the meter's home, which the web hasn't got.
/// Search is not a tab — it is the field at the top of Tunes.
enum AppTab: Hashable, CaseIterable {
    case home, sessions, listen, tunes, me

    var title: String {
        switch self {
        case .home: tr("Home")
        case .sessions: tr("Sessions")
        case .listen: tr("Listen")
        case .tunes: tr("Tunes")
        case .me: tr("Me")
        }
    }

    /// The tab's accessibility identifier ("tab.me"): English whatever the language,
    /// for the UI tests.
    var identifier: String {
        switch self {
        case .home: "tab.home"
        case .sessions: "tab.sessions"
        case .listen: "tab.listen"
        case .tunes: "tab.tunes"
        case .me: "tab.me"
        }
    }

    var icon: String {
        switch self {
        case .home: "TabHome"
        case .sessions: "TabSessions"
        case .listen: "TabListen"
        case .tunes: "TabTunes"
        case .me: "TabMe"
        }
    }
}

/// The tabs, under the web's own tab bar (templates/tab_bar.html, css/tab_bar.css): a
/// flat strip, every tab in the logo's green and the current one in the full accent.
/// The system TabView keeps each tab's state and shows only the current one; its own
/// bar is hidden (iOS 26's glass bar takes no colours) and this one is drawn instead.
/// Every screen hides the system bar through ceolRootBar / ceolPushedBar.
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The recordings list, from the upload bar's tap.
    @State private var showingRecordings = false

    /// The tab bar, and the listener's bar above it while it listens (not on its own
    /// tab, where the meter is).
    private var bottomBars: CGFloat {
        CeolTabBar.height(landscape: verticalSizeClass == .compact)
            + (model.recorder != nil && model.tab != .listen ? RecorderBar.height
               : model.recordings.active != nil ? UploadBar.height : 0)
    }

    var body: some View {
        @Bindable var model = model
        // The bar is laid over the tabs, and every scroll view in them (and on the
        // screens they push) gets a bottom margin of the bar's height, so a list at rest
        // ends above it. (An inset on each tab didn't reach the lists inside the
        // navigation stacks: they came to rest under the bar.)
        TabView(selection: $model.tab) {
            Tab(value: AppTab.home) { HomeView() }
            Tab(value: AppTab.sessions) { SessionsView() }
            Tab(value: AppTab.listen) { ListenTab() }
            Tab(value: AppTab.tunes) { TunesView() }
            Tab(value: AppTab.me) { MeView() }
        }
        .contentMargins(.bottom, model.bottomBarsHidden ? 0 : bottomBars, for: .scrollContent)
        .contentMargins(.bottom, model.bottomBarsHidden ? 0 : bottomBars, for: .scrollIndicators)
        .overlay(alignment: .bottom) {
            // Logging a night, the composer takes the bottom of the screen (the night
            // shows the recorder above it itself); exporting, the export bar does.
            if !model.bottomBarsHidden {
                VStack(spacing: 0) {
                    if let recorder = model.recorder, model.tab != .listen {
                        RecorderBar(recorder: recorder)
                    } else if model.recordings.active != nil {
                        UploadBar(store: model.recordings) { showingRecordings = true }
                    }
                    CeolTabBar()
                }
            }
        }
        // The listen screen slid up from a night, Home or the mini bar (spec 059). A night
        // left waiting on its start screen is let go with it.
        .fullScreenCover(item: $model.presentedListen, onDismiss: { model.pendingLog = nil }) { _ in
            ListenCover().environment(model)
        }
        .sheet(isPresented: $showingRecordings) { RecordingsView() }
        .ceolSharePane()
        .tint(CeolTokens.primary)
    }
}

struct CeolTabBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// The bar above the home indicator: its top padding, the tabs, and the rule. A
    /// phone on its side has little height to spare, so the bar is a short strip there,
    /// each tab's icon beside its name, low on the screen.
    static func height(landscape: Bool) -> CGFloat {
        landscape ? 2 + 34 + 1 + 2 : 6 + 54 + 1 + 8
    }

    private var landscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let on = model.tab == tab
                Button {
                    // Already in the section: back to its top-level page.
                    if on {
                        model.returnToRoot(tab)
                    } else {
                        model.tab = tab
                    }
                } label: {
                    let layout = landscape ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 3))
                    layout {
                        Image(tab.icon).renderingMode(.template).resizable().scaledToFit()
                            .frame(width: landscape ? 20 : 24, height: landscape ? 20 : 24)
                        // One line, whatever the phone's width or text size: a name that
                        // would wrap ("Sessions" on a narrow phone) shrinks a little instead.
                        Text(tab.title).font(.ceol(size: 11, weight: on ? .semibold : .medium, relativeTo: .caption2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(on ? CeolTokens.primary : CeolTokens.logoGreenSoft)
                    .padding(.horizontal, 8)
                    .padding(.vertical, landscape ? 3 : 5)
                    // Where you are, at a glance: a soft green lozenge behind the tab.
                    .background(on ? CeolTokens.primary.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity, minHeight: landscape ? 34 : 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(tab.identifier)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(.top, landscape ? 2 : 6)
        .background(CeolTokens.bgColor.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(CeolTokens.borderColor).frame(height: 1) }
        // The names grow with the text size only so far, as the system's tab bar's do:
        // five of them have to share the width.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// Stands in for each tab until its screen is built (plan Phase 3).
struct PlaceholderScreen: View {
    let title: String
    let detail: String

    var body: some View {
        NavigationStack {
            Text(detail)
                .font(.ceol(.subheadline))
                .foregroundStyle(CeolTokens.textMuted)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CeolTokens.bgColor)
                .navigationTitle(title)
        }
    }
}

/// While the app starts: the wordmark on black, exactly where the launch screen put it
/// (Ceol-Info.plist, LaunchLogo: 220 points wide, centred), and the tagline fading in
/// under it, so the hand-over from the launch screen doesn't jump.
struct SplashView: View {
    @State private var showTagline = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 220)
                .accessibilityLabel(Text(verbatim: "Ceol"))
            Text("Trad Irish Session Tracker")
                .font(.ceol(size: 17, weight: .medium))
                .tracking(0.5)
                .foregroundStyle(Color.white.opacity(0.75))
                .offset(y: 78 / 2 + 30)
                .opacity(showTagline ? 1 : 0)
        }
        // Centred on the whole screen, as the launch screen centres its image; centred
        // in the safe area it sat 14 points lower and hopped at the hand-over.
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.5).delay(0.1)) { showTagline = true }
        }
    }
}

#Preview("Splash") {
    SplashView()
}

#Preview("Tabs") {
    MainTabView()
        .environment(AppModel(store: MemoryTokenStore("preview")))
        .preferredColorScheme(.dark)
}

#Preview("Sign in") {
    SignInView()
        .environment(AppModel(store: MemoryTokenStore()))
        .preferredColorScheme(.dark)
}
