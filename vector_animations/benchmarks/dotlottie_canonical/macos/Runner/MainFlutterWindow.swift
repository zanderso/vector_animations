import Cocoa
import Darwin
import FlutterMacOS
import os.signpost

private struct ProcessCpuSnapshot {
  let userUs: Int64
  let sysUs: Int64
  let wallNs: UInt64
}

private struct ProcessMemSnapshot {
  let physFootprintBytes: UInt64
  let residentBytes: UInt64
  let residentPeakBytes: UInt64
}

private func captureCpu() -> ProcessCpuSnapshot {
  var ru = rusage()
  getrusage(RUSAGE_SELF, &ru)
  let userUs = Int64(ru.ru_utime.tv_sec) * 1_000_000 + Int64(ru.ru_utime.tv_usec)
  let sysUs = Int64(ru.ru_stime.tv_sec) * 1_000_000 + Int64(ru.ru_stime.tv_usec)
  return ProcessCpuSnapshot(
    userUs: userUs,
    sysUs: sysUs,
    wallNs: DispatchTime.now().uptimeNanoseconds
  )
}

private func captureMem() -> ProcessMemSnapshot {
  var vmInfo = task_vm_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride
  )
  let kr = withUnsafeMutablePointer(to: &vmInfo) { ptr in
    ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), iptr, &count)
    }
  }
  if kr == KERN_SUCCESS {
    return ProcessMemSnapshot(
      physFootprintBytes: vmInfo.phys_footprint,
      residentBytes: vmInfo.resident_size,
      residentPeakBytes: vmInfo.resident_size_peak
    )
  }
  return ProcessMemSnapshot(physFootprintBytes: 0, residentBytes: 0, residentPeakBytes: 0)
}

private func emitStdout(_ line: String) {
  fputs(line + "\n", stdout)
  fflush(stdout)
}

class MainFlutterWindow: NSWindow {
  private let signpostLog = OSLog(subsystem: "com.example.a2a", category: .pointsOfInterest)
  private var coldStartEnded = false
  private var steadyStartCpu: ProcessCpuSnapshot?
  private var steadyStartMem: ProcessMemSnapshot?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    // Fixed deterministic 720x960 portrait window for 2x3 animation grid.
    let targetFrame = NSRect(x: 80, y: 80, width: 720, height: 960)
    self.contentViewController = flutterViewController
    self.setFrame(targetFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "a2a/trace",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "beginAsync":
        let args = call.arguments as? [String: Any]
        let name = args?["name"] as? String ?? "a2a"
        let spid = OSSignpostID(log: self.signpostLog)
        os_signpost(.begin, log: self.signpostLog, name: "a2a", signpostID: spid, "%{public}s", name)
        if name == "a2a_steady_state" {
          self.steadyStartCpu = captureCpu()
          self.steadyStartMem = captureMem()
        }
        result(nil)

      case "endAsync":
        let args = call.arguments as? [String: Any]
        let name = args?["name"] as? String ?? "a2a"
        let spid = OSSignpostID(log: self.signpostLog)
        os_signpost(.end, log: self.signpostLog, name: "a2a", signpostID: spid, "%{public}s", name)
        if name == "a2a_steady_state", let start = self.steadyStartCpu {
          let end = captureCpu()
          let memEnd = captureMem()
          let memStart = self.steadyStartMem ?? memEnd
          let wallMs = Double(end.wallNs &- start.wallNs) / 1_000_000.0
          let userMs = Double(end.userUs - start.userUs) / 1_000.0
          let sysMs = Double(end.sysUs - start.sysUs) / 1_000.0
          let totalCpuMs = userMs + sysMs
          let cpuPct1Core = wallMs > 0 ? (100.0 * totalCpuMs / wallMs) : 0.0
          let physMb = Double(memEnd.physFootprintBytes) / 1_048_576.0
          let physStartMb = Double(memStart.physFootprintBytes) / 1_048_576.0
          let rssMb = Double(memEnd.residentBytes) / 1_048_576.0
          let rssPeakMb = Double(memEnd.residentPeakBytes) / 1_048_576.0
          let json = String(
            format: "{\"wallMs\":%.1f,\"userCpuMs\":%.3f,\"sysCpuMs\":%.3f,\"totalCpuMs\":%.3f,\"cpuPct1Core\":%.2f,\"physFootprintStartMb\":%.2f,\"physFootprintMb\":%.2f,\"rssMb\":%.2f,\"rssPeakMb\":%.2f}",
            wallMs, userMs, sysMs, totalCpuMs, cpuPct1Core, physStartMb, physMb, rssMb, rssPeakMb
          )
          emitStdout("A2A_MACOS_METRICS \(json)")
        }
        result(nil)

      case "markFullyDrawn":
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- AppDelegate.launchStartNs) / 1_000_000.0
        if !self.coldStartEnded {
          self.coldStartEnded = true
          os_signpost(.event, log: self.signpostLog, name: "a2a_fully_drawn")
        }
        result(elapsedMs)

      case "getElapsedMs":
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- AppDelegate.launchStartNs) / 1_000_000.0
        result(elapsedMs)

      case "logLine":
        if let args = call.arguments as? [String: Any], let line = args["line"] as? String {
          emitStdout(line)
        }
        result(nil)

      case "notifyDone":
        result(nil)
        if ProcessInfo.processInfo.environment["A2A_AUTO_EXIT"] == "1" {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.terminate(nil)
          }
        }

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
