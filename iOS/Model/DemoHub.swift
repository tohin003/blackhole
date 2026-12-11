import UIKit

/// The demo (`-demo YES`, debug builds only): a made-up fleet that answers requests itself, so every screen can be
/// shown and tested in a simulator with no Mac. `-demoEmpty YES` starts with no Macs. Nothing connects. A release build
/// has no made-up Macs or date, and no Mac in it is ever a demo one.
enum DemoHub {
    #if DEBUG
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "demo") }

    static let signingExpiry = Date.now.addingTimeInterval(4.6 * 86_400)

    /// A laptop online with its lid closed, a locked desktop, and an offline one.
    static func fleet(empty: Bool) -> [MacConnection] {
        guard !empty else { return [] }
        let air = HubInfo(macName: "MacBook Air", user: "sam", version: "1.0", tailscaleName: "macbook-air.tail4f2.ts.net",
                          tailscaleIP: "100.88.12.4", port: WireProtocol.defaultPort, screenRecording: true,
                          accessibility: true,
                          renewal: RenewalInfo(installedAt: .now.addingTimeInterval(-2.4 * 86_400), expiresAt: signingExpiry,
                                               lastAttempt: .now.addingTimeInterval(-2.4 * 86_400),
                                               lastResult: "Renewed and installed.", lastSucceeded: true, running: false,
                                               autoRenew: true, lastReason: "auto"),
                          clients: 1, screenSharing: true, privacyScreen: false, id: "demo-air", kind: "laptop",
                          model: "MacBook Air", osVersion: "27.0",
                          power: PowerInfo(batteryPercent: 82, charging: false, onAC: false), lidClosed: true,
                          stayAwake: StayAwakeInfo(enabled: true, armed: true, active: true, note: nil),
                          load: LoadInfo(loadAverage: 0.9, cpuCount: 8, memoryPressure: "normal"), autoLink: true)
        let studio = HubInfo(macName: "Mac mini", user: "sam", version: "1.0", tailscaleName: "mac-mini.tail4f2.ts.net",
                             tailscaleIP: "100.88.12.9", port: WireProtocol.defaultPort, screenRecording: true,
                             accessibility: false, renewal: nil, clients: 2, screenSharing: true, privacyScreen: true,
                             id: "demo-studio", kind: "desktop", model: "Mac mini", osVersion: "27.0",
                             power: PowerInfo(batteryPercent: nil, charging: nil, onAC: true), lidClosed: nil,
                             stayAwake: nil, load: LoadInfo(loadAverage: 3.1, cpuCount: 10, memoryPressure: "warning"),
                             autoLink: true)
        func record(_ id: String, _ name: String, custom: String? = nil, kind: String, model: String) -> MacRecord {
            MacRecord(id: id, name: name, customName: custom, hosts: ["\(id).tail4f2.ts.net"], port: WireProtocol.defaultPort,
                      kind: kind, model: model, tokenAccount: "demo")
        }
        return [
            MacConnection(record: record("demo-air", "MacBook Air", kind: "laptop", model: "MacBook Air"),
                          demo: (.online(host: "macbook-air.tail4f2.ts.net"), air)),
            MacConnection(record: record("demo-studio", "Mac mini", custom: "Studio", kind: "desktop", model: "Mac mini"),
                          demo: (.online(host: "100.88.12.9"), studio)),
            MacConnection(record: record("demo-home", "iMac", custom: "Home", kind: "desktop", model: "iMac"),
                          demo: (.offline(reason: "Can't reach it. Check that Tailscale is on here and on the Mac, and that the Mac is awake."), nil)),
        ]
    }

    static func findings(_ macs: [MacConnection]) -> [PeerFinding] {
        var list = macs.map { mac in
            PeerFinding(peer: TailnetPeer(name: mac.record.name, dnsName: mac.record.hosts.first,
                                          ip: "100.88.12.\(mac.id.count)", online: mac.isOnline), status: .linked)
        }
        list.append(PeerFinding(peer: TailnetPeer(name: "MacBook Pro", dnsName: "macbook-pro.tail4f2.ts.net",
                                                  ip: "100.88.12.30", online: true), status: .notInstalled))
        list.append(PeerFinding(peer: TailnetPeer(name: "Office Mac", dnsName: "office-mac.tail4f2.ts.net",
                                                  ip: "100.88.12.31", online: true), status: .needsPairing))
        return list
    }
    #else
    static let isOn = false
    #endif

    /// The made-up Mac's volume, mute and brightness, as changed from the phone.
    static var levels = MacLevels(volume: 0.62, muted: false, brightness: 0.45)

    /// What the made-up Mac says to a request.
    static func answer(_ method: String, params: JSONValue, mac: MacConnection) -> JSONValue {
        let enabled = (try? params.decode(ScreenSharingParams.self))?.enabled ?? false
        var hub = mac.hub
        let result: any Encodable
        switch method {
        case Method.screenPrivacy:
            hub?.privacyScreen = enabled
            result = hub
        case Method.screenSharing:
            hub?.screenSharing = enabled
            result = hub
        case Method.macStayAwake:
            let lidClosed = hub?.lidClosed == true
            hub?.stayAwake?.enabled = enabled
            hub?.stayAwake?.active = enabled && lidClosed
            result = hub
        case Method.macRenewAuto:
            hub?.renewal?.autoRenew = enabled
            result = hub
        case Method.macStatus:
            result = hub
        case Method.macLevels:
            if let change = try? params.decode(MacLevelsParams.self) {
                levels.volume = change.volume ?? levels.volume
                levels.muted = change.muted ?? levels.muted
                levels.brightness = change.brightness ?? levels.brightness
            }
            result = levels
        case Method.macClipboardGet:
            result = ClipboardText(text: "Hello from \(mac.name)")
        case Method.screenDisplays:
            result = [DemoScreen.display]
        case Method.screenSpace:
            if let target = (try? params.decode(ScreenSpaceParams.self))?.targetIndex { DemoScreen.currentSpace = target }
            result = [DemoScreen.display]
        case Method.tailnetPeers:
            result = [TailnetPeer]()
        case Method.macRenew:
            result = OKResult(message: "Renewing on \(mac.name).")
        case Method.macPermission:
            result = OKResult(message: "Asked on \(mac.name).")
        default:
            result = OKResult()
        }
        return (try? JSONValue(encoding: result)) ?? .null
    }
}

/// The made-up Mac screen the demo and the layout harness show: wallpaper, a menu bar, a window and the Dock, over a
/// faint grid so a zoom shows.
enum DemoScreen {
    static var currentSpace = 0

    static var display: DisplayInfo {
        let titles: [String?] = [nil, nil, "Terminal"]
        return DisplayInfo(id: 1, name: "Built-in Display", width: 1600, height: 1000, isMain: true,
                           spaces: titles.enumerated().map { index, title in
                               SpaceInfo(id: UInt64(index + 1), index: index, isFullscreen: title != nil,
                                         isCurrent: index == currentSpace, title: title)
                           })
    }

    static let image = makeImage(aspect: 1.6)

    /// `-demoPing 80 -demoDelay 150`: a slower link's numbers, for the badge's other colours.
    static let stats = StreamStats(framesPerSecond: 60, megabitsPerSecond: 6.2, codec: "HEVC 4:4:4", path: "Direct",
                                   delayMs: UserDefaults.standard.double(forKey: "demoDelay") > 0
                                       ? UserDefaults.standard.double(forKey: "demoDelay") : 38)
    static let roundTripMs: Double? = UserDefaults.standard.double(forKey: "demoPing") > 0
        ? UserDefaults.standard.double(forKey: "demoPing") : nil

    static func makeImage(aspect: CGFloat) -> UIImage {
        let size = CGSize(width: 1600, height: (1600 / aspect).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = [UIColor(red: 0.10, green: 0.16, blue: 0.36, alpha: 1).cgColor,
                          UIColor(red: 0.42, green: 0.26, blue: 0.52, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height),
                                                     options: [])
            }
            UIColor(white: 1, alpha: 0.06).setFill()
            for x in stride(from: 0, to: size.width, by: 100) { context.fill(CGRect(x: x, y: 0, width: 2, height: size.height)) }
            for y in stride(from: 0, to: size.height, by: 100) { context.fill(CGRect(x: 0, y: y, width: size.width, height: 2)) }
            // The menu bar.
            UIColor(white: 1, alpha: 0.16).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: 34))
            UIColor(white: 1, alpha: 0.85).setFill()
            for (index, width) in [26.0, 70, 46, 46, 60].enumerated() {
                context.fill(CGRect(x: 24 + Double(index) * 90, y: 12, width: width, height: 10))
            }
            // A window, as a terminal.
            let window = CGRect(x: 220, y: 110, width: 900, height: min(560, size.height - 260))
            UIColor(white: 0.12, alpha: 1).setFill()
            UIBezierPath(roundedRect: window, cornerRadius: 18).fill()
            for (index, color) in [UIColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill()
                UIBezierPath(ovalIn: CGRect(x: window.minX + 22 + CGFloat(index) * 30, y: window.minY + 17,
                                            width: 18, height: 18)).fill()
            }
            UIColor(white: 0.75, alpha: 1).setFill()
            for (row, width) in [620.0, 480, 700, 300, 560, 640, 420, 520, 380, 600].enumerated()
            where 90 + Double(row) * 40 < window.height - 30 {
                context.fill(CGRect(x: window.minX + 40, y: window.minY + 90 + Double(row) * 40, width: width, height: 14))
            }
            // The Dock.
            let dock = CGRect(x: size.width / 2 - 360, y: size.height - 110, width: 720, height: 90)
            UIColor(white: 1, alpha: 0.25).setFill()
            UIBezierPath(roundedRect: dock, cornerRadius: 26).fill()
            let icons: [UIColor] = [.systemBlue, .systemGray, .systemOrange, .systemGreen, .systemPurple, .systemTeal,
                                    .systemPink, .systemIndigo, .systemYellow]
            for (index, color) in icons.enumerated() {
                color.setFill()
                UIBezierPath(roundedRect: CGRect(x: dock.minX + 20 + CGFloat(index) * 77, y: dock.minY + 12, width: 66,
                                                 height: 66), cornerRadius: 15).fill()
            }
        }
    }
}
