import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import notify

/// This Mac's lid, power source and displays, kept current from the system's own notifications rather than by asking:
/// the power manager's clamshell message (IOPM.h, `kIOPMMessageClamshellStateChange`), the power-source change
/// (`kIOPSNotifyPowerSource`: AC or battery), AppKit's screen-parameters change and, only while `watchBatteryLevel` is
/// on, every battery change (`kIOPSNotifyAnyPowerSource`, which fires often).
@MainActor
final class MacPower {
    /// Nil on a Mac without a lid.
    private(set) var lidClosed: Bool?
    private(set) var power = PowerInfo(batteryPercent: nil, charging: nil, onAC: true)
    /// A display other than the built-in one is connected (asleep or not): someone may work at the Mac with the lid
    /// closed.
    private(set) var displayInUse = false
    /// The lid or the power source changed (or the battery level, while it's watched).
    var onChange: (() -> Void)?
    /// Battery level changes too: for the stay-awake battery floor, while it can matter.
    var watchBatteryLevel = false {
        didSet {
            guard watchBatteryLevel != oldValue else { return }
            if watchBatteryLevel {
                levelToken = Self.register(kIOPSNotifyAnyPowerSource) { [weak self] in self?.refresh() }
            } else if let levelToken {
                notify_cancel(levelToken)
                self.levelToken = nil
            }
        }
    }

    private var port: IONotificationPortRef?
    private var lidNotifier: io_object_t = 0
    private var sourceToken: Int32?
    private var levelToken: Int32?

    /// IOPM.h's `kIOPMMessageClamshellStateChange`, a macro Swift can't import: iokit_family_msg(sub_iokit_powermanagement, 0x100).
    nonisolated static let clamshellChanged: UInt32 = 0xE003_4100

    func start() {
        lidClosed = Self.readLid()
        power = Self.readPower()
        displayInUse = Self.readDisplayInUse()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if lidClosed != nil, let root = Self.rootDomain(), let port = IONotificationPortCreate(kIOMainPortDefault) {
            IONotificationPortSetDispatchQueue(port, .main)
            let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, lidMessage,
                                                          Unmanaged.passUnretained(self).toOpaque(), &lidNotifier)
            if status == KERN_SUCCESS {
                self.port = port
            } else {
                IONotificationPortDestroy(port)
                Log.warn("mac: no lid notifications (\(status))")
            }
            IOObjectRelease(root)
        }
        sourceToken = Self.register(kIOPSNotifyPowerSource) { [weak self] in self?.refresh() }
    }

    /// Reads the lid, the power source and the displays again; tells `onChange` when one moved.
    func refresh() {
        let lid = Self.readLid()
        let now = Self.readPower()
        let display = Self.readDisplayInUse()
        guard lid != lidClosed || now != power || display != displayInUse else { return }
        lidClosed = lid
        power = now
        displayInUse = display
        onChange?()
    }

    private static func register(_ name: String, _ handler: @escaping @MainActor () -> Void) -> Int32? {
        var token: Int32 = 0
        let status = notify_register_dispatch(name, &token, .main) { _ in MainActor.assumeIsolated { handler() } }
        guard status == NOTIFY_STATUS_OK else {
            Log.warn("mac: couldn't register for \(name) (\(status))")
            return nil
        }
        return token
    }

    // MARK: Reading

    private static func rootDomain() -> io_service_t? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        return root == 0 ? nil : root
    }

    private static func rootProperty(_ key: String) -> Any? {
        guard let root = rootDomain() else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// IOPM.h: `AppleClamshellState` is true when the lid is closed and absent without a lid.
    static func readLid() -> Bool? {
        rootProperty(kAppleClamshellStateKey) as? Bool
    }

    /// CGDirectDisplay.h: the online displays (connected, asleep or mirrored too), and whether one isn't built in.
    static func readDisplayInUse() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    /// Whether sleep is switched off now (what `pmset -a disablesleep` sets), as the power manager reports it.
    static var sleepDisabled: Bool? { rootProperty("SleepDisabled") as? Bool }

    static func readPower() -> PowerInfo {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerInfo(batteryPercent: nil, charging: nil, onAC: true)
        }
        let source = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let onAC = source == nil || source == kIOPMACPowerKey
        let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for entry in list {
            guard let description = IOPSGetPowerSourceDescription(blob, entry)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  description[kIOPSIsPresentKey] as? Bool != false,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let percent = Int((Double(current) * 100 / Double(maximum)).rounded())
            return PowerInfo(batteryPercent: percent, charging: description[kIOPSIsChargingKey] as? Bool, onAC: onAC)
        }
        return PowerInfo(batteryPercent: nil, charging: nil, onAC: onAC)
    }

    /// "MacBook Air", from the device tree's product name ("MacBook Air (M2, 2022)"); nil where there's none (Intel).
    static let model: String? = {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        let full = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        let name = full.components(separatedBy: " (").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? nil : name
    }()

    /// "27.0", or "26.1.2".
    static let osVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)" + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
    }()

    static func load() -> LoadInfo {
        var averages = [Double](repeating: 0, count: 1)
        let average = getloadavg(&averages, 1) == 1 ? averages[0] : 0
        // The kernel's level as libdispatch names it: 1 normal, 2 warning, 4 critical.
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 1
        return LoadInfo(loadAverage: (average * 100).rounded() / 100, cpuCount: ProcessInfo.processInfo.activeProcessorCount,
                        memoryPressure: pressure >= 4 ? "critical" : pressure >= 2 ? "warning" : "normal")
    }

    // MARK: Acting

    /// The one-time setup's sudoers rule lets this user run exactly these two commands without a password.
    static func setSleepDisabled(_ disabled: Bool) async -> Bool {
        await Shell.run("/usr/bin/sudo", sleepArguments(disabled), timeout: 10).ok
    }

    /// For quitting: waits for the answer, within what a newer hub allows (`HubTakeover.letGoLimit`).
    static func setSleepDisabledNow(_ disabled: Bool) -> Bool {
        Shell.runSync("/usr/bin/sudo", sleepArguments(disabled), timeout: HubTakeover.sudoLimit).ok
    }

    private static func sleepArguments(_ disabled: Bool) -> [String] {
        ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
    }

    private static var userActivity: IOPMAssertionID = 0

    /// IOPMLib.h: declaring a local user active "causes the display to power on and postpone display sleep" and needs
    /// no privileges. The id is passed back each time, as the header asks; the system lets it lapse.
    static func wakeDisplay() {
        if IOPMAssertionDeclareUserActivity("Blackhole: a phone wants the picture" as CFString, kIOPMUserActiveLocal,
                                            &userActivity) != kIOReturnSuccess {
            Log.warn("mac: couldn't wake the display")
        }
    }

    static func sleepDisplay() async throws {
        let result = await Shell.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 10)
        guard result.ok else { throw WireError.failed("macOS didn't turn the display off: \(result.err)") }
    }

    static func sleepNow() async -> Bool {
        let result = await Shell.run("/usr/bin/pmset", ["sleepnow"], timeout: 10)
        if !result.ok { Log.warn("mac: pmset sleepnow failed: \(result.err)") }
        return result.ok
    }

    /// Restart and shut down as the Apple menu does them, by asking loginwindow (apps are asked to quit first). macOS
    /// asks once, on the Mac, whether Blackhole may control loginwindow.
    static func askLoginWindow(_ event: AEEventID) async throws {
        try await Task.detached {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
            let request = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: event,
                                                 targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                                 transactionID: AETransactionID(kAnyTransactionID))
            do {
                _ = try request.sendEvent(options: [.noReply], timeout: 15)
            } catch {
                let code = (error as NSError).code
                if code == Int(errAEEventNotPermitted) {
                    throw WireError(code: "automation", message: "Allow Blackhole to control loginwindow in System Settings › Privacy & Security › Automation on the Mac.")
                }
                throw WireError.failed("macOS didn't take the request (\(code)).")
            }
        }.value
    }
}

private func lidMessage(_ refcon: UnsafeMutableRawPointer?, _ service: io_service_t, _ type: UInt32,
                        _ argument: UnsafeMutableRawPointer?) {
    guard type == MacPower.clamshellChanged, let refcon else { return }
    let power = Unmanaged<MacPower>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated { power.refresh() }
}

/// The Mac's clipboard as plain text. Since macOS 15.4 reading what other apps copied may show macOS's own paste
/// alert on the Mac (`NSPasteboard.accessBehavior`), so the read happens off the main thread: the hub keeps going
/// while the alert waits for an answer.
enum MacClipboard {
    static func read() async throws -> String? {
        guard NSPasteboard.general.accessBehavior != .alwaysDeny else {
            throw WireError(code: "clipboard", message: "Blackhole isn't allowed to read the clipboard. Allow it in System Settings › Privacy & Security on the Mac.")
        }
        return await Task.detached { NSPasteboard.general.string(forType: .string) }.value
    }

    static func write(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
