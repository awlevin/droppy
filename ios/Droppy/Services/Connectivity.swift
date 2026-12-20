import CoreTelephony
import DroppyCore
import Foundation
import Network

struct CellularPath: Equatable {
    /// The phone has a usable cellular data path.
    var isAvailable: Bool
    /// Cellular data is switched off for Droppy (Settings > Cellular): not a coverage signal.
    var isDenied: Bool

    static let unknown = CellularPath(isAvailable: true, isDenied: false)
}

struct ProbeResult: Equatable {
    var outcome: ProbeOutcome
    var rttMs: Int?
}

/// Where connectivity information comes from: the real cellular radio, or a
/// script for demo drives.
@MainActor
protocol ConnectivityProvider: AnyObject {
    var path: CellularPath { get }
    var onPathChange: ((CellularPath) -> Void)? { get set }
    /// Current radio access technology label ("LTE", "NR", ...), if known.
    var radio: String? { get }
    func start()
    func stop()
    /// One connectivity check over cellular. Only called when `path.isAvailable`.
    func probe() async -> ProbeResult
}

/// Real cellular connectivity:
/// - `NWPathMonitor(requiredInterfaceType: .cellular)` reports, instantly and for
///   free, when the cellular data path appears or disappears. These events mark
///   dead-zone edges precisely.
/// - The probe opens a TCP connection forced onto the cellular interface (even if
///   the phone is on Wi-Fi, e.g. a car hotspot), and times the handshake. A
///   path can claim to be up while no data flows, so this is the ground truth.
@MainActor
final class CellularConnectivity: ConnectivityProvider {
    private(set) var path = CellularPath.unknown
    var onPathChange: ((CellularPath) -> Void)?
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "droppy.cellular")
    private let telephony = CTTelephonyNetworkInfo()
    var host: String
    var port: UInt16 = 443
    var timeout: TimeInterval = 4

    init(host: String) {
        self.host = host
    }

    var radio: String? {
        guard let techs = telephony.serviceCurrentRadioAccessTechnology?.values else { return nil }
        // Prefer the best technology among SIMs.
        let labels = techs.map(Self.label(for:))
        for preferred in ["NR", "NRNSA", "LTE", "3G", "2G"] where labels.contains(preferred) {
            return preferred
        }
        return labels.first
    }

    static func label(for tech: String) -> String {
        switch tech {
        case CTRadioAccessTechnologyNR: return "NR"
        case CTRadioAccessTechnologyNRNSA: return "NRNSA"
        case CTRadioAccessTechnologyLTE: return "LTE"
        case CTRadioAccessTechnologyWCDMA, CTRadioAccessTechnologyHSDPA, CTRadioAccessTechnologyHSUPA,
             CTRadioAccessTechnologyCDMAEVDORev0, CTRadioAccessTechnologyCDMAEVDORevA,
             CTRadioAccessTechnologyCDMAEVDORevB, CTRadioAccessTechnologyeHRPD:
            return "3G"
        case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyEdge, CTRadioAccessTechnologyCDMA1x:
            return "2G"
        default: return tech
        }
    }

    func start() {
        guard monitor == nil else { return }
        #if targetEnvironment(simulator)
        let m = NWPathMonitor() // no cellular radio in the simulator
        #else
        let m = NWPathMonitor(requiredInterfaceType: .cellular)
        #endif
        m.pathUpdateHandler = { [weak self] nwPath in
            let denied = nwPath.status == .unsatisfied && nwPath.unsatisfiedReason == .cellularDenied
            let p = CellularPath(isAvailable: nwPath.status == .satisfied, isDenied: denied)
            Task { @MainActor in
                guard let self, p != self.path else { return }
                self.path = p
                self.onPathChange?(p)
            }
        }
        m.start(queue: queue)
        monitor = m
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }

    func probe() async -> ProbeResult {
        let host = self.host, port = self.port, timeout = self.timeout, queue = self.queue
        return await withCheckedContinuation { continuation in
            let params = NWParameters.tcp
            #if !targetEnvironment(simulator)
            params.requiredInterfaceType = .cellular
            #endif
            params.prohibitExpensivePaths = false
            params.prohibitConstrainedPaths = false
            let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 443,
                                          using: params)
            let once = OnceFlag()
            let started = DispatchTime.now()
            @Sendable func finish(_ result: ProbeResult) {
                guard once.claim() else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ms = Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000)
                    finish(ProbeResult(outcome: ProbeOutcome.classify(rttMs: ms), rttMs: ms))
                case .waiting, .failed:
                    // .waiting means no route right now; don't sit on it.
                    finish(ProbeResult(outcome: .fail, rttMs: nil))
                case .cancelled:
                    finish(ProbeResult(outcome: .fail, rttMs: nil))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(ProbeResult(outcome: .fail, rttMs: nil))
            }
        }
    }
}

/// Thread-safe "first caller wins" flag.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Connectivity driven by a simulated drive's scripted dead stretches.
@MainActor
final class SimulatedConnectivity: ConnectivityProvider {
    private(set) var path = CellularPath.unknown
    var onPathChange: ((CellularPath) -> Void)?
    let radio: String? = "LTE"
    private weak var source: SimulatedLocationSource?
    private var timer: Timer?

    init(source: SimulatedLocationSource) {
        self.source = source
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        guard let online = source?.current.isOnline else { return }
        let p = CellularPath(isAvailable: online, isDenied: false)
        if p != path {
            path = p
            onPathChange?(p)
        }
    }

    func probe() async -> ProbeResult {
        guard source?.current.isOnline ?? true else { return ProbeResult(outcome: .fail, rttMs: nil) }
        let rtt = Int.random(in: 60...160)
        return ProbeResult(outcome: .ok, rttMs: rtt)
    }
}
