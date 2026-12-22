import SwiftUI
import AppKit
import Darwin

/// Travaux de fond (analyse des morceaux, pochettes) : en pause sur demande, et pendant l'isolation IA.
@MainActor
enum BackgroundWork {
    static var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "bgPaused") }
        set { UserDefaults.standard.set(newValue, forKey: "bgPaused"); if !newValue { Library.shared.pump() } }
    }
    static var holding: Bool { paused || AISeparator.runningPID != nil }
}

/// Compteur CPU de Tuner, en % d'un cœur comme le Moniteur d'activité (8 cœurs pleins = 800 %).
/// Compte l'app (lecture, analyse, interface), les pages web ouvertes et le moteur d'isolation IA.
@MainActor
final class CPUMeter: ObservableObject {
    static let shared = CPUMeter()

    struct Reading: Equatable {
        var app = 0, web = 0, ai = 0
        var mac = 0          // tout le Mac, en % de sa capacité totale
        var total: Int { app + web + ai }
    }
    @Published private(set) var now = Reading()
    let cores = ProcessInfo.processInfo.activeProcessorCount

    private var timer: Timer?
    private var lastWall = ProcessInfo.processInfo.systemUptime
    private var lastSelf = CPUMeter.selfSeconds()
    private var lastPid: [Int32: Double] = [:]
    private var lastHost = CPUMeter.hostTicks()
    private var wasHolding = false

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { _ in Task { @MainActor in CPUMeter.shared.sample() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sample() {
        let wall = ProcessInfo.processInfo.systemUptime
        let dt = max(0.001, wall - lastWall)
        lastWall = wall
        func pct(_ s: Double) -> Int { max(0, Int((s / dt * 100).rounded())) }

        let me = Self.selfSeconds()
        var r = Reading()
        r.app = pct(me - lastSelf)
        lastSelf = me

        var seen: [Int32: Double] = [:]
        func child(_ pid: Int32) -> Int {
            guard let s = Self.pidSeconds(pid) else { return 0 }
            seen[pid] = s
            guard let before = lastPid[pid] else { return 0 }
            return pct(s - before)
        }
        for pid in WebStore.shared.processIDs { r.web += child(pid) }
        if let pid = AISeparator.runningPID { r.ai = child(pid) }
        lastPid = seen

        if let h = Self.hostTicks() {
            if let b = lastHost, h.total > b.total, h.busy >= b.busy {
                r.mac = Int((Double(h.busy - b.busy) / Double(h.total - b.total) * 100).rounded())
            }
            lastHost = h
        }
        if r != now { now = r }

        // l'isolation IA vient de finir (ou la pause est levée) : l'analyse en fond repart
        let holding = BackgroundWork.holding
        if wasHolding && !holding { Library.shared.pump() }
        wasHolding = holding
    }

    // MARK: Mesures système

    nonisolated private static func selfSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// Unités de proc_pid_rusage : tics mach (Apple Silicon) ou nanosecondes (Intel).
    nonisolated private static let tickSeconds: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(max(1, tb.denom)) / 1_000_000_000
    }()

    nonisolated private static func pidSeconds(_ pid: Int32) -> Double? {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard rc == 0 else { return nil }
        return Double(info.ri_user_time &+ info.ri_system_time) * tickSeconds
    }

    nonisolated private static let host = mach_host_self()

    nonisolated private static func hostTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        return (busy, busy + UInt64(t.2))
    }
}

/// « CPU 12 % » dans l'en-tête ; clic = détail et pause de l'analyse en fond.
struct CPUBadge: View {
    @ObservedObject private var meter = CPUMeter.shared
    @EnvironmentObject var appearance: Appearance
    @State private var open = false
    var body: some View {
        let hot = meter.now.total >= 150
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text("CPU").font(Jakarta.semibold(10)).foregroundStyle(Theme.muted)
                Text("\(meter.now.total) %").font(Jakarta.bold(11)).monospacedDigit()
                    .foregroundStyle(hot ? appearance.accent : Theme.label)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Processeur utilisé par Tuner (100 % = un cœur, comme le Moniteur d'activité)")
        .accessibilityLabel("Processeur utilisé par Tuner : \(meter.now.total) %")
        .onAppear { meter.start() }
        .popover(isPresented: $open, arrowEdge: .bottom) { CPUDetail().environmentObject(appearance).frame(width: 300) }
    }
}

private struct CPUDetail: View {
    @ObservedObject private var meter = CPUMeter.shared
    @ObservedObject private var library = LibraryProgress.shared
    @ObservedObject private var covers = Covers.shared
    @EnvironmentObject var appearance: Appearance
    @State private var paused = BackgroundWork.paused
    var body: some View {
        let r = meter.now
        VStack(alignment: .leading, spacing: 0) {
            Text("PROCESSEUR").font(Jakarta.extrabold(12)).tracking(0.5).foregroundStyle(appearance.accent)
                .padding(.bottom, 10)
            row("Tuner", "\(r.app) %")
            row("Pages web", "\(r.web) %")
            if r.ai > 0 || AISeparator.runningPID != nil { row("Isolation IA", "\(r.ai) %") }
            row("Total Tuner", "\(r.total) %", strong: true)
            Rectangle().fill(Color(red: 0.114, green: 0.114, blue: 0.125)).frame(height: 1).padding(.vertical, 8)
            row("Mac entier", "\(r.mac) % de \(meter.cores) cœurs")
            Rectangle().fill(Color(red: 0.114, green: 0.114, blue: 0.125)).frame(height: 1).padding(.vertical, 8)
            row("Analyse des morceaux", library.importing > 0 ? "\(library.importing) restants" : "terminée")
            if covers.scanning { row("Pochettes", "\(covers.scanDone) / \(covers.scanTotal)") }
            Button {
                paused.toggle()
                BackgroundWork.paused = paused
            } label: {
                Text(paused ? "REPRENDRE L'ANALYSE" : "PAUSE DE L'ANALYSE").font(Jakarta.bold(11)).tracking(0.5)
            }
            .buttonStyle(HardwareKeyStyle(lit: paused, width: 268, height: 30, corner: 6))
            .help(paused ? "Relancer l'analyse des morceaux et la recherche de pochettes"
                         : "Arrêter l'analyse des morceaux et la recherche de pochettes (le morceau écouté reste analysé)")
            .padding(.top, 10)
        }
        .padding(16)
        .background(Color(red: 0.047, green: 0.043, blue: 0.035))
    }

    private func row(_ k: String, _ v: String, strong: Bool = false) -> some View {
        HStack {
            Text(k).font(Jakarta.medium(12)).foregroundStyle(Theme.muted)
            Spacer()
            Text(v).font(strong ? Jakarta.bold(12) : Jakarta.semibold(12)).monospacedDigit()
                .foregroundStyle(strong ? appearance.accent : Theme.label)
        }
        .padding(.vertical, 3)
    }
}
