//
//  CeolApp.swift
//  Ceol
//
//  Created by Ian Varley on 6/29/26.
//

import CeolAPI
import SwiftUI

@main
struct CeolApp: App {
    @UIApplicationDelegateAdaptor(CeolAppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        CeolFont.register()
        CeolAppearance.apply()
    }

    /// The app, or (a debug build, -CeolMeterDemo YES) the meter's demo.
    @ViewBuilder private var root: some View {
        #if DEBUG
            if UserDefaults.standard.string(forKey: "CeolMeterDemo") != nil { MeterDemoView() } else { ContentView() }
        #else
            ContentView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(model)
                .font(.ceol())
                // Spec 057: the profile's language, not the phone's (L10n.swift). ContentView
                // rebuilds the screens when it changes.
                .environment(\.locale, Locale(identifier: model.language == "ga" ? "ga_IE" : "en_US"))
                // Universal Links (applinks:ceol.app) and any URL the app is opened with.
                .onOpenURL { url in Task { await model.open(url) } }
        }
    }
}

/// The system wakes the app when a recording's background upload finishes
/// (RecordingStore, UploadSession); the session calls this back once it has caught up.
final class CeolAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == UploadSession.identifier { UploadSession.systemCompletion = completionHandler }
    }
}

/// X-Ceol-Client for this build: "ios/<version> (build <n>)". The server keys the
/// Bearer-token login on the "ios/" prefix and compares the build with its cutoff
/// (specs/current/logic/app-builds.md).
nonisolated enum ClientID {
    /// Which build this is. A build made on this Mac has no number ("build dev"): it is
    /// never refused and never told to update. `-CeolAppBuild 5` gives it one, for a test.
    static let build: ClientBuild = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
        #if DEBUG
            let build = UserDefaults.standard.string(forKey: "CeolAppBuild").flatMap { Int($0) }
        #else
            let build = (info["CFBundleVersion"] as? String).flatMap { Int($0) }
        #endif
        return ClientBuild(platform: "ios", version: version, build: build)
    }()

    static var current: String { build.header }
}
