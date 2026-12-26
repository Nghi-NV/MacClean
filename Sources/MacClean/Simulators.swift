import Foundation

/// Reads and removes iOS simulators through `simctl`, which knows their real names.
enum Simulators {
    struct Device {
        let udid, name, runtime: String   // runtime: "iOS 27.0"
        let runtimeID: String
        let booted: Bool
        let lastUsed: Date?
        let apps: [String]
        var path: String { "\(Simulators.devicesDir)/\(udid)" }
    }
    struct Runtime {
        let id, runtimeID, name: String   // name: "iOS 18.3.1"
        let size: Int64
        let lastUsed: Date?
        let asset: String?                // folder in AssetsV2
    }

    static let devicesDir = Scanner.home.path + "/Library/Developer/CoreSimulator/Devices"

    static func load() -> (devices: [Device], runtimes: [Runtime]) {
        let list = json(["simctl", "list", "-j", "devices"])?["devices"] as? [String: [[String: Any]]] ?? [:]
        let iso = ISO8601DateFormatter()
        let devices = list.flatMap { rt, ds in
            ds.compactMap { d -> Device? in
                guard let udid = d["udid"] as? String, let name = d["name"] as? String else { return nil }
                let dir = "\(devicesDir)/\(udid)"
                // simctl often omits the boot date; device.plist is rewritten on every boot
                let plist = (try? FileManager.default.attributesOfItem(atPath: dir + "/device.plist"))?[.modificationDate] as? Date
                let last = (d["lastBootedAt"] as? String).flatMap(iso.date(from:)) ?? plist
                return Device(udid: udid, name: name, runtime: pretty(rt), runtimeID: rt,
                              booted: d["state"] as? String != "Shutdown", lastUsed: last, apps: apps(dir))
            }
        }
        let runtimes = (json(["simctl", "runtime", "list", "-j"]) ?? [:]).values.compactMap { v -> Runtime? in
            guard let r = v as? [String: Any], let id = r["identifier"] as? String, let rid = r["runtimeIdentifier"] as? String,
                  r["deletable"] as? Bool != false else { return nil }
            let os = pretty(rid).split(separator: " ").first.map(String.init) ?? "iOS"
            let image = r["parentImagePath"] as? String ?? r["path"] as? String ?? ""
            let asset = image.range(of: ".asset").map { String(image[..<$0.upperBound]) }
            return Runtime(id: id, runtimeID: rid, name: "\(os) \(r["version"] as? String ?? "")",
                           size: (r["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
                           lastUsed: (r["lastUsedAt"] as? String).flatMap(iso.date(from:)), asset: asset)
        }
        return (devices, runtimes)
    }

    /// Returns an error message, or nil on success.
    static func delete(device udid: String) -> String? { run(["simctl", "delete", udid]) }
    static func delete(runtime id: String) -> String? { run(["simctl", "runtime", "delete", id]) }

    /// "iPhone13,2 26.6.1 (23G83)" → "iPhone 12 · iOS 26.6.1", for folders of real devices.
    static func realDevice(_ folder: String) -> String? {
        let p = folder.split(separator: " ")
        guard p.count >= 2, p[0].contains(",") else { return nil }
        return "\(models[String(p[0])] ?? String(p[0])) · \(p[0].hasPrefix("Watch") ? "watchOS" : "iOS") \(p[1])"
    }
    private static let models: [String: String] = {
        let types = json(["simctl", "list", "-j", "devicetypes"])?["devicetypes"] as? [[String: Any]] ?? []
        return Dictionary(types.compactMap { t in
            guard let m = t["modelIdentifier"] as? String, let n = t["name"] as? String else { return nil }
            return (m, n)
        }, uniquingKeysWith: { a, _ in a })
    }()

    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-3" → "iOS 18.3"
    private static func pretty(_ id: String) -> String {
        let p = (id.split(separator: ".").last ?? "").split(separator: "-")
        guard let os = p.first else { return id }
        return "\(os == "xrOS" ? "visionOS" : String(os)) \(p.dropFirst().joined(separator: "."))"
    }

    private static func apps(_ dir: String) -> [String] {
        let fm = FileManager.default, root = dir + "/data/Containers/Bundle/Application"
        let names = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).flatMap { a in
            ((try? fm.contentsOfDirectory(atPath: root + "/" + a)) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        return Set(names).filter { !$0.hasSuffix("-Runner") }.sorted()
    }

    private static func json(_ args: [String]) -> [String: Any]? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard FileManager.default.fileExists(atPath: "/Library/Developer/CoreSimulator"), (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func run(_ args: [String]) -> String? {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        do { try p.run() } catch { return error.localizedDescription }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? nil : String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
