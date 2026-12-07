import Foundation
import UIKit
import Darwin.Mach

final class SystemMonitor: ObservableObject {
    @Published var totalCPU: Double = 0
    @Published var eCoreCPU: Double = 0
    @Published var pCoreCPU: Double = 0
    @Published var memPercent: Int = 0
    @Published var memText: String = "0.0/5.7G"
    @Published var thermalLabel: String = "正常"
    @Published var thermalLevel: Int = 1
    @Published var batteryPercent: Int = 100

    private var prevCPUInfo: processor_info_array_t?
    private var prevCPUInfoCount: mach_msg_type_number_t = 0
    private var numCPUs: natural_t = 0

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        sampleOnce()
    }

    deinit {
        if let prev = prevCPUInfo {
            let size = vm_size_t(Int(prevCPUInfoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), size)
        }
    }

    func sampleOnce() {
        readRealCPU()
        readRealMemory()
        readThermalAndBattery()
    }

    private func readRealCPU() {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let err = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &numCPUInfo
        )
        guard err == KERN_SUCCESS, let info = cpuInfo else { return }

        if let prev = prevCPUInfo, cpuCount == numCPUs {
            var eLoads: [Double] = []
            var pLoads: [Double] = []
            var allLoads: [Double] = []

            for i in 0..<Int(cpuCount) {
                let base = Int(CPU_STATE_MAX) * i
                let user = Double(info[base + Int(CPU_STATE_USER)] - prev[base + Int(CPU_STATE_USER)])
                let sys  = Double(info[base + Int(CPU_STATE_SYSTEM)] - prev[base + Int(CPU_STATE_SYSTEM)])
                let nice = Double(info[base + Int(CPU_STATE_NICE)] - prev[base + Int(CPU_STATE_NICE)])
                let idle = Double(info[base + Int(CPU_STATE_IDLE)] - prev[base + Int(CPU_STATE_IDLE)])

                let active = max(0, user + sys + nice)
                let total = active + max(0, idle)
                let pct = total > 0 ? min(100.0, max(0.0, (active / total) * 100.0)) : 0.0
                allLoads.append(pct)

                if cpuCount >= 6 {
                    if i < 4 { eLoads.append(pct) } else { pLoads.append(pct) }
                } else {
                    eLoads.append(pct)
                    pLoads.append(pct)
                }
            }

            if !allLoads.isEmpty {
                totalCPU = allLoads.reduce(0, +) / Double(allLoads.count)
                eCoreCPU = eLoads.isEmpty ? totalCPU : eLoads.reduce(0, +) / Double(eLoads.count)
                pCoreCPU = pLoads.isEmpty ? totalCPU : pLoads.reduce(0, +) / Double(pLoads.count)
            }

            let prevSize = vm_size_t(Int(prevCPUInfoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), prevSize)
        }

        prevCPUInfo = cpuInfo
        prevCPUInfoCount = numCPUInfo
        numCPUs = cpuCount
    }

    private func readRealMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let hostPort = mach_host_self()

        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }

        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824.0

        if result == KERN_SUCCESS {
            let pageSize = Double(vm_kernel_page_size)
            let active = Double(stats.active_count) * pageSize
            let wired = Double(stats.wire_count) * pageSize
            let compressed = Double(stats.compressor_page_count) * pageSize
            let usedBytes = active + wired + compressed
            let usedGB = min(totalGB, max(0.1, usedBytes / 1_073_741_824.0))
            memPercent = min(99, max(1, Int((usedGB / totalGB) * 100.0)))
            memText = String(format: "%.1f/%.1fG", usedGB, totalGB)
        } else {
            let avail = Double(os_proc_available_memory())
            let usedGB = max(0.1, (totalBytes - avail) / 1_073_741_824.0)
            memPercent = min(99, max(1, Int((usedGB / totalGB) * 100.0)))
            memText = String(format: "%.1f/%.1fG", usedGB, totalGB)
        }
    }

    private func readThermalAndBattery() {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            thermalLevel = 1
            thermalLabel = "正常"
        case .fair:
            thermalLevel = 2
            thermalLabel = "微溫"
        case .serious:
            thermalLevel = 3
            thermalLabel = "偏熱"
        case .critical:
            thermalLevel = 4
            thermalLabel = "過熱"
        @unknown default:
            thermalLevel = 1
            thermalLabel = "正常"
        }

        let lvl = UIDevice.current.batteryLevel
        if lvl >= 0 {
            batteryPercent = Int(round(lvl * 100))
        }
    }
}
