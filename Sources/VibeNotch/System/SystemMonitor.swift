import Darwin
import Foundation
import Observation

/// CPU, memory and its pressure via Mach / sysctl APIs (no subprocesses), sampled every 5 s only while
/// running — CPU is the average over those 5 s, so the numbers stay calm; the thermal state is pushed by
/// the system. The same samples drive the process list (`onSample`).
@MainActor
@Observable
final class SystemMonitor {
    private(set) var cpu: Double = 0
    private(set) var memoryUsed: Double = 0
    private(set) var memoryTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    /// macOS itself says memory is short (Activity Monitor's red "Memory Pressure"), not the used share. Yellow is
    /// no news: it comes and goes with half of the memory still available and nothing written to disk.
    private(set) var memoryLow = false
    private(set) var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    /// Really warm (serious or critical): the only heat worth showing.
    var isHot: Bool { thermal == .serious || thermal == .critical }
    /// Worth a look: the CPU near full (red, as `Theme.load` shows it), memory short, or real heat.
    var isBusy: Bool { cpu >= 0.85 || memoryLow || isHot }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let host = mach_host_self()
    @ObservationIgnored private var lastTicks: (busy: UInt64, total: UInt64)?
    @ObservationIgnored private var thermalObserver: NSObjectProtocol?

    var isRunning: Bool { timer != nil }
    var memoryFraction: Double { memoryTotal > 0 ? min(1, memoryUsed / memoryTotal) : 0 }

    init() {
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermal = ProcessInfo.processInfo.thermalState }
        }
    }

    /// Fixed made-up numbers for `--demo` (README screenshots must not show a real machine).
    @ObservationIgnored var demo = false
    func showDemoValues(hot: Bool = false, memoryLow: Bool = false) {
        demo = true
        stop()
        memoryTotal = 24 * 1_073_741_824   // not this Mac's
        cpu = hot ? 0.64 : 0.52; memoryUsed = memoryTotal * 0.59; self.memoryLow = memoryLow; thermal = hot ? .serious : .nominal
    }

    /// Every sample, the quick first ones too: the process list is read at the same moments, so its shares and
    /// the Mac's are of the same seconds and add up.
    @ObservationIgnored var onSample: (() -> Void)?

    func start(interval: TimeInterval = 5) {
        guard !demo, timer == nil else { return }
        // CPU needs two samples: a quick second one, then the steady pace.
        sample()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if self?.timer != nil { self?.sample() } }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        t.tolerance = interval * 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastTicks = nil
    }

    private func sample() {
        Stats.add("sysSamples")
        if let c = sampleCPU(), abs(c - cpu) >= 0.005 { cpu = c }
        sampleMemory()
        samplePressure()
        onSample?()
    }

    private func sampleCPU() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), sys = UInt64(info.cpu_ticks.1), idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + sys + nice
        let total = busy + idle
        defer { lastTicks = (busy, total) }
        guard let last = lastTicks, total > last.total else { return nil }
        return min(1, Double(busy - last.busy) / Double(total - last.total))
    }

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        // Same definition as Activity Monitor's "Memory Used": app memory + wired + compressed.
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * Double(pageSize)
        if abs(used - memoryUsed) > 16_777_216 { memoryUsed = max(0, used) }
    }

    /// 1 normal, 2 warning, 4 critical (the level the system's memory-pressure notifications use).
    private func samplePressure() {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return }
        if memoryLow != (level >= 4) { memoryLow = level >= 4 }
    }
}
