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

struct IKAboutContent: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let build: Int
        let version: String
        let notes: String
    }
    let author: String
    let wechat: String
    let intro: String
    let announcement: String
    let history: [Entry]
    static let fallback = Self(author: "亦辰", wechat: "-6-6-6666", intro: "", announcement: "", history: [])

    var valid: Bool {
        author.count <= 40 && wechat.count <= 80 && intro.count <= 200 && announcement.count <= 500 &&
        history.count <= 5 && Set(history.map(\.build)).count == history.count &&
        history.allSatisfy { $0.build > 0 && $0.version.count <= 17 && $0.notes.utf8.count <= 8000 }
    }
}

struct IKAccessPolicy: Codable, Equatable {
    let enabled: Bool
    let allowed: Bool
    let expires: Int
    let account: String
    let keyword: String
    let help: String
    let qr: String?

    var valid: Bool {
        (0...253402300799).contains(expires) && account.count <= 64 && keyword.count <= 64 &&
        help.count <= 400 && (qr.map(IKUpdateFeed.digestIsValid) ?? true)
    }
    // Only a previously verified, time-limited grant gets a grace period.
    // A fresh denial always supersedes the local copy, including during grace.
    func blocks(at date: Date = Date()) -> Bool {
        enabled && (!allowed || (expires > 0 && date.timeIntervalSince1970 >= Double(expires) + 3 * 86400))
    }
}

struct IKPluginRelease: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let version: String
    let notes: String
    let sha256: String
    var file: String? = nil

    // A label only. The URL is always assembled from the pinned origin and ID.
    var downloadName: String? {
        guard let file, file.hasSuffix("-" + version + ".deb"),
              file.range(of: #"\A[A-Za-z0-9_-]{1,32}-[0-9.]{1,23}\.deb\z"#, options: .regularExpression) != nil else { return nil }
        return file
    }

    var download: URL? {
        guard id.range(of: #"\A[a-z][a-z0-9_-]{1,31}\z"#, options: .regularExpression) != nil,
              version.range(of: #"\A[0-9]{1,5}(\.[0-9]{1,5}){0,3}\z"#, options: .regularExpression) != nil,
              !name.isEmpty, name.count <= 40, notes.count <= 200, IKUpdateFeed.digestIsValid(sha256),
              let page = IKUpdateFeed.sitePage(IKUpdateFeed.bundledAddress) else { return nil }
        return URL(string: "plugin.php?id=" + id, relativeTo: page)?.absoluteURL
    }
}

enum IKUpdateError: LocalizedError {
    case response, storage, refused, limited, throttle
    var errorDescription: String? {
        switch self {
        case .response: return "更新站返回的版本信息无效。请稍后重试。"
        case .refused: return "口令或授权码无效，请核对后重试。"
        case .limited: return "名额已满、授权过期或绑定已变更，请联系管理员。"
        case .throttle: return "尝试次数过多，请在 5 分钟后重试。"
        case .storage: return "更新设置未能保存。请重试。"
        }
    }
}

private final class IKUpdateRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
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
    static func digestIsValid(_ value: String) -> Bool {
        value.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }
    static let appID = "com.YiChen.LDDMH"
    static let installed = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    static let bundledAddress = Bundle.main.object(forInfoDictionaryKey: "IKUpdateManifestURL") as? String ?? "https://sq.momowa.cn/api.php"
    static let defaultAvatarURL = URL(string: "https://sq.momowa.cn/about-default.png")!
    static let neteasePluginURL = sitePage(bundledAddress).flatMap { URL(string: "plugin.php?id=netease", relativeTo: $0)?.absoluteURL }
    static let qqPluginURL = sitePage(bundledAddress).flatMap { URL(string: "plugin.php?id=qqmusic", relativeTo: $0)?.absoluteURL }
    static let pluginsPage = sitePage(bundledAddress).flatMap { URL(string: "#plugins", relativeTo: $0)?.absoluteURL }
    static let file = URL(fileURLWithPath: IKPreferencePathInLibrary("/var/mobile/Library", "updates"))
    static let changed = "com.ycldd.updates/verified"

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

    static func localPortrait(_ url: URL?, address: String) -> URL? {
        guard let url, let page = sitePage(address), httpsURL(url.absoluteString) != nil,
              url.host?.lowercased() == page.host?.lowercased(), (url.port ?? 443) == (page.port ?? 443),
              url.path == page.appendingPathComponent("avatar.php").path,
              url.query?.range(of: #"^file=[0-9a-f]{64}$"#, options: .regularExpression) != nil else { return nil }
        return url
    }

    struct State: Codable {
        var endpoint: String
        var release: IKRelease?
        var skipped: Int?
        var observedAt: Date? = nil
        var avatarURL: URL? = nil
        var about: IKAboutContent? = nil
        var access: IKAccessPolicy? = nil
        var plugins: [IKPluginRelease]? = nil
        var attemptedAccessCheck: Bool? = nil

        func blocksStart(installed: Int) -> Bool {
            if release?.blocks(installed) == true { return true }
            // A shortcut must not race the first request. Previously allowed
            // devices do not need a new network request to start the HUD.
            return access?.blocks() ?? (attemptedAccessCheck != true)
        }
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
        var about: IKAboutContent? = nil
        var access: IKAccessPolicy? = nil
        var plugins: [IKPluginRelease]? = nil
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
        // Optional content must not invalidate a valid update policy.
        struct Extras: Decodable { let about: IKAboutContent? }
        let about = try? JSONDecoder().decode(Extras.self, from: data).about
        struct Access: Decodable { let access: IKAccessPolicy? }
        struct Plugins: Decodable { let plugins: [IKPluginRelease]? }
        let access = try? JSONDecoder().decode(Access.self, from: data).access
        let plugins = try? JSONDecoder().decode(Plugins.self, from: data).plugins
        let validPlugins = plugins.flatMap { items in
            let ids = Set(items.map(\.id))
            // A full 0.7.89 catalog (QQ + 11 custom entries) gains NetEase on upgrade.
            let upgraded = items.count == 13 && ids.isSuperset(of: ["qqmusic", "netease"])
            return (items.count <= 12 || upgraded) && ids.count == items.count &&
                items.allSatisfy { $0.download != nil } ? items : nil
        }
        return Manifest(release: feed.release, avatarURL: (fields["avatarURL"] as? String).flatMap(httpsURL),
                        about: about?.valid == true ? about : nil, access: access?.valid == true ? access : nil,
                        plugins: validPlugins)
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
        guard localPortrait(url, address: bundledAddress) != nil else { throw IKUpdateError.response }
        var request = URLRequest(url: url)
        request.setValue("image/jpeg, image/png, image/webp;q=0.8", forHTTPHeaderField: "Accept")
        return try await read(request, limit: 4 * 1024 * 1024)
    }

    @available(iOS 15.0, *)
    static func currentPortrait() async throws -> (URL, Data)? {
        guard let page = sitePage(bundledAddress),
              let url = URL(string: "avatar.php?current=" + UUID().uuidString, relativeTo: page)?.absoluteURL
        else { throw IKUpdateError.response }
        let data = try await read(URLRequest(url: url), limit: 4 * 1024 * 1024, currentPortrait: true)
        if data.isEmpty { return nil } // Explicit 204, never inferred from a failed download.
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let target = URL(string: "avatar.php?file=" + hash, relativeTo: page)?.absoluteURL else { throw IKUpdateError.response }
        return (target, data)
    }

    @available(iOS 15.0, *)
    static func qrData(_ digest: String) async throws -> Data {
        guard digestIsValid(digest), let page = sitePage(bundledAddress),
              let url = URL(string: "avatar.php?qr=1&file=" + digest, relativeTo: page)?.absoluteURL else { throw IKUpdateError.response }
        let data = try await read(URLRequest(url: url), limit: 2 * 1024 * 1024)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else { throw IKUpdateError.response }
        return data
    }

    @available(iOS 15.0, *)
    static func authorize(token: String, input: [String: String]) async throws -> IKAccessPolicy {
        guard let page = sitePage(bundledAddress) else { throw IKUpdateError.response }
        var request = URLRequest(url: page.appendingPathComponent("authorize.php"))
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-IK-Grant")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(input)
        let data = try await read(request, limit: 8192, activation: true)
        let policy = try JSONDecoder().decode(IKAccessPolicy.self, from: data)
        guard policy.valid, policy.allowed else { throw IKUpdateError.response }
        return policy
    }

    @available(iOS 15.0, *)
    private static func read(_ request: URLRequest, limit: Int, currentPortrait: Bool = false,
                             activation: Bool = false) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: IKUpdateRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw IKUpdateError.response }
        if currentPortrait && http.statusCode == 204 { return Data() }
        if activation {
            if http.statusCode == 422 { throw IKUpdateError.refused }
            if http.statusCode == 409 { throw IKUpdateError.limited }
            if http.statusCode == 429 { throw IKUpdateError.throttle }
        }
        guard http.statusCode == 200,
              response.expectedContentLength <= limit else { throw IKUpdateError.response }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw IKUpdateError.response }
            data.append(byte)
        }
        if currentPortrait {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard !data.isEmpty, http.value(forHTTPHeaderField: "X-IK-Avatar") == digest else { throw IKUpdateError.response }
        }
        return data
    }
}

@objc(IKUpdateAccess)
final class IKUpdateAccess: NSObject {
    @objc static var changeNotification: String { IKUpdateFeed.changed }
    @objc static var cachedRequirement: Bool {
        let state = IKUpdateFeed.policy(pinned: IKUpdateFeed.bundledAddress, file: IKUpdateFeed.file)
        return state.blocksStart(installed: IKUpdateFeed.installed)
    }
}

@available(iOS 15.0, *)
@MainActor
final class IKUpdateCenter: ObservableObject {
    let address: String
    let installedVersion: String
    @Published private(set) var release: IKRelease?
    @Published private(set) var avatarURL: URL
    @Published private(set) var about: IKAboutContent
    @Published private(set) var access: IKAccessPolicy?
    @Published private(set) var plugins: [IKPluginRelease]
    @Published private(set) var authorizing = false
    @Published private(set) var authorizationMessage: String?
    @Published private(set) var firstCheckPending: Bool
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
        avatarURL = IKUpdateFeed.localPortrait(state.avatarURL, address: pinned) ?? IKUpdateFeed.defaultAvatarURL
        about = state.about.flatMap { $0.valid ? $0 : nil } ?? .fallback
        access = state.access
        firstCheckPending = state.access == nil && state.attemptedAccessCheck != true && !pinned.isEmpty
        plugins = state.plugins ?? []
        skipped = state.skipped
        checkedAt = state.observedAt
        self.installed = build
        self.installedVersion = version
        self.defaults = defaults
        self.file = file
        self.fetch = fetch
    }

    private static let grantKey = "IKInstallationGrant"
    var needsAuthorization: Bool { access?.blocks() == true }

    func rememberPortrait(_ url: URL) {
        guard url != avatarURL, url == IKUpdateFeed.defaultAvatarURL || IKUpdateFeed.localPortrait(url, address: address) != nil else { return }
        avatarURL = url
        try? saveCurrentPolicy()
    }

    func authorize(_ raw: String, submit: (String, [String: String]) async throws -> IKAccessPolicy = IKUpdateFeed.authorize) async {
        guard !checking, !authorizing, access?.enabled == true else { return }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...72).contains(code.utf8.count) else { authorizationMessage = "请填写完整的口令或授权码。"; return }
        let token = defaults.string(forKey: Self.grantKey) ??
            (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        // Persist before sending, so a lost response can be recovered by the next check.
        defaults.set(token, forKey: Self.grantKey)
        let headers = IKUsageDiagnostics.headers(defaults: defaults, version: installedVersion, build: installed)
        guard let id = headers["X-IK-Installation"], let model = headers["X-IK-Model"] else { return }
        let input = ["installation": id, "model": model, "code": code]
        authorizing = true
        authorizationMessage = nil
        defer { authorizing = false }
        do {
            let result = try await submit(token, input)
            guard result.valid, result.allowed else { throw IKUpdateError.refused }
            let old = access
            access = result
            do { try saveCurrentPolicy() }
            catch { access = old; throw error }
            if file == IKUpdateFeed.file { IKUpdateFeed.signalChange() }
        } catch {
            authorizationMessage = (error as? IKUpdateError)?.localizedDescription ?? "暂时无法验证，请检查网络后重试。"
        }
    }

    var newer: IKRelease? { release.flatMap { $0.build > installed ? $0 : nil } }
    var required: Bool { release?.blocks(installed) == true }
    var downloadPage: URL? { IKUpdateFeed.sitePage(address) }
    func showDetails() {
        guard let newer, !newer.required else { return }
        offer = true
    }
    var installedNotes: String? {
        if let release, release.build == installed { return release.notes }
        return about.history.first { $0.build == installed }?.notes
    }
    var pastUpdates: [IKAboutContent.Entry] { about.history.filter { $0.build < installed } }
    func versionTransition(to release: IKRelease) -> String {
        if installedVersion.isEmpty { return "构建 \(installed) → \(release.label)" }
        if installedVersion == release.version { return "\(installedVersion)（\(installed)） → \(release.label)" }
        return "\(installedVersion) → \(release.version)"
    }

    func downloadOpened(_ opened: Bool, for release: IKRelease) {
        guard newer == release else { return }
        if !opened { downloadMessage = "无法打开下载链接，请重试。"; return }
        downloadMessage = "已打开下载页。请点「下载安装包」，完成后按上方步骤安装。"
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
        guard !authorizing else { return }
        if checking { manual = manual || manually; return }
        defer { firstCheckPending = false }
        guard let url = IKUpdateFeed.httpsURL(address), installed > 0 else {
            message = IKUpdateError.response.localizedDescription
            return
        }
        manual = manually
        checking = true
        message = nil
        defer { checking = false; manual = false }
        do {
            var headers = manually ? [:] : IKUsageDiagnostics.headers(defaults: defaults, version: installedVersion, build: installed)
            if let token = defaults.string(forKey: Self.grantKey), IKUpdateFeed.digestIsValid(token),
               address == IKUpdateFeed.bundledAddress { headers["X-IK-Grant"] = token }
            let manifest = try await fetch(url, headers)
            if let latest = manifest.access, latest.valid { access = latest; authorizationMessage = nil }
            if let list = manifest.plugins { plugins = list }
            if release != manifest.release { downloadMessage = nil }
            release = manifest.release
            avatarURL = IKUpdateFeed.localPortrait(manifest.avatarURL, address: address) ?? IKUpdateFeed.defaultAvatarURL
            if let content = manifest.about, content.valid { about = content }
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
            if firstCheckPending && access == nil {
                // No known restriction and the site is unavailable. Unblock
                // the same offline path for shortcuts as for the settings UI.
                do {
                    try saveCurrentPolicy()
                    if file == IKUpdateFeed.file { IKUpdateFeed.signalChange() }
                } catch { message = IKUpdateError.storage.localizedDescription }
            }
        }
    }

    private func saveCurrentPolicy() throws {
        let state = IKUpdateFeed.State(endpoint: address, release: release, skipped: skipped, observedAt: checkedAt, avatarURL: avatarURL, about: about,
                                       access: access, plugins: plugins, attemptedAccessCheck: true)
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

@MainActor
final class HUDRunStatus: ObservableObject {
    @Published private(set) var state: IKHUDRunState?
    @Published private(set) var switching = false
    private var revision = 0
    private let read: @Sendable () -> IKHUDRunState
    private let setEnabled: @Sendable (Bool) -> Void

    init(read: @escaping @Sendable () -> IKHUDRunState, setEnabled: @escaping @Sendable (Bool) -> Void) {
        self.read = read
        self.setEnabled = setEnabled
    }

    func refresh(for phase: ScenePhase = .active) async {
        // The UIKit window can already be visible before didBecomeActive.
        guard phase != .background, !switching else { return }
        revision += 1
        let requested = revision
        let result = await Task.detached(priority: .userInitiated, operation: read).value
        if !Task.isCancelled && revision == requested { state = result }
    }

    func setRunning(_ on: Bool) async {
        guard !switching else { return }
        switching = true
        revision += 1
        let action = setEnabled
        await Task.detached(priority: .userInitiated) { action(on) }.value
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        switching = false
        await refresh()
    }
}

// 队列独立于主线程和配置写入队列。每次只投递一个主线程探针，每次卡顿只落一份报告。
final class NotificationEditorTrace: @unchecked Sendable {
    static let shared = NotificationEditorTrace()
    private let queue = DispatchQueue(label: "com.ycldd.editor-watchdog", qos: .utility)
    private let report: @Sendable (String) -> Void
    private var owner: UUID?
    private var entry: UInt = 0
    private var timer: DispatchSourceTimer?
    private var pending: DispatchTime?
    private var foreground = true
    private var reported = false
    private var events: [String] = []
    private var preferenceWrites = 0
    private var leaseWrites = 0

    init(report: @escaping @Sendable (String) -> Void = { NotificationEditorTrace.saveReport($0) }) {
        self.report = report
    }

    static func saveReport(_ text: String) {
        let name = "notification-editor-stall.log"
        let fm = FileManager.default
        let directories = [URL(fileURLWithPath: IKAppDataDirectory())] + fm.urls(for: .documentDirectory, in: .userDomainMask)
        for dir in directories {
            do {
                try saveReport(text, to: dir.appendingPathComponent(name))
                return
            } catch { continue }
        }
        NSLog("%@", text)
    }

    static func saveReport(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func begin(_ id: UUID, stage: String) {
        queue.async {
            self.entry &+= 1
            if self.owner != id {
                self.cancelTimer()
                self.owner = id
                self.events = []
                self.preferenceWrites = 0
                self.leaseWrites = 0
            }
            self.append(stage)
            self.arm()
        }
    }

    func record(_ stage: String, id: UUID? = nil) {
        queue.async {
            guard let owner = self.owner, id == nil || id == owner else { return }
            if stage == "prefs.write" { self.preferenceWrites += 1 }
            if stage == "lease.write" { self.leaseWrites += 1 }
            self.append(stage)
        }
    }

    func setForeground(_ active: Bool) {
        queue.async {
            self.foreground = active
            if active { self.arm() } else { self.cancelTimer() }
        }
    }

    func end(_ id: UUID) {
        queue.async {
            guard self.owner == id else { return }
            let entry = self.entry
            self.append("editor.exit")
            // 等主线程完成本轮返回。若返回时阻塞，后台仍能报告。
            DispatchQueue.main.async {
                self.queue.async {
                    guard self.owner == id && self.entry == entry else { return }
                    self.checkStall()
                    self.cancelTimer()
                    self.owner = nil
                }
            }
        }
    }

    private func append(_ event: String) {
        if events.count == 10 { events.removeFirst() }
        events.append(event)
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        pending = nil
        reported = false
    }

    private func arm() {
        guard foreground, owner != nil, timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        timer = source
        source.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in self?.probe() }
        source.resume()
    }

    private func probe() {
        guard foreground, owner != nil else { return }
        guard pending == nil else { checkStall(); return }
        let sent = DispatchTime.now()
        pending = sent
        DispatchQueue.main.async {
            self.queue.async {
                guard self.pending == sent else { return }
                self.checkStall()
                self.pending = nil
                self.reported = false
            }
        }
    }

    private func checkStall() {
        guard !reported, let sent = pending else { return }
        let ms = (DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
        guard ms >= 2000 else { return }
        reported = true
        report("\(Date()) process=settings mainWaitMs=\(ms) prefsWriteAttempts=\(preferenceWrites) leaseWriteAttempts=\(leaseWrites) stages=\(events.joined(separator: " > "))\n")
    }
}

// 同一设置窗口中的编辑页共用一个写入队列。返回、切换页面与续期按最新请求收敛。
@MainActor
final class NotificationPreviewSession: ObservableObject {
    @Published private(set) var failed = false
    private let queue = DispatchQueue(label: "com.ycldd.notification-preview", qos: .userInitiated)
    private let write: @Sendable (Bool) -> Bool
    private var owner: UUID?
    private var revision = 0
    private var requestPage: UUID?
    private var writing = false
    private var leaseDeadline = DispatchTime.now()

    init(write: @escaping @Sendable (Bool) -> Bool = { NotificationPreviewSession.writeLease($0) }) {
        self.write = write
    }

    func start(_ id: UUID) {
        guard owner != id else { return }
        owner = id
        NotificationEditorTrace.shared.record("preview.start", id: id)
        if failed { failed = false }
        request(id)
    }

    func renew(_ id: UUID) {
        guard owner == id else { return }
        NotificationEditorTrace.shared.record("preview.renew", id: id)
        request(id)
    }

    func stop(_ id: UUID) {
        guard owner == id else { return }
        NotificationEditorTrace.shared.record("preview.stop", id: id)
        owner = nil
        if failed { failed = false }
        request(id)
    }

    private func request(_ id: UUID) {
        requestPage = id
        revision += 1
        if !writing { submit() }
    }

    private func submit(stopRetries: Int = 2) {
        writing = true
        let version = revision
        let active = owner != nil
        let id = requestPage
        queue.async { [write] in
            let deadline = DispatchTime.now() + IKNotificationPreviewLeaseSeconds
            NotificationEditorTrace.shared.record("lease.write", id: id)
            let ok = write(active)
            NotificationEditorTrace.shared.record(ok ? "lease.done" : "lease.failed", id: id)
            DispatchQueue.main.async {
                self.writing = false
                if active && ok { self.leaseDeadline = deadline }
                if self.revision != version {
                    self.submit()
                } else if !active && !ok && stopRetries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard self.revision == version else { return }
                        self.submit(stopRetries: stopRetries - 1)
                    }
                } else if !active && !ok {
                    guard self.leaseDeadline > .now() else { return }
                    self.failed = true
                    DispatchQueue.main.asyncAfter(deadline: self.leaseDeadline) {
                        if self.revision == version { self.failed = false }
                    }
                } else if self.failed != !ok {
                    self.failed = !ok
                }
            }
        }
    }

    nonisolated static func writeLease(_ active: Bool, at file: URL = URL(fileURLWithPath: Store.path)
        .deletingLastPathComponent().appendingPathComponent("com.ycldd.notification-preview.plist"),
        notify: (String) -> Void = { name in
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(name as CFString), nil, nil, true)
        }) -> Bool {
        if active {
            let lease: NSDictionary = ["expires": Date().timeIntervalSince1970 + IKNotificationPreviewLeaseSeconds]
            guard lease.write(to: file, atomically: true) else { return false }
            notify("com.ycldd.preview/notification")
            return true
        }
        defer { notify("com.ycldd.preview/end") }
        if unlink(file.path) == 0 || errno == ENOENT { return true }
        // 原子写入已过期的租约。迟到的通知只会让 HUD 重新读取最新文件。
        return (["expires": 0] as NSDictionary).write(to: file, atomically: true)
    }
}

enum CapsuleStyle: String, CaseIterable, Codable {
    case lyric, hang, compact, notification
    var title: String {
        switch self {
        case .lyric: return "歌词态"
        case .hang: return "悬挂歌词"
        case .compact: return "紧凑态"
        case .notification: return "应用通知"
        }
    }
}

struct CapsuleAdjustment: Equatable {
    var x: Double, y: Double, left: Double, right: Double, top: Double, bottom: Double

    init(_ values: [String: Any] = [:]) {
        func read(_ key: String, limit: Double) -> Double {
            guard let number = values[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite else { return 0 }
            let n = number.doubleValue
            return min(limit, max(-limit, n))
        }
        x = read("x", limit: 120)
        y = read("y", limit: 120)
        let hasEdges = ["left", "right", "top", "bottom"].contains { values[$0] != nil }
        left = hasEdges ? read("left", limit: 80) : read("width", limit: 160) / 2
        right = hasEdges ? read("right", limit: 80) : left
        top = hasEdges ? read("top", limit: 80) : 0
        bottom = read(hasEdges ? "bottom" : "height", limit: 80)
    }
    var dict: [String: Double] {
        ["x": x, "y": y, "left": left, "right": right, "top": top, "bottom": bottom]
    }
}

extension Notification.Name {
}

// 与插件共用的配置文件。键名要和 Tweak/IKPrefs.m 保持一致
struct Settings {
    var enabled = true
    var notif = true
    var beadsEnabled = false
    var beadSources: Set<String> = ["com.apple.mobilesms", "com.apple.mobilemail"]
    var beadStay = 8
    var codeStyle = 0
    var codePlacement = IKCodePlacement.automatic.rawValue
    var beadColorMode = 0
    var beadColor = "#30B0C7"
    var beadHaptics = true
    var beadHideCaptured = true
    var lyric = true
    var spin = true
    var pauseStops = true
    var transitionStyle = 0    // 0 回弹下落 / 1 柔和滑入 / 2 淡入 / 3 缩放弹出 / 4 果冻
    var windowLevelBoost = 0   // 0 自动（覆盖模式最高、下挂模式标准）/ 1 更高 / 2 最高
    var placement = 0          // 0 岛下方 / 1 覆盖岛
    var coverExtraWidth = 3.0  // 覆盖模式：胶囊比开孔多出来的宽度（两侧合计）
    var coverExtraHeight = 3.0 // 覆盖模式：胶囊比开孔多出来的高度（上下合计）
    var coverOffsetY = 0.0     // 覆盖模式：整体上下修正
    var calibrateUntil = 0.0   // 在这个时刻（Unix 时间）之前，悬浮进程画出覆盖范围的描边
    var progressRing = true
    var lyricEffect = 1        // 0 无 / 1 逐行填色 / 2 淡入
    var lyricFontSize = 16.0
    var lyricFontStyle = 0
    var lyricShift = 0.0       // 歌词时间微调（秒）：正数让歌词提前，−2…2
    var lyricColorMode = 0     // 0 强调色 / 1 跟随封面 / 2 自定义
    var lyricBaseColorMode = 3 // 默认由胶囊主题决定未唱文字的透明度
    var lyricBaseColor = "#FFFFFF"
    var titleColorMode = 3     // 同上，另有 3 默认白色
    var ringColorMode = 1
    var lyricColor = "#B8F34A"
    var titleColor = "#FFFFFF"
    var artistColorMode = 0
    var artistColor = "#B8F34A"
    var ringColor = "#B8F34A"
    var lyricLines = 2
    var showPastLyrics = true
    var lyricAlignment = 0     // 0 靠左 / 1 居中（按整个胶囊的中线）/ 2 靠右 / 3 自定义
    var lyricOffsetX = 0.0     // 自定义：文字中心相对胶囊中线的左右偏移，正数向右
    var lyricOffsetY = 0.0     // 自定义：上下偏移，正数向下
    var defaultMusicView = 0   // 0 歌词态 / 1 紧凑态 / 2 悬挂歌词
    var recordIndicator = true // 录屏时在岛上提示
    var landscapeFly = true    // 横屏时消息从屏幕上方渐变透明飞过
    var landscapeFlyStyle = 1  // 0 简洁 / 1 彗星 / 2 纸飞机 / 3 跳跳 / 4 每条随机 / 5 声波
    var landscapeFlyOpacity = 100.0
    var liquidGlass = false
    var glassTintPercent = 3.0
    var landscapeGlassTintPercent = 55.0
    var glassOptics = IKDefaultGlassOptics()
    var capsuleLayouts: [String: CapsuleAdjustment] = [:]
    var fitSystemIsland = true // 覆盖模式：原生岛显示音乐活动时，紧凑态和悬挂歌词贴合原生岛的外形
    var netLyrics = false      // 联网匹配逐句歌词时间轴（可选，0.6.8 起默认关）
    var netUpcomingLyrics = false
    var hostLyrics = false     // 实验：让播放器里的插件从播放器内部读取整首歌词（悬浮进程把这个开关写进播放器容器）
    var hostLyricsEpoch = 0    // 每次打开上面的开关加一；插件因崩溃保护自动停用后，靠它变化来重新尝试
    var wechatLinkedAvatar = false
    var wechatWorkLinkedAvatar = false
    var douyinAvatarHost = ""
    var wechatAutoAvatar = true // 微信：先向系统要发送者头像，要不到再用自定义的会话头像或应用图标
    var glowBorder = false     // 流光描边：渐变沿胶囊边缘旋转
    var glowBacklight = false  // 呼吸背光：胶囊下方一团模糊的同色光，一呼一吸
    var backlightRadius = 32.0
    var glowPreset = 0         // 流光颜色预设，见 IKGlowPreset.all（0…5）
    var glowSeconds = 5.0      // 描边转一圈用时，2…12 秒
    var notifDefaultsApplied = false // “通知应用默认全部打开”是否已经做过（只做一次，之后尊重用户的选择）
    var spinSeconds = 8.0
    var notifDuration = 5.0
    var notifApps: [String] = []
    var accent = "#B8F34A"
    var notifTitleColor = "#FFFFFF"
    var notifMessageColor = "#A8A8B0"

    init() {}

    init(dict d: [String: Any]) {
        enabled = d["enabled"] as? Bool ?? enabled
        notif = d["notif"] as? Bool ?? notif
        lyric = d["lyric"] as? Bool ?? lyric
        spin = d["spin"] as? Bool ?? spin
        pauseStops = d["pauseStops"] as? Bool ?? pauseStops
        transitionStyle = d["transitionStyle"] as? Int ?? transitionStyle
        windowLevelBoost = d["windowLevelBoost"] as? Int ?? windowLevelBoost
        lyricLines = d["lyricLines"] as? Int ?? lyricLines
        showPastLyrics = d["showPastLyrics"] as? Bool ?? true
        if let choice = d["lyricAlignment"] as? Int, (0...3).contains(choice) { lyricAlignment = choice }
        lyricOffsetX = max(-120, min(120, d["lyricOffsetX"] as? Double ?? lyricOffsetX))
        lyricOffsetY = max(-12, min(12, d["lyricOffsetY"] as? Double ?? lyricOffsetY))
        if let style = d["defaultMusicView"] as? Int, (0...2).contains(style) { defaultMusicView = style }
        recordIndicator = d["recordIndicator"] as? Bool ?? recordIndicator
        landscapeFly = d["landscapeFly"] as? Bool ?? landscapeFly
        landscapeFlyStyle = d["landscapeFlyStyle"] as? Int ?? landscapeFlyStyle
        if !(0...5).contains(landscapeFlyStyle) { landscapeFlyStyle = 1 }
        func bounded(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard let value = d[key] as? Double, value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value))
        }
        landscapeFlyOpacity = bounded("landscapeFlyOpacity", 100, 0...100)
        liquidGlass = d["liquidGlass"] as? Bool ?? false
        let legacyTint = bounded("glassTintPercent", 12, 0...60)
        glassTintPercent = bounded("glassTintPercent", 3, 0...60)
        landscapeGlassTintPercent = bounded("landscapeGlassTintPercent", legacyTint == 12 ? 55 : legacyTint, 0...60)
        if let value = d["glassRefractionWidth"] as? Double { glassOptics.edgeWidth = CGFloat(value) }
        if let value = d["glassThickness"] as? Double { glassOptics.thickness = CGFloat(value) }
        if let value = d["glassRefractiveIndex"] as? Double { glassOptics.refractiveIndex = CGFloat(value) }
        if let value = d["glassStrength"] as? Double { glassOptics.strength = CGFloat(value) }
        if let value = d["glassDispersion"] as? Double { glassOptics.dispersion = CGFloat(value) }
        glassOptics = IKValidatedGlassOptics(glassOptics)
        if let layouts = d["capsuleLayouts"] as? [String: Any] {
            for style in CapsuleStyle.allCases {
                if let values = layouts[style.rawValue] as? [String: Any] {
                    capsuleLayouts[style.rawValue] = CapsuleAdjustment(values)
                }
            }
        }
        fitSystemIsland = d["fitSystemIsland"] as? Bool ?? fitSystemIsland
        netLyrics = d["networkFallbackWhenMissing"] as? Bool ?? netLyrics
        netUpcomingLyrics = d["networkForUpcomingLyrics"] as? Bool ?? false
        wechatWorkLinkedAvatar = d["wechatWorkLinkedAvatar"] as? Bool ?? false
        wechatLinkedAvatar = d["wechatLinkedAvatar"] as? Bool ?? false
        douyinAvatarHost = d["douyinAvatarHost"] as? String ?? ""
        wechatAutoAvatar = d["wechatAutoAvatar"] as? Bool ?? wechatAutoAvatar
        hostLyrics = d["hostLyrics"] as? Bool ?? hostLyrics
        hostLyricsEpoch = d["hostLyricsEpoch"] as? Int ?? hostLyricsEpoch
        glowBorder = d["glowBorder"] as? Bool ?? glowBorder
        glowBacklight = d["glowBacklight"] as? Bool ?? glowBacklight
        backlightRadius = bounded("backlightRadius", 32, 16...48)
        if let preset = d["glowPreset"] as? Int, IKGlowPreset.all.indices.contains(preset) { glowPreset = preset }
        glowSeconds = max(2, min(12, d["glowSeconds"] as? Double ?? glowSeconds))
        notifDefaultsApplied = d["notifDefaultsApplied"] as? Bool ?? notifDefaultsApplied
        placement = d["placement"] as? Int ?? placement
        coverExtraWidth = d["coverExtraWidth"] as? Double ?? coverExtraWidth
        coverExtraHeight = d["coverExtraHeight"] as? Double ?? coverExtraHeight
        coverOffsetY = d["coverOffsetY"] as? Double ?? coverOffsetY
        calibrateUntil = d["calibrateUntil"] as? Double ?? calibrateUntil
        progressRing = d["progressRing"] as? Bool ?? progressRing
        lyricEffect = d["lyricEffect"] as? Int ?? lyricEffect
        lyricFontSize = d["lyricFontSize"] as? Double ?? lyricFontSize
        if let font = d["lyricFontStyle"] as? Int, (0...3).contains(font) { lyricFontStyle = font }
        lyricShift = max(-2, min(2, d["lyricShift"] as? Double ?? lyricShift))
        lyricColorMode = d["lyricColorMode"] as? Int ?? lyricColorMode
        if let mode = d["lyricBaseColorMode"] as? Int, (0...3).contains(mode) { lyricBaseColorMode = mode }
        lyricBaseColor = d["lyricBaseColor"] as? String ?? lyricBaseColor
        titleColorMode = d["titleColorMode"] as? Int ?? titleColorMode
        if let mode = d["artistColorMode"] as? Int, (0...2).contains(mode) { artistColorMode = mode }
        artistColor = d["artistColor"] as? String ?? artistColor
        ringColorMode = d["ringColorMode"] as? Int ?? ringColorMode
        lyricColor = d["lyricColor"] as? String ?? lyricColor
        titleColor = d["titleColor"] as? String ?? d["songTitleColor"] as? String ?? titleColor
        ringColor = d["ringColor"] as? String ?? ringColor
        notifTitleColor = d["notifTitleColor"] as? String ?? notifTitleColor
        notifMessageColor = d["notifMessageColor"] as? String ?? notifMessageColor
        spinSeconds = d["spinSeconds"] as? Double ?? spinSeconds
        notifDuration = d["notifDuration"] as? Double ?? notifDuration
        notifApps = d["notifApps"] as? [String] ?? notifApps
        let previous = d["notifApps"] as? [String] ?? Array(beadSources)
        beadSources = Set((d["beadSources"] as? [String] ?? previous).map { $0.lowercased() })
            .intersection(IKBeadSourceIDs())
        beadsEnabled = d["beadsEnabled"] as? Bool ?? (notif && !notifApps.isEmpty && !beadSources.isEmpty)
        if let stay = d["beadStay"] as? Int, [0, 5, 8, 12].contains(stay) { beadStay = stay }
        if let style = d["codeStyle"] as? Int { codeStyle = IKCodeStyleForValue(style).rawValue }
        if let value = d["codePlacement"] as? Int { codePlacement = IKCodePlacementForValue(value).rawValue }
        if let mode = d["beadColorMode"] as? Int, (0...2).contains(mode) { beadColorMode = mode }
        beadColor = d["beadColor"] as? String ?? beadColor
        beadHaptics = d["beadHaptics"] as? Bool ?? beadHaptics
        beadHideCaptured = d["beadHideCaptured"] as? Bool ?? beadHideCaptured
        accent = d["accent"] as? String ?? accent
    }

    var dict: [String: Any] {
        [
            "enabled": enabled, "notif": notif, "lyric": lyric, "spin": spin,
            "beadsEnabled": beadsEnabled, "beadSources": beadSources.sorted(), "beadStay": beadStay, "codeStyle": codeStyle,
            "codePlacement": codePlacement,
            "beadColorMode": beadColorMode, "beadColor": beadColor, "beadHaptics": beadHaptics,
            "beadHideCaptured": beadHideCaptured,
            "pauseStops": pauseStops, "lyricLines": lyricLines, "showPastLyrics": showPastLyrics,
            "lyricAlignment": lyricAlignment, "defaultMusicView": defaultMusicView,
            "lyricOffsetX": lyricOffsetX, "lyricOffsetY": lyricOffsetY,
            "transitionStyle": transitionStyle, "windowLevelBoost": windowLevelBoost,
            "spinSeconds": spinSeconds, "notifDuration": notifDuration,
            "notifApps": notifApps, "accent": accent, "placement": placement, "progressRing": progressRing,
            "lyricEffect": lyricEffect, "lyricFontSize": lyricFontSize, "lyricShift": lyricShift,
            "lyricFontStyle": lyricFontStyle, "lyricBaseColorMode": lyricBaseColorMode, "lyricBaseColor": lyricBaseColor,
            "lyricColorMode": lyricColorMode, "ringColorMode": ringColorMode,
            "lyricColor": lyricColor, "ringColor": ringColor,
            "titleColorMode": titleColorMode, "titleColor": titleColor, "songTitleColor": titleColor,
            "artistColorMode": artistColorMode, "artistColor": artistColor,
            "coverExtraWidth": coverExtraWidth, "coverExtraHeight": coverExtraHeight,
            "coverOffsetY": coverOffsetY, "calibrateUntil": calibrateUntil,
            "notifTitleColor": notifTitleColor, "notifMessageColor": notifMessageColor,
            "recordIndicator": recordIndicator, "landscapeFly": landscapeFly, "landscapeFlyStyle": landscapeFlyStyle, "networkFallbackWhenMissing": netLyrics, "notifDefaultsApplied": notifDefaultsApplied,
            "networkForUpcomingLyrics": netUpcomingLyrics,
            "wechatLinkedAvatar": wechatLinkedAvatar, "wechatWorkLinkedAvatar": wechatWorkLinkedAvatar, "douyinAvatarHost": douyinAvatarHost,
            "wechatAutoAvatar": wechatAutoAvatar,
            "glowBorder": glowBorder, "glowBacklight": glowBacklight, "backlightRadius": backlightRadius,
            "landscapeFlyOpacity": landscapeFlyOpacity, "liquidGlass": liquidGlass,
            "glassTintPercent": glassTintPercent, "landscapeGlassTintPercent": landscapeGlassTintPercent,
            "glassRefractionWidth": Double(glassOptics.edgeWidth), "glassThickness": Double(glassOptics.thickness),
            "glassRefractiveIndex": Double(glassOptics.refractiveIndex), "glassStrength": Double(glassOptics.strength), "glassDispersion": Double(glassOptics.dispersion),
            "capsuleLayouts": capsuleLayouts.mapValues { $0.dict },
            "glowPreset": glowPreset, "glowSeconds": glowSeconds,
            "hostLyrics": hostLyrics, "hostLyricsEpoch": hostLyricsEpoch,
            "fitSystemIsland": fitSystemIsland,
        ]
    }

    // 当前流光预设的颜色（设置页预览用）
    var glowColors: [Color] {
        let all = IKGlowPreset.all
        return all[all.indices.contains(glowPreset) ? glowPreset : 0].colors(accent: accent)
    }

    // 设置界面里的预览没有专辑封面，“跟随封面”时用强调色代替
    func previewColor(mode: Int, custom: String) -> Color {
        switch mode {
        case 2: return Color(hex: custom)
        case 3: return .white
        default: return Color(hex: accent)
        }
    }
}

// 流光描边 / 呼吸背光的颜色预设。悬浮窗用同一组颜色，名字、顺序和色值两边要保持一致
struct IKGlowPreset: Identifiable {
    let id: Int
    let name: String
    let hex: [String]   // 空数组表示“跟随封面”

    static let all: [IKGlowPreset] = [
        IKGlowPreset(id: 0, name: "极光", hex: ["#35F2C5", "#4AA8FF", "#B36BFF", "#FF6BD6"]),
        IKGlowPreset(id: 1, name: "霓虹", hex: ["#00F0FF", "#FF2BD1", "#FFE600"]),
        IKGlowPreset(id: 2, name: "日落", hex: ["#FFB347", "#FF5E62", "#C850C0"]),
        IKGlowPreset(id: 3, name: "冰蓝", hex: ["#FFFFFF", "#7FDBFF", "#3A7BFF"]),
        IKGlowPreset(id: 4, name: "彩虹", hex: ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#5AC8FA", "#AF52DE"]),
        IKGlowPreset(id: 5, name: "跟随封面", hex: []),
    ]

    // 设置页里没有专辑封面，“跟随封面”用强调色和它的明暗变化代替
    func colors(accent: String) -> [Color] {
        if !hex.isEmpty { return hex.map { Color(hex: $0) } }
        let base = Color(hex: accent)
        return [base, base.ikAdjusted(brightness: 1.25, saturation: 0.45), base, base.ikAdjusted(brightness: 0.5)]
    }
}

enum SettingsReset {
    case glass, cover, lyricPosition, capsule(CapsuleStyle)

    /// Change only the fields owned by this button. A default configuration needs no write.
    func apply(to settings: inout Settings) -> Bool {
        let defaults = Settings()
        switch self {
        case .glass:
            guard settings.glassTintPercent != defaults.glassTintPercent ||
                    !IKEqualGlassOptics(settings.glassOptics, defaults.glassOptics) else { return false }
            settings.glassTintPercent = defaults.glassTintPercent
            settings.glassOptics = defaults.glassOptics
        case .cover:
            guard settings.coverExtraWidth != defaults.coverExtraWidth ||
                    settings.coverExtraHeight != defaults.coverExtraHeight ||
                    settings.coverOffsetY != defaults.coverOffsetY else { return false }
            settings.coverExtraWidth = defaults.coverExtraWidth
            settings.coverExtraHeight = defaults.coverExtraHeight
            settings.coverOffsetY = defaults.coverOffsetY
        case .lyricPosition:
            guard settings.lyricOffsetX != defaults.lyricOffsetX ||
                    settings.lyricOffsetY != defaults.lyricOffsetY else { return false }
            settings.lyricOffsetX = defaults.lyricOffsetX
            settings.lyricOffsetY = defaults.lyricOffsetY
        case .capsule(let style):
            guard let adjustment = settings.capsuleLayouts[style.rawValue],
                  adjustment != CapsuleAdjustment() else { return false }
            settings.capsuleLayouts.removeValue(forKey: style.rawValue)
        }
        return true
    }
}

enum SettingsResetResult {
    case restored, alreadyDefault, saveFailed
}

final class Store: ObservableObject {
    static let path = IKSettingsFile()
    static let darwinName = "com.ycldd.prefs/changed"
    static let demoDarwinName = "com.ycldd.demo/transition"
    // 悬浮进程自己改了配置（点按岛切换播放样式后写回“默认播放样式”）时发这个通知
    static let hudDarwinName = "com.ycldd.prefs/hud-changed"

    private let preferencesPath: String
    private let writer = DispatchQueue(label: "com.ycldd.settings-write", qos: .userInitiated)
    private var editingSlider = false
    private var applyingPickerColor = false
    private var pendingEdits = false
    private var writingEdits = false
    private var pendingSave: DispatchWorkItem?
    private var writeVersion: UInt = 0
    var cachedNotificationApps: [AppInfo]?

    @Published var s = Settings() {
        didSet {
            let styleChanged = oldValue.defaultMusicView != s.defaultMusicView
            if (editingSlider || applyingPickerColor) && !styleChanged {
                pendingEdits = true
                scheduleEditSave()
            } else {
                save(writeStyle: styleChanged)
            }
        }
    }
    @Published var saveFailed = false
    // 启动时配置文件里的通知应用列表是不是空的（文件不存在也算空）。在 init 里第一次写文件之前记下来
    let notifAppsEmptyAtLaunch: Bool

    init(preferencesPath: String = Store.path) {
        self.preferencesPath = preferencesPath
        let d = NSDictionary(contentsOfFile: preferencesPath) as? [String: Any]
        notifAppsEmptyAtLaunch = ((d?["notifApps"] as? [String]) ?? []).isEmpty
        if let d = d {
            s = Settings(dict: d)
        }
        // 上次如果在校准时被杀掉，描边不能一直留在屏幕上
        if s.calibrateUntil != 0 {
            s.calibrateUntil = 0
            save()
        }
        guard preferencesPath == Store.path else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer = observer else { return }
                let store = Unmanaged<Store>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { store.reloadHUDKeys() }
            },
            Store.hudDarwinName as CFString, nil, .deliverImmediately)
    }

    deinit {
        if preferencesPath == Store.path {
            CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        }
    }

    // 把悬浮进程会改的键从配置文件读回来（现在只有“默认播放样式”：在岛上点按 / 长按切换后，设置里的选中项跟着变）。
    // 只读这几个键，不整份覆盖：其余的值以设置界面里正在编辑的为准。App 回到前台时也调一次，后台期间的通知可能收不到
    func reloadHUDKeys() {
        guard let d = NSDictionary(contentsOfFile: preferencesPath) as? [String: Any] else { return }
        if let style = d["defaultMusicView"] as? Int, (0...2).contains(style), style != s.defaultMusicView {
            s.defaultMusicView = style
        }
    }

    // 让悬浮进程用当前选中的过渡动画把“出现 → 收起”演示一遍。配置已经在改动时写入并通知过了
    func demoTransition() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Store.demoDarwinName as CFString), nil, nil, true)
    }

    // 校准描边：开着的时候定期续期，关掉或离开页面时清零
    var calibrating: Bool { s.calibrateUntil > Date().timeIntervalSince1970 }

    func setCalibrating(_ on: Bool) {
        s.calibrateUntil = on ? Date().timeIntervalSince1970 + 90 : 0
    }

    private func scheduleEditSave() {
        guard pendingEdits, !writingEdits, pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingSave = nil
            self.pendingEdits = false
            self.writingEdits = true
            self.writeVersion &+= 1
            let version = self.writeVersion, snapshot = self.s
            self.writer.async {
                let ok = self.persist(snapshot, writeStyle: false)
                DispatchQueue.main.async {
                    self.writingEdits = false
                    if version == self.writeVersion { self.reportSave(ok) }
                    self.scheduleEditSave()
                }
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30, execute: work)
    }

    func setSliderEditing(_ editing: Bool) {
        editingSlider = editing
        if !editing { flushPendingEdits() }
    }

    func setNotifications(_ enabled: Bool, for installed: Set<String>) {
        let selected = Set(s.notifApps)
        let next = enabled ? selected.union(installed) : selected.subtracting(installed)
        if next != selected { s.notifApps = next.sorted() }
    }

    func adjustment(for style: CapsuleStyle, field: WritableKeyPath<CapsuleAdjustment, Double>) -> Binding<Double> {
        let key = style.rawValue
        return Binding(get: { self.s.capsuleLayouts[key]?[keyPath: field] ?? 0 }, set: { value in
            guard value.isFinite, (self.s.capsuleLayouts[key]?[keyPath: field] ?? 0) != value else { return }
            self.s.capsuleLayouts[key, default: CapsuleAdjustment()][keyPath: field] = value
        })
    }

    func colorSelection(for field: WritableKeyPath<Settings, String>) -> Binding<Color> {
        Binding(get: { Color(hex: self.s[keyPath: field]) }, set: { color in
            let hex = color.hexString
            guard self.s[keyPath: field].caseInsensitiveCompare(hex) != .orderedSame else { return }
            // ColorPicker 连续回调且没有拖动结束事件。每次更新预览，写盘由共享队列限频。
            self.applyingPickerColor = true
            defer { self.applyingPickerColor = false }
            self.s[keyPath: field] = hex
        })
    }

    func flushPendingEdits() {
        if pendingEdits || writingEdits { save() }
    }

    func restore(_ scope: SettingsReset) -> SettingsResetResult {
        let retrying = saveFailed
        var next = s
        let changed = scope.apply(to: &next)
        if changed {
            s = next
            // A drag can still be active when a second finger taps Restore.
            if pendingEdits { save() }
        } else if retrying || pendingEdits || writingEdits {
            save()
        }
        if saveFailed { return .saveFailed }
        return changed || retrying ? .restored : .alreadyDefault
    }

    private func reportSave(_ ok: Bool) {
        let failed = !ok
        if saveFailed != failed { saveFailed = failed }
    }

    // Releasing the slider, leaving the editor and ordinary switches promise
    // a durable final value. Serialize those commits after any preview write.
    private func save(writeStyle: Bool = false) {
        pendingSave?.cancel()
        pendingSave = nil
        pendingEdits = false
        writeVersion &+= 1
        let snapshot = s
        reportSave(writer.sync { persist(snapshot, writeStyle: writeStyle) })
    }

    private func persist(_ snapshot: Settings, writeStyle: Bool) -> Bool {
        NotificationEditorTrace.shared.record("prefs.write")
        var merged = NSDictionary(contentsOfFile: preferencesPath) as? [String: Any] ?? [:]
        for key in ["beadTapCopy", "beadCopyInForeground", "beadCopyVerifiedEnvironment"] {
            merged.removeValue(forKey: key)
        }
        for (key, value) in snapshot.dict {
            if key == "defaultMusicView", !writeStyle, merged[key] != nil { continue }
            merged[key] = value
        }
        guard (merged as NSDictionary).write(toFile: preferencesPath, atomically: true) else { return false }
        if preferencesPath == Store.path {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(Store.darwinName as CFString), nil, nil, true)
        }
        return true
    }
}

extension Settings {
    func notificationSampleFrame(viewport: CGSize, cutout: CGRect) -> CGRect {
        guard viewport.width > 0 && viewport.height > 0 else { return .zero }
        let cover = placement == 1
        let baseHeight = cover ? max(20, cutout.height + coverExtraHeight) + 55 : 58
        let wide = max(1, min(viewport.width - 40, 360))
        // 页内壁纸上只有待机开孔。顶部悬浮窗按设备当前的系统岛占宽计算。
        let coverWidth = IKCoverWidth(viewport.width, cutout.width, cutout.height, coverExtraHeight, coverExtraWidth, baseHeight)
        let baseWidth = cover ? min(viewport.width - 12, max(wide, coverWidth)) : wide
        let baseY = cover ? cutout.midY - (baseHeight - 55) / 2 : cutout.maxY + 7
        let delta = capsuleLayouts[CapsuleStyle.notification.rawValue] ?? CapsuleAdjustment()
        let x = IKAdjustSpan((viewport.width - baseWidth) / 2, baseWidth, delta.left, delta.right,
                             delta.x, IKNotificationMinimumWidth, viewport.width)
        let y = IKAdjustSpan(baseY, baseHeight, delta.top, delta.bottom, delta.y,
                             IKNotificationMinimumHeight, viewport.height)
        let frame = CGRect(x: x.origin, y: y.origin, width: x.length, height: y.length)
        return cover ? IKNotificationCoverFrame(frame, cutout, viewport, cutout.width, coverExtraHeight, coverExtraWidth) : frame
    }
}

enum SettingsRoute: Hashable, Codable {
    case notifications, codes, lyrics, cover, appearance, about
    case layout(CapsuleStyle)
    case app(String)

    static func validPrefix(_ routes: [Self]) -> [Self] {
        guard let first = routes.first else { return [] }
        switch first {
        case .layout, .app: return []
        default: break
        }
        guard routes.count > 1 else { return [first] }
        let next = routes[1]
        switch (first, next) {
        case (.notifications, .app(let id)) where !id.isEmpty && id.utf8.count <= 255:
            return [first, next]
        case (.notifications, .layout(.notification)), (.appearance, .layout):
            return [first, next]
        case (.lyrics, .layout(let style)) where style != .notification:
            return [first, next]
        default: return [first]
        }
    }
}

// A legacy UIWindow hosts this NavigationStack. Store its route separately
// from HUD preferences, including an inset-relative offset for each stack level.
@MainActor
final class SettingsNavigation: ObservableObject {
    enum LifecycleEvent: String, Codable { case launch, background, foreground }
    private struct Visit: Codable {
        let event: LifecycleEvent
        let date: Date
        let pid: Int32
        let depth: Int
    }
    private struct Bookmark: Codable { var path: [SettingsRoute]; var offsets: [CGFloat] }
    private static let key = "IKSettingsNavigation.v1"
    private static let visitsKey = "IKSettingsLifecycle.v1"
    private let defaults: UserDefaults
    @Published private(set) var path: [SettingsRoute]
    private var offsets: [CGFloat]
    private var attachments: [Int: ScrollPosition] = [:]
    private(set) var editorID = UUID()

    private var visits: [Visit] {
        defaults.data(forKey: Self.visitsKey).flatMap { try? JSONDecoder().decode([Visit].self, from: $0) } ?? []
    }

    func recordLifecycle(_ event: LifecycleEvent) {
        var recent = Array(visits.suffix(11))
        recent.append(Visit(event: event, date: Date(), pid: ProcessInfo.processInfo.processIdentifier, depth: path.count))
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: Self.visitsKey) }
    }

    var lifecycleReport: String? {
        let recent = visits.suffix(12)
        guard !recent.isEmpty else { return nil }
        let clock = DateFormatter()
        clock.dateFormat = "MM-dd HH:mm:ss"
        let lines = recent.map { "\(clock.string(from: $0.date)) settings event=\($0.event.rawValue) pid=\($0.pid) depth=\($0.depth)" }
        return (["设置主程序最近的切换记录"] + lines).joined(separator: "\n")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Bookmark.self, from: $0) }
        let restored = SettingsRoute.validPrefix(saved?.path ?? [])
        path = restored
        offsets = (0...restored.count).map { level in
            guard let values = saved?.offsets, values.indices.contains(level), values[level].isFinite else { return 0 }
            return max(0, values[level])
        }
    }

    func navigate(_ routes: [SettingsRoute], active: Bool = true) {
        let next = SettingsRoute.validPrefix(routes)
        guard active, path != next else { return }
        captureCurrentOffset()
        let shared = zip(path, next).prefix { $0.0 == $0.1 }.count
        attachments = attachments.filter { $0.key <= shared }
        offsets = Array(offsets.prefix(shared + 1)) + Array(repeating: 0, count: next.count - shared)
        if next.count == shared, let parent = attachments[shared]?.view {
            attachments[shared] = ScrollPosition(parent, target: offsets[shared])
        }
        if path.last == .layout(.notification) { NotificationEditorTrace.shared.record("navigation.close", id: editorID) }
        if next.last == .layout(.notification) {
            editorID = UUID()
            NotificationEditorTrace.shared.begin(editorID, stage: "navigation.open")
        }
        path = next
        persist()
    }

    func attach(_ scroll: UIScrollView, route: SettingsRoute?) {
        let level: Int
        if let route {
            guard let i = path.firstIndex(of: route) else { return }
            level = i + 1
        } else { level = 0 }
        if let previous = attachments[level] {
            if previous.view === scroll {
                previous.restoreAfterLayout()
                return
            }
            if level == path.count, let offset = previous.position { offsets[level] = offset }
        }
        attachments[level] = ScrollPosition(scroll, target: offsets[level])
    }

    func savePosition() {
        captureCurrentOffset()
        persist()
    }

    private func captureCurrentOffset() {
        // Parent lists can already have been dismantled or laid out at zero.
        // Their last visible positions were captured when pushing the child.
        if let value = attachments[path.count]?.position { offsets[path.count] = value }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Bookmark(path: path, offsets: offsets)) {
            defaults.set(data, forKey: Self.key)
        }
    }

    // Lists can initially contain only their loading row. Wait for their
    // content to reach the saved position, yielding immediately to a drag.
    @MainActor private final class ScrollPosition: NSObject {
        weak var view: UIScrollView?
        private var target: CGFloat?
        private var sizeChange: NSKeyValueObservation?
        private var scheduled = false
        var position: CGFloat? {
            if let target { return target }
            guard let view, view.bounds.height > 0 else { return nil }
            return max(0, view.contentOffset.y + view.adjustedContentInset.top)
        }

        init(_ view: UIScrollView, target: CGFloat) {
            self.view = view
            super.init()
            guard target > 0 else { return }
            self.target = target
            view.panGestureRecognizer.addTarget(self, action: #selector(dragged))
            sizeChange = view.observe(\.contentSize) { [weak self] _, _ in
                DispatchQueue.main.async { self?.restore() }
            }
            restoreAfterLayout()
        }

        func restoreAfterLayout() {
            guard target != nil, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.scheduled = false
                self?.restore()
            }
        }

        @objc private func dragged() {
            if view?.panGestureRecognizer.state == .began { finish() }
        }

        private func restore() {
            guard let view, let target, view.bounds.height > 0 else { return }
            if view.isTracking || view.isDragging { finish(); return }
            let top = view.adjustedContentInset.top
            let available = max(0, top + view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
            let y = min(target, available) - top
            if abs(view.contentOffset.y - y) > 0.25 {
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
            }
            if available >= target { finish() }
        }

        private func finish() {
            target = nil
            sizeChange = nil
            view?.panGestureRecognizer.removeTarget(self, action: #selector(dragged))
        }
    }
}

struct AppInfo: Identifiable {
    let id: String
    let name: String
    let icon: UIImage?
}

struct NotificationAppList {
    enum Phase { case loading, ready, failed }
    private(set) var apps: [AppInfo] = []
    var phase = Phase.loading
    var showsProgress: Bool { phase == .loading && apps.isEmpty }

    mutating func finish(_ result: [AppInfo]) {
        if result.isEmpty {
            phase = .failed
        } else {
            apps = result
            phase = .ready
        }
    }
}

enum AppList {
    // 安全地读私有属性：属性不存在时返回 nil，而不是抛异常
    private static func read(_ obj: NSObject, _ key: String) -> Any? {
        obj.responds(to: NSSelectorFromString(key)) ? obj.value(forKey: key) : nil
    }

    // 通过 LSApplicationWorkspace 读取已安装的应用。
    // 巨魔安装的应用在系统里登记为 System 类型，所以不能只取 User 类型；
    // 这里取所有未隐藏的应用，自己安装的（含巨魔安装的）排在前面，系统自带的排在后面。
    // icons 为 NO 时不取图标，只要应用列表（启动时“默认全部打开”用，快很多）
    static func load(icons: Bool = true) -> [AppInfo] {
        guard let cls = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let ws = cls.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject,
              let proxies = ws.perform(NSSelectorFromString("allApplications"))?.takeUnretainedValue() as? [NSObject]
        else { return [] }

        let scale = UIScreen.main.scale
        var mine: [AppInfo] = []
        var system: [AppInfo] = []
        for p in proxies {
            guard let id = read(p, "applicationIdentifier") as? String else { continue }
            if let tags = read(p, "appTags") as? [String], tags.contains("hidden") { continue }
            let name = (read(p, "localizedName") as? String) ?? id
            if name.isEmpty { continue }
            let path = (read(p, "bundleURL") as? URL)?.path ?? ""
            let installed = (read(p, "applicationType") as? String) == "User" || path.contains("/containers/Bundle/Application/")
            let icon = icons ? UIImage._applicationIconImage(forBundleIdentifier: id, format: 0, scale: scale) : nil
            let info = AppInfo(id: id, name: name, icon: icon)
            if installed { mine.append(info) } else { system.append(info) }
        }
        let byName: (AppInfo, AppInfo) -> Bool = { $0.name.localizedCompare($1.name) == .orderedAscending }
        return mine.sorted(by: byName) + system.sorted(by: byName)
    }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    // 转成 #RRGGBB，写进配置文件
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        let c: (CGFloat) -> Int = { Int((max(0, min(1, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
    // 同一色相的明暗变化：两个参数是乘在原来的亮度、饱和度上的系数
    func ikAdjusted(brightness: CGFloat, saturation: CGFloat = 1) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        return Color(hue: Double(h), saturation: Double(max(0, min(1, s * saturation))),
                     brightness: Double(max(0, min(1, b * brightness))))
    }
}
