import SwiftUI
import notify
import CryptoKit

// MARK: - 发布服务

struct IKRelease: Codable, Equatable {
    let version: String
    let build: Int
    let required: Bool
    let downloadURL: URL
    let notes: String

    var label: String { "\(version)（\(build)）" }
    func blocks(_ installed: Int) -> Bool { required && installed > 0 && build > installed }
    var valid: Bool {
        (1...2_147_483_647).contains(build) && notes.utf8.count <= 8000 &&
        version.range(of: #"^[0-9]{1,5}(\.[0-9]{1,5}){0,2}$"#, options: .regularExpression) != nil &&
        IKUpdateFeed.httpsURL(downloadURL.absoluteString) != nil
    }
}

enum IKUpdateError: LocalizedError {
    case response, storage
    var errorDescription: String? {
        switch self {
        case .response: return "更新站返回的版本信息无效。请稍后重试。"
        case .storage: return "更新设置未能保存。请重试。"
        }
    }
}

private final class IKUpdateRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Neither diagnostics nor the avatar request should leave the pinned site.
        completionHandler(nil)
    }
}

enum IKUsageDiagnostics {
    static let installation = "IKUsageInstallation"

    @MainActor private static func installationID(_ defaults: UserDefaults) -> UUID {
        if let saved = defaults.string(forKey: installation).flatMap(UUID.init(uuidString:)) { return saved }
        let id = UUID()
        defaults.set(id.uuidString, forKey: installation)
        return id
    }

    static func diagnosticCode(for identifier: String) -> String? {
        guard let id = UUID(uuidString: identifier) else { return nil }
        let digest = SHA256.hash(data: Data(id.uuidString.lowercased().utf8))
        return digest.prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    @MainActor static func headers(defaults: UserDefaults = .standard, version: String, build: Int) -> [String: String] {
        let id = installationID(defaults)
        var system = utsname()
        let model = uname(&system) == 0 ? withUnsafeBytes(of: &system.machine) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        } : "unknown"
        return ["X-IK-Installation": id.uuidString, "X-IK-Model": model,
                "X-IK-iOS": UIDevice.current.systemVersion, "X-IK-Version": version, "X-IK-Build": String(build)]
    }
}

enum IKUpdateFeed {
    static let appID = "com.YiChen.LDDMH"
    static let installed = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    static let bundledAddress = Bundle.main.object(forInfoDictionaryKey: "IKUpdateManifestURL") as? String ?? "https://sq.momowa.cn/api.php"
    static let defaultAvatarURL = Bundle.main.bundleURL.appendingPathComponent("Settings.bundle/AboutAvatar.png")
    static let file = URL(fileURLWithPath: "/var/mobile/Library/Preferences/com.islandkit.updates.plist")
    static let changed = "com.islandkit.updates/verified"

    static func httpsURL(_ text: String) -> URL? {
        guard text.utf8.count <= 2048, !text.contains("\\"), text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              let c = URLComponents(string: text), c.scheme?.lowercased() == "https", c.host?.isEmpty == false,
              c.user == nil, c.password == nil, c.fragment == nil else { return nil }
        return c.url
    }

    static func sitePage(_ address: String) -> URL? {
        guard let url = httpsURL(address), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        return parts.url?.deletingLastPathComponent().appendingPathComponent("", isDirectory: true)
    }

    static func hostedAvatar(_ candidate: URL?) -> URL? {
        guard let url = candidate, let endpoint = sitePage(bundledAddress)?.appendingPathComponent("avatar.php"),
              let query = url.query, query.range(of: #"\Afile=[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              url.absoluteString == endpoint.absoluteString + "?" + query else { return nil }
        return url
    }

    struct State: Codable {
        var endpoint: String
        var release: IKRelease?
        var skipped: Int?
        var observedAt: Date? = nil
        var avatarURL: URL? = nil
    }

    static func observation(after previous: Date?) -> Date {
        // New requests may also arrive after the device clock has moved back.
        max(Date(), previous?.addingTimeInterval(0.000001) ?? .distantPast)
    }

    static func saved(at file: URL) -> State? {
        guard let data = try? Data(contentsOf: file), let state = try? PropertyListDecoder().decode(State.self, from: data),
              state.release?.valid != false else { return nil }
        return state
    }

    static func policy(pinned: String, file: URL) -> State {
        let settings = saved(at: file)
        let endpoint = pinned
        var result = settings.flatMap { $0.endpoint == endpoint ? $0 : nil }
            ?? State(endpoint: endpoint)
        // Import a newer 0.7.80 HUD observation only for the same bundled site.
        if !endpoint.isEmpty, let hud = saved(at: file.appendingPathExtension("hud")), hud.endpoint == endpoint,
           let date = hud.observedAt, date > (result.observedAt ?? .distantPast) {
            result.release = hud.release
            result.observedAt = date
        }
        return result
    }

    static func signalChange() {
        notify_post(changed)
    }

    struct Manifest {
        var release: IKRelease?
        var avatarURL: URL? = nil
    }

    static func decode(_ data: Data) throws -> Manifest {
        struct Feed: Decodable {
            let schema: Int
            let appId: String
            let release: IKRelease?
        }
        guard data.count <= 32_768, let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              fields["release"] != nil, let feed = try? JSONDecoder().decode(Feed.self, from: data),
              feed.schema == 1, feed.appId == appID, feed.release?.valid != false else { throw IKUpdateError.response }
        return Manifest(release: feed.release, avatarURL: hostedAvatar((fields["avatarURL"] as? String).flatMap(httpsURL)))
    }

    @available(iOS 15.0, *)
    static func fetch(_ endpoint: URL, headers: [String: String] = [:]) async throws -> Manifest {
        var request = URLRequest(url: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let data = try await read(request, limit: 32_768)
        return try decode(data)
    }

    @available(iOS 15.0, *)
    static func avatarData(_ url: URL) async throws -> Data {
        guard hostedAvatar(url) != nil else { throw IKUpdateError.response }
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let bytes = try await read(request, limit: 4 * 1024 * 1024)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard url.query == "file=" + digest else { throw IKUpdateError.response }
        return bytes
    }

    @available(iOS 15.0, *)
    private static func read(_ request: URLRequest, limit: Int) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: IKUpdateRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= limit else { throw IKUpdateError.response }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw IKUpdateError.response }
            data.append(byte)
        }
        return data
    }
}

@objc(IKUpdateAccess)
final class IKUpdateAccess: NSObject {
    @objc static var changeNotification: String { IKUpdateFeed.changed }
    @objc static var cachedRequirement: Bool {
        IKUpdateFeed.policy(pinned: IKUpdateFeed.bundledAddress, file: IKUpdateFeed.file)
            .release?.blocks(IKUpdateFeed.installed) == true
    }
}

@available(iOS 15.0, *)
@MainActor
final class IKUpdateCenter: ObservableObject {
    let address: String
    let installedVersion: String
    @Published private(set) var release: IKRelease?
    @Published private(set) var avatarURL: URL
    @Published private(set) var checking = false
    @Published private(set) var offer = false
    @Published private(set) var message: String?
    @Published private(set) var downloadMessage: String?
    @Published private(set) var checkedAt: Date?
    private let installed: Int
    private let defaults: UserDefaults
    private let file: URL
    private let fetch: (URL, [String: String]) async throws -> IKUpdateFeed.Manifest
    private var skipped: Int?
    private var deferredBuild: Int?
    private var started = false
    private var backgrounded = false
    private var manual = false

    init(pinned: String = IKUpdateFeed.bundledAddress, build: Int = IKUpdateFeed.installed,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         defaults: UserDefaults = .standard,
         file: URL = IKUpdateFeed.file, fetch: @escaping (URL, [String: String]) async throws -> IKUpdateFeed.Manifest = IKUpdateFeed.fetch) {
        let state = IKUpdateFeed.policy(pinned: pinned, file: file)
        address = pinned
        release = state.release
        avatarURL = IKUpdateFeed.hostedAvatar(state.avatarURL) ?? IKUpdateFeed.defaultAvatarURL
        skipped = state.skipped
        checkedAt = state.observedAt
        self.installed = build
        self.installedVersion = version
        self.defaults = defaults
        self.file = file
        self.fetch = fetch
    }

    var newer: IKRelease? { release.flatMap { $0.build > installed ? $0 : nil } }
    var required: Bool { release?.blocks(installed) == true }
    // A cached package can be replaced while the update notice is on screen.
    var downloadPage: URL? { IKUpdateFeed.sitePage(address) }
    func versionTransition(to release: IKRelease) -> String {
        if installedVersion.isEmpty { return "构建 \(installed) → \(release.label)" }
        if installedVersion == release.version { return "\(installedVersion)（\(installed)） → \(release.label)" }
        return "\(installedVersion) → \(release.version)"
    }

    func downloadOpened(_ opened: Bool, for release: IKRelease) {
        guard newer == release else { return }
        downloadMessage = opened
            ? "已打开下载页。请点「下载安装包」，完成后按上方步骤安装。"
            : "无法打开下载页，请重试。"
    }
    private var shouldOffer: Bool {
        guard let update = newer else { return false }
        return !update.required && skipped != update.build && deferredBuild != update.build
    }
    var statusText: String {
        if checking { return "正在检查…" }
        if let message { return message }
        if let newer { return "可更新至 \(newer.label)" }
        if checkedAt != nil {
            guard let release else { return "更新站尚未发布版本" }
            return release.build == installed ? "已是最新版本" : "当前构建高于站点版本"
        }
        return "尚未检查"
    }

    func launch() async {
        guard !started else { return }
        started = true
        await check()
    }

    func enteredBackground() { backgrounded = true }

    func reopened() async {
        guard backgrounded else { return }
        backgrounded = false
        if started { await check() }
        else { await launch() }
    }

    func check(manually: Bool = false) async {
        if checking { manual = manual || manually; return }
        guard let url = IKUpdateFeed.httpsURL(address), installed > 0 else {
            message = IKUpdateError.response.localizedDescription
            return
        }
        manual = manually
        checking = true
        message = nil
        defer { checking = false; manual = false }
        do {
            let headers = manually ? [:] : IKUsageDiagnostics.headers(defaults: defaults, version: installedVersion, build: installed)
            let manifest = try await fetch(url, headers)
            if release != manifest.release { downloadMessage = nil }
            release = manifest.release
            avatarURL = manifest.avatarURL ?? IKUpdateFeed.defaultAvatarURL
            checkedAt = IKUpdateFeed.observation(after: checkedAt)
            offer = !manual && shouldOffer
            do {
                try saveCurrentPolicy()
                if file == IKUpdateFeed.file { IKUpdateFeed.signalChange() }
            } catch {
                message = "已检查，但本次结果未能保存。"
            }
        } catch {
            message = (error as? IKUpdateError)?.localizedDescription ?? "无法取得版本信息，请检查网络后重试。"
        }
    }

    private func saveCurrentPolicy() throws {
        let state = IKUpdateFeed.State(endpoint: address, release: release, skipped: skipped, observedAt: checkedAt,
                                      avatarURL: avatarURL == IKUpdateFeed.defaultAvatarURL ? nil : avatarURL)
        do { try PropertyListEncoder().encode(state).write(to: file, options: .atomic) }
        catch { throw IKUpdateError.storage }
    }

    func skip() {
        guard let update = newer, !update.required else { return }
        skipped = update.build
        do {
            try saveCurrentPolicy()
            offer = false
        } catch {
            later()
            message = "本次已跳过，下次启动时可能再次提示。"
        }
    }
    func later() {
        if offer { deferredBuild = newer?.build }
        offer = false
    }
}
