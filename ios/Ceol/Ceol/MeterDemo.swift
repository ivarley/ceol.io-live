// A debug build's demo of the meter (-CeolMeterDemo YES): the listener's states played
// on a timer through the real meter, with no microphone and no service, to look at its
// states and animations (spec 053). -CeolMeterDemo bar shows the meter minimised: the
// mini bar over the tabs' place; -CeolMeterDemo start the screen before a night starts;
// -CeolMeterDemo adhoc the meter just listening (spec 059), logging nothing.
// Held still, in Ad-hoc mode, to look at what a person can say while it figures
// (spec 059): -CeolMeterDemo figuring (the candidates), hint (the hint sheet open),
// jigs (a type given), named (a type and a name given), naming ("I know the name"
// open), nottune ("This isn't a tune", counting down).
// Not in release builds.

#if DEBUG
import CeolDesign
import CeolLogic
import Foundation
import SwiftUI

struct MeterDemoView: View {
    @State private var recorder: NightRecorder = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meter-demo")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let adhoc = UserDefaults.standard.string(forKey: "CeolMeterDemo").map { $0 != "YES" && $0 != "bar" } ?? false
        return NightRecorder(logging: adhoc ? nil : (0, "B.D. Riley's · demo"), recording: false, recordingID: "demo",
                             fileURL: dir.appendingPathComponent("demo.caf"),
                             meterLogURL: dir.appendingPathComponent("demo.jsonl"),
                             listenURL: URL(string: "ws://127.0.0.1:9/listen")!, token: nil, listenWhere: .phone)
    }()

    /// (seconds, belief in the first tune, the second's, "not a tune")
    static let script: [(Double, Double, Double, Double)] = [
        (1, 0.30, 0.25, 0.10), (3, 0.55, 0.30, 0.05), (5, 0.80, 0.15, 0.02), (7, 0.93, 0.05, 0.01),
        (9, 0.999, 0.001, 0.0), (15, 0.40, 0.10, 0.50), (16, 0.05, 0.02, 0.86), (19, 0.02, 0.01, 0.93),
        (22, 0.02, 0.01, 0.95), (25, 0.02, 0.01, 0.96),
    ]

    var body: some View {
        demo.preferredColorScheme(.dark)
    }

    @ViewBuilder private var demo: some View {
        switch UserDefaults.standard.string(forKey: "CeolMeterDemo") {
        case "start":
            NavigationStack { ListenStartView(logging: (0, "B.D. Riley's · demo")) { _ in }.padding(16) }
        case "bar":
            CeolTokens.bgColor.ignoresSafeArea()
                .safeAreaInset(edge: .bottom, spacing: 0) { RecorderBar(recorder: recorder) }
                .task { await play() }
        case "figuring", "hint", "jigs", "named", "naming", "nottune":
            NavigationStack { ScrollView { ListenMeterView(recorder: recorder).padding(16) } }
                .task { pose() }
                .sheet(isPresented: $hinting) { HintSheet(recorder: recorder) }
                .sheet(isPresented: $naming) { NameSheet(recorder: recorder) }
        default:
            NavigationStack { ScrollView { ListenMeterView(recorder: recorder).padding(16) } }.task { await play() }
        }
    }

    /// The hint sheet, open (-CeolMeterDemo hint).
    @State private var hinting = false
    /// "I know the name", open (-CeolMeterDemo naming).
    @State private var naming = false

    /// The meter held while it figures, and what a person has said.
    private func pose() {
        let pose = UserDefaults.standard.string(forKey: "CeolMeterDemo")
        let history: [[String: Any]] = [["tune_id": 1, "name": "The Silver Spear", "from_ms": 24000],
                                        ["tune_id": 2, "name": "The Mason’s Apron", "from_ms": 212000]]
        let top: [[String: Any]] = pose == "jigs" || pose == "named"
            ? [["tune_id": 5, "name": "The Kesh", "type": "jig", "p": 0.52, "outside": false],
               ["tune_id": 6, "name": "Out On The Ocean", "type": "jig", "p": 0.21, "outside": false],
               ["tune_id": 7, "name": "The Star Above The Garter", "type": "slide", "p": 0.09, "outside": false]]
            : [["tune_id": 3, "name": "The Banshee", "type": "reel", "p": 0.46, "outside": false],
               ["tune_id": 4, "name": "Toss The Feathers", "type": "reel", "p": 0.31, "outside": false],
               ["tune_id": 5, "name": "The Kesh", "type": "jig", "p": 0.12, "outside": false],
               ["tune_id": 6, "name": "Out On The Ocean", "type": "jig", "p": 0.03, "outside": false]]
        let obj: [String: Any] = ["type": "state", "t_ms": 400000, "status": "listening", "none": 0.08, "tuneness": 0.91,
                                  "shown": top[0]["tune_id"]!, "top": top, "history": history]
        recorder.received(try! JSONDecoder().decode(ListenState.self, from: JSONSerialization.data(withJSONObject: obj)))
        switch pose {
        case "hint": hinting = true
        case "naming": naming = true
        case "jigs": recorder.sayType("jig")
        case "named":
            recorder.sayType("jig")
            recorder.sayName("kesh")
        case "nottune": recorder.sayNotTune(true)
        default: break
        }
    }

    private func play() async {
        UserDefaults.standard.set(true, forKey: "SelfConfirm")
        let start = Date()
        for (i, step) in Self.script.enumerated() {
            // starting up for the first few seconds, as a real start is
            let wait = 3 + step.0 - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            recorder.received(Self.state(t: 4000 * (i + 1), step.1, step.2, step.3))
        }
    }

    static func state(t: Int, _ a: Double, _ b: Double, _ none: Double) -> ListenState {
        var obj: [String: Any] = [
            "type": "state", "t_ms": t, "status": "listening", "none": none, "tuneness": 1 - none,
            "top": [["tune_id": 452, "name": "Fred Finn's", "type": "reel", "p": a, "outside": false],
                    ["tune_id": 748, "name": "The Flax In Bloom", "type": "reel", "p": b, "outside": false]],
        ]
        if none <= 0.5 { obj["shown"] = 452 }
        return try! JSONDecoder().decode(ListenState.self, from: JSONSerialization.data(withJSONObject: obj))
    }
}
#endif
