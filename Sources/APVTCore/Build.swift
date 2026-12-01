import APVTModel
import Foundation

/// `apvt run`: build an Xcode project's app with xcodebuild, then `apvt launch` it. What an agent
/// otherwise spends turns on: finding the scheme, the destination and the built .app, and
/// reading a build log for the few lines that matter.
public struct BuildOptions: Sendable {
    public var project: String?
    public var workspace: String?
    public var scheme: String?
    public var configuration: String
    /// `ios-simulator` or `macos`; nil: what the scheme builds for.
    public var platform: String?
    public var device: String?
    public var directory: String

    public init(project: String?, workspace: String?, scheme: String?, configuration: String = "Debug",
                platform: String?, device: String?, directory: String) {
        self.project = project
        self.workspace = workspace
        self.scheme = scheme
        self.configuration = configuration
        self.platform = platform
        self.device = device
        self.directory = directory
    }
}

public struct BuildReport: Sendable, Codable {
    public var scheme: String
    public var configuration: String
    public var platform: String
    public var destination: String
    /// The simulator built for (launch on the same one).
    public var deviceUDID: String?
    public var app: String
    public var seconds: Double
    public var warnings: [String]
}

/// A build that failed, with the lines that say why.
public struct BuildFailure: Error, Sendable {
    public var scheme: String
    public var errors: [String]
    /// The end of the log, when no line says `error:`.
    public var tail: [String]
}

public enum XcodeBuild {
    /// The container to build: the one given, the only workspace, or the only project in the
    /// directory.
    static func container(_ options: BuildOptions) throws -> (flag: String, path: String) {
        if let workspace = options.workspace { return ("-workspace", workspace) }
        if let project = options.project { return ("-project", project) }
        let dir = URL(fileURLWithPath: options.directory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let workspaces = names.filter { $0.hasSuffix(".xcworkspace") }.sorted()
        let projects = names.filter { $0.hasSuffix(".xcodeproj") }.sorted()
        if workspaces.count == 1 { return ("-workspace", dir.appending(path: workspaces[0]).path) }
        if workspaces.isEmpty, projects.count == 1 { return ("-project", dir.appending(path: projects[0]).path) }
        if workspaces.count + projects.count > 1 {
            throw APVTError(.usage, "more than one Xcode project or workspace in \(options.directory); say which",
                            fix: workspaces.map { "--workspace \($0)" } + projects.map { "--project \($0)" })
        }
        var fix = ["cd <the folder with the .xcodeproj>   # or --project path/to/App.xcodeproj"]
        if names.contains("project.yml") { fix.insert("xcodegen generate   # project.yml is here", at: 0) }
        if names.contains("Package.swift") { fix.append("a Swift package alone has no app to launch: open it in an Xcode project with an app target") }
        throw APVTError(.usage, "no .xcodeproj or .xcworkspace in \(options.directory)", fix: fix)
    }

    static func xcodebuild(_ arguments: [String], timeout: TimeInterval = 120) throws -> Shell.Result {
        try Shell.run("/usr/bin/xcrun", ["xcodebuild"] + arguments, timeout: timeout)
    }

    static func scheme(_ options: BuildOptions, _ container: (flag: String, path: String)) throws -> String {
        if let scheme = options.scheme { return scheme }
        let result = try xcodebuild([container.flag, container.path, "-list", "-json"])
        guard let data = result.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = (json["workspace"] ?? json["project"]) as? [String: Any] else {
            throw APVTError(.environment, "xcodebuild -list failed for \(container.path)",
                            why: result.stderr.split(separator: "\n").suffix(3).joined(separator: " "))
        }
        let schemes = inner["schemes"] as? [String] ?? []
        let name = URL(fileURLWithPath: container.path).deletingPathExtension().lastPathComponent
        if schemes.count == 1 { return schemes[0] }
        if schemes.contains(name) { return name }
        throw APVTError(.usage, schemes.isEmpty ? "\(container.path) has no schemes" : "\(schemes.count) schemes; say which",
                        fix: schemes.isEmpty ? ["open it in Xcode once (it creates the schemes), or xcodegen generate"] : schemes.map { "--scheme \"\($0)\"" })
    }

    /// The app target's build settings.
    static func settings(_ container: (flag: String, path: String), scheme: String, configuration: String) throws -> [String: String] {
        let result = try xcodebuild([container.flag, container.path, "-scheme", scheme, "-configuration", configuration, "-showBuildSettings", "-json"])
        guard let data = result.stdout.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw APVTError(.environment, "xcodebuild -showBuildSettings failed for scheme \(scheme)",
                            why: result.stderr.split(separator: "\n").filter { $0.contains("error") }.prefix(3).joined(separator: " "))
        }
        let targets = list.compactMap { $0["buildSettings"] as? [String: String] }
        guard let app = targets.first(where: { $0["WRAPPER_EXTENSION"] == "app" }) else {
            throw APVTError(.usage, "scheme \(scheme) builds no app",
                            why: "its targets: " + list.compactMap { $0["target"] as? String }.joined(separator: ", "),
                            fix: ["--scheme <the app's scheme>"])
        }
        return app
    }

    /// Builds; on success the .app's path.
    public static func build(_ options: BuildOptions) throws -> BuildReport {
        let container = try container(options)
        let scheme = try scheme(options, container)
        let settings = try settings(container, scheme: scheme, configuration: options.configuration)
        let supported = (settings["SUPPORTED_PLATFORMS"] ?? settings["PLATFORM_NAME"] ?? "").split(separator: " ").map(String.init)
        let platform: String
        if let p = options.platform {
            platform = p
        } else if options.device != nil || (supported.contains("iphonesimulator") && !supported.contains("macosx")) {
            platform = Snapshot.iOSSimulator
        } else if supported.contains("macosx") && !supported.contains("iphonesimulator") {
            platform = Snapshot.macOS
        } else if supported.contains("macosx") && supported.contains("iphonesimulator") {
            throw APVTError(.usage, "scheme \(scheme) builds for iOS and macOS; say which",
                            fix: ["--platform ios-simulator", "--platform macos"])
        } else {
            throw APVTError(.usage, "scheme \(scheme) builds for \(supported.joined(separator: ", ")), not for the iOS Simulator or macOS")
        }
        let destination: String
        let destinationName: String
        let products = settings["BUILD_DIR"] ?? ""
        let productName = settings["FULL_PRODUCT_NAME"] ?? "\(scheme).app"
        let app: String
        var udid: String?
        if platform == Snapshot.iOSSimulator {
            let device = try Simctl.resolveBooted(options.device)
            destination = "id=\(device.udid)"
            udid = device.udid
            destinationName = "\(device.name) (\(device.runtime))"
            app = "\(products)/\(options.configuration)-iphonesimulator/\(productName)"
        } else {
            var info = utsname()
            uname(&info)
            let arch = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            destination = "platform=macOS,arch=\(arch)"
            destinationName = "this Mac (\(arch))"
            app = "\(products)/\(options.configuration)/\(productName)"
        }
        let start = Date()
        let result = try xcodebuild([container.flag, container.path, "-scheme", scheme, "-configuration", options.configuration,
                                     "-destination", destination, "build", "-quiet"], timeout: 3600)
        let seconds = Date().timeIntervalSince(start)
        let lines = (result.stdout + "\n" + result.stderr).split(separator: "\n").map(String.init)
        let cwd = FileManager.default.currentDirectoryPath + "/"
        func shortened(_ line: String) -> String { line.replacingOccurrences(of: cwd, with: "") }
        var seen = Set<String>()
        let errors = lines.filter { $0.contains(": error:") || $0.hasPrefix("error:") }.map(shortened).filter { seen.insert($0).inserted }
        let warnings = lines.filter { $0.contains(": warning:") }.map(shortened).filter { seen.insert($0).inserted }
        guard result.ok else {
            throw BuildFailure(scheme: scheme, errors: errors, tail: errors.isEmpty ? Array(lines.suffix(25)).map(shortened) : [])
        }
        guard FileManager.default.fileExists(atPath: app) else {
            throw APVTError(.environment, "the build succeeded but \(app) is not there",
                            fix: ["apvt launch <path of the built .app>   # it is under Build/Products in the DerivedData folder"])
        }
        return BuildReport(scheme: scheme, configuration: options.configuration, platform: platform, destination: destinationName,
                           deviceUDID: udid, app: app, seconds: seconds, warnings: warnings)
    }
}
