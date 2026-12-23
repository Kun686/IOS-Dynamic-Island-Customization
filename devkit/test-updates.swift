import Foundation

@main
struct UpdateTests {
    static let endpoint = "https://updates.example.test/api.php"

    static func release(_ build: Int, _ required: Bool) -> IKRelease {
        IKRelease(version: "0.8.0", build: build, required: required,
                  downloadURL: URL(string: "https://downloads.example.test/island.tipa")!, notes: "本版说明")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.count >= 4 {
            // The real URLSession transport talks to the ephemeral PHP test server.
            if CommandLine.arguments[2] == "usage" {
                let name = "ik.usage.fixture." + UUID().uuidString
                let defaults = UserDefaults(suiteName: name)!
                defer { defaults.removePersistentDomain(forName: name) }
                let url = URL(string: CommandLine.arguments[1])!
                let first = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.84", build: 106)
                defaults.set(false, forKey: "IKShareUsageDiagnostics")
                let second = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.84", build: 106)
                precondition(first == second && UUID(uuidString: first["X-IK-Installation"]!) != nil)
                precondition(first.count == 5 && first["X-IK-Build"] == "106" && first["X-IK-Version"] == "0.7.84")
                _ = try await IKUpdateFeed.fetch(url, headers: first)
                _ = try await IKUpdateFeed.fetch(url, headers: second)
                _ = try await IKUpdateFeed.fetch(url)
                print("Swift usage transport: first open, legacy preferences, stable installation and manual check passed")
                return
            }
            if CommandLine.arguments[2] == "error" {
                do {
                    _ = try await IKUpdateFeed.fetch(URL(string: CommandLine.arguments[1])!)
                    preconditionFailure("Unavailable site accepted as a release")
                } catch IKUpdateError.response {
                    print("Swift client classified HTTP \(CommandLine.arguments[3]) as a check failure")
                }
                return
            }
            let manifest = try await IKUpdateFeed.fetch(URL(string: CommandLine.arguments[1])!)
            let item = manifest.release
            if CommandLine.arguments.count == 5 {
                precondition(manifest.avatarURL?.absoluteString == CommandLine.arguments[4])
            }
            precondition((item?.build ?? 0) == Int(CommandLine.arguments[2]))
            precondition((item?.required ?? false) == (CommandLine.arguments[3] == "required"))
            print("Swift client decoded live website response: build=\(item?.build ?? 0) required=\(item?.required ?? false)")
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("policy.plist")
        var result: IKRelease? = release(102, false)
        let picture = URL(string: "https://updates.example.test/avatar.php?file=" + String(repeating: "a", count: 64))!
        let about = IKAboutContent(author: "测试", wechat: "sample", intro: "简介", announcement: "公告",
            history: [.init(build: 101, version: "0.7.82", notes: "已安装版"), .init(build: 99, version: "0.7.80", notes: "旧版本")])
        var avatar: URL? = picture
        var failure: Error?, calls = 0
        var observedHeaders = [[String: String]]()
        var firstResponse: CheckedContinuation<Void, Never>?
        let suite = "IKUpdateNoticeTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(IKUsageDiagnostics.diagnosticCode(for: "98D008FD-6B86-418C-BA12-B8AE2FFA3ACF") == "1DAC654C")
        precondition(IKUsageDiagnostics.diagnosticCode(for: "") == nil)
        precondition(defaults.string(forKey: IKUsageDiagnostics.installation) == nil)
        func center(_ installed: Int = 101) -> IKUpdateCenter {
            IKUpdateCenter(pinned: endpoint, build: installed, version: "0.7.82", defaults: defaults, file: file, fetch: { url, headers in
                precondition(url.absoluteString == endpoint)
                observedHeaders.append(headers)
                calls += 1
                if calls == 1 { await withCheckedContinuation { firstResponse = $0 } }
                if let failure { throw failure }
                return IKUpdateFeed.Manifest(release: result, avatarURL: avatar, about: about)
            })
        }
        let plist = NSDictionary(contentsOfFile: "Resources/Info.plist")!
        precondition(plist["IKUpdateManifestURL"] as? String == "https://sq.momowa.cn/api.php")
        let other = IKUpdateFeed.State(endpoint: "https://old.example.test/api.php", release: release(999, true))
        try PropertyListEncoder().encode(other).write(to: file)
        let first = center()
        precondition(!first.required && first.address == endpoint && first.avatarURL == IKUpdateFeed.defaultAvatarURL)
        let launching = Task { await first.launch() }
        for _ in 0..<100 where firstResponse == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(first.checking && firstResponse != nil && !first.required)
        await first.check(manually: true)
        firstResponse?.resume()
        await launching.value
        await first.launch()
        await first.reopened()
        precondition(calls == 1 && !first.offer && first.newer?.build == 102 && first.avatarURL == picture)
        first.enteredBackground()
        await first.reopened()
        await first.reopened()
        precondition(calls == 2 && first.offer)
        let optional = first.newer!
        precondition(first.versionTransition(to: optional) == "0.7.82 → 0.8.0")
        precondition(first.downloadPage?.absoluteString == "https://updates.example.test/")
        precondition(first.installedNotes == "已安装版" && first.pastUpdates.map(\.notes) == ["旧版本"])
        first.downloadOpened(false, for: optional)
        precondition(first.downloadMessage?.contains("无法打开") == true)
        first.downloadOpened(true, for: optional)
        precondition(first.downloadMessage?.contains("已打开下载页") == true)
        await first.check()
        precondition(first.downloadMessage?.contains("已打开下载页") == true)
        first.later()
        await first.check()
        precondition(!first.offer)
        let again = center()
        await again.launch()
        precondition(again.offer)
        again.skip()
        let skipped = center()
        await skipped.launch()
        precondition(!skipped.offer && skipped.avatarURL == picture)
        await skipped.check(manually: true)
        precondition(observedHeaders.first?["X-IK-Installation"] != nil && observedHeaders.last?.isEmpty == true)
        precondition(!skipped.offer && skipped.newer?.build == 102)
        skipped.showDetails()
        precondition(skipped.offer)
        skipped.later()
        result = release(102, true)
        skipped.enteredBackground()
        await skipped.reopened()
        precondition(skipped.required && !skipped.offer)
        skipped.skip()
        precondition(skipped.required)
        failure = URLError(.notConnectedToInternet)
        let cached = center()
        await cached.launch()
        precondition(cached.required && cached.avatarURL == picture && cached.message != nil)
        precondition(cached.about == about)
        precondition(!center(102).required)
        failure = nil
        result = nil
        avatar = nil
        await cached.check()
        precondition(!cached.required && cached.avatarURL == IKUpdateFeed.defaultAvatarURL && cached.statusText.contains("尚未发布"))
        await first.check()
        precondition(first.downloadMessage == nil)
        avatar = picture
        await cached.check(manually: true)
        precondition(cached.avatarURL == picture && center().avatarURL == picture && cached.release == nil)
        print("Pinned site, one cold check, real reopen only, manual coalescing, skip, offline mandate and independent avatar passed")

        let errors: [Error] = [URLError(.notConnectedToInternet), URLError(.timedOut),
                               URLError(.serverCertificateHasBadDate), IKUpdateError.response]
        for (item, installed, blocked) in [(nil as IKRelease?, 101, false), (release(102, false), 101, false),
                                            (release(102, true), 101, true), (release(102, true), 102, false)] {
            let state = IKUpdateFeed.State(endpoint: endpoint, release: item)
            try PropertyListEncoder().encode(state).write(to: file)
            for error in errors {
                failure = error
                let app = center(installed)
                await app.launch()
                precondition(app.required == blocked && !app.offer && app.message != nil)
                let gate = IKUpdateFeed.policy(pinned: endpoint, file: file)
                precondition((gate.release?.blocks(installed) == true) == blocked)
            }
        }
        let legacyHUD = IKUpdateFeed.State(endpoint: endpoint, release: release(105, true), observedAt: Date())
        try PropertyListEncoder().encode(legacyHUD).write(to: file.appendingPathExtension("hud"))
        precondition(center().required)
        failure = nil
        result = release(105, false)
        await cached.check(manually: true)
        precondition(!center().required)
        let readonly = IKUpdateCenter(pinned: endpoint, build: 101, file: dir, fetch: { _, _ in
            IKUpdateFeed.Manifest(release: release(106, true))
        })
        await readonly.launch()
        precondition(readonly.required && readonly.message != nil)
        print("16 cache/failure combinations, legacy HUD cache withdrawal and failed save passed")
        let body = #"{"schema":1,"appId":"com.YiChen.LDDMH","release":null}"#
        let empty = try IKUpdateFeed.decode(Data(body.utf8))
        precondition(empty.release == nil && empty.avatarURL == nil)
        for value in ["http://insecure.test/a", "file:///tmp/a", "https://user@host.test/a"] {
            let bytes = try JSONSerialization.data(withJSONObject: ["schema": 1, "appId": IKUpdateFeed.appID,
                                                                      "release": NSNull(), "avatarURL": value])
            let invalidAvatar = try IKUpdateFeed.decode(bytes)
            precondition(invalidAvatar.avatarURL == nil && invalidAvatar.release == nil)
        }
        for invalid in ["{}", "not JSON", body.replacingOccurrences(of: "com.YiChen.LDDMH", with: "other"),
                        body.replacingOccurrences(of: "null", with: "{}"),
                        body.replacingOccurrences(of: "\"release\":null", with: "\"unknown\":null")] {
            do { _ = try IKUpdateFeed.decode(Data(invalid.utf8)); fatalError("malformed policy accepted") }
            catch IKUpdateError.response {}
        }
        for url in ["http://example.test", "file:///data", "https://user@example.test/x", "https://example.test/#fragment"] {
            precondition(IKUpdateFeed.httpsURL(url) == nil)
        }
        let feed = "https://updates.example.test/releases/api.php?channel=stable"
        let home = URL(string: "https://updates.example.test/releases/")!
        precondition(IKUpdateFeed.sitePage(feed) == home)
        precondition(IKUpdateFeed.neteasePluginURL?.absoluteString == "https://sq.momowa.cn/plugin.php?id=netease")
        precondition(IKUpdateFeed.qqPluginURL?.absoluteString == "https://sq.momowa.cn/plugin.php?id=qqmusic")
        precondition(IKUpdateFeed.pluginsPage?.absoluteString == "https://sq.momowa.cn/#plugins")
        let hash = String(repeating: "b", count: 64)
        for origin in ["https://cdn.example.test", "https://updates.example.test:444", "http://updates.example.test"] {
            precondition(IKUpdateFeed.localPortrait(URL(string: origin + "/avatar.php?file=" + hash), address: endpoint) == nil)
        }
        let extras = try JSONSerialization.jsonObject(with: JSONEncoder().encode(about))
        for content in [extras, "invalid"] as [Any] {
            let bytes = try JSONSerialization.data(withJSONObject: ["schema":1,"appId":IKUpdateFeed.appID,"release":NSNull(),"about":content])
            let result = try IKUpdateFeed.decode(bytes)
            precondition(result.about == (content is String ? nil : about))
        }
        let storeFile = dir.appendingPathComponent("grant.plist")
        let locked = IKAccessPolicy(enabled: true, allowed: false, expires: 0, account: "示例", keyword: "测试", help: "说明", qr: nil)
        let granted = IKAccessPolicy(enabled: true, allowed: true, expires: 0, account: "", keyword: "", help: "", qr: nil)
        let expiry = IKAccessPolicy(enabled: true, allowed: true, expires: 100, account: "", keyword: "", help: "", qr: hash)
        precondition(!expiry.blocks(at: Date(timeIntervalSince1970: 101)))
        precondition(expiry.blocks(at: Date(timeIntervalSince1970: 100 + 3 * 86400)))
        let plugin = IKPluginRelease(id: "newplayer", name: "测试", version: "1.2.0", notes: "更新", sha256: hash)
        precondition(plugin.download != nil && plugin.downloadName == nil)
        var qq = IKPluginRelease(id: "qqmusic", name: "QQ 音乐", version: "0.6.7", notes: "更新", sha256: hash,
                                 file: "QM-YcLDD-0.6.7.deb")
        precondition(qq.downloadName == "QM-YcLDD-0.6.7.deb" && qq.download == IKUpdateFeed.qqPluginURL)
        let netease = IKPluginRelease(id: "netease", name: "网易云音乐", version: "0.1.1", notes: "更新", sha256: hash,
                                      file: "NE-YcLDD-0.1.1.deb")
        precondition(netease.downloadName == "NE-YcLDD-0.1.1.deb" && netease.download == IKUpdateFeed.neteasePluginURL)
        func decodedPlugins(_ items: [IKPluginRelease]) throws -> [IKPluginRelease]? {
            let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode(items))
            let bytes = try JSONSerialization.data(withJSONObject: ["schema":1,"appId":IKUpdateFeed.appID,
                                                                     "release":NSNull(),"plugins":list])
            return try IKUpdateFeed.decode(bytes).plugins
        }
        let custom = (1...11).map {
            IKPluginRelease(id: "player\($0)", name: "播放器", version: "1", notes: "更新", sha256: hash)
        }
        let full = [qq, netease] + custom
        let upgraded = try decodedPlugins(full)
        precondition(upgraded == full)
        for invalid in [full + [plugin], [qq, qq] + custom, [qq, plugin] + custom] {
            let rejected = try decodedPlugins(invalid)
            precondition(rejected == nil)
        }
        print("Plugin manifest: QQ + NetEase + 11 existing players accepted, excess or duplicate entries rejected")
        for name in ["../qm-0.6.7.deb", "QM-YcLDD-0.6.8.deb", "https://example.test/q-0.6.7.deb"] {
            qq.file = name
            precondition(qq.downloadName == nil && qq.download == IKUpdateFeed.qqPluginURL)
        }
        var accessResult: IKAccessPolicy? = locked
        var offline = false
        var token = ""
        func secured() -> IKUpdateCenter {
            IKUpdateCenter(build: 109, version: "0.7.87", defaults: defaults, file: storeFile, fetch: { _, headers in
                if offline { throw IKUpdateError.response }
                if !token.isEmpty { precondition(headers["X-IK-Grant"] == token) }
                return IKUpdateFeed.Manifest(release: nil, access: accessResult, plugins: [plugin])
            })
        }
        let app = secured()
        func blocksHUD() -> Bool {
            IKUpdateFeed.policy(pinned: IKUpdateFeed.bundledAddress, file: storeFile).blocksStart(installed: 109)
        }
        precondition(blocksHUD())
        precondition(app.firstCheckPending)
        await app.launch()
        precondition(!app.firstCheckPending && app.needsAuthorization && secured().needsAuthorization && blocksHUD())
        precondition(app.plugins.first?.download?.absoluteString == "https://sq.momowa.cn/plugin.php?id=newplayer")
        await app.authorize("123456") { key, input in
            precondition(input["code"] == "123456" && IKUpdateFeed.digestIsValid(key))
            token = key
            throw IKUpdateError.refused
        }
        precondition(app.needsAuthorization && app.authorizationMessage != nil)
        await app.authorize("  sample-code  ") { key, input in
            precondition(key == token && input["code"] == "sample-code" && input["installation"] != nil)
            return granted
        }
        precondition(!app.needsAuthorization && !secured().needsAuthorization && !blocksHUD())
        let shared = try Data(contentsOf: storeFile)
        precondition(shared.range(of: Data(token.utf8)) == nil && shared.range(of: Data("sample-code".utf8)) == nil)
        offline = true
        await app.check()
        precondition(!app.needsAuthorization)
        offline = false
        await app.check(manually: true)
        precondition(app.needsAuthorization && blocksHUD())
        offline = true
        await app.check()
        precondition(app.needsAuthorization && blocksHUD())
        offline = false
        accessResult = nil
        await app.check()
        precondition(app.needsAuthorization)
        accessResult = IKAccessPolicy(enabled: false, allowed: true, expires: 0, account: "", keyword: "", help: "", qr: nil)
        await app.check()
        precondition(!app.needsAuthorization)
        let validExtras = try JSONSerialization.data(withJSONObject: ["schema":1,"appId":IKUpdateFeed.appID,"release":NSNull(),
            "access":try JSONSerialization.jsonObject(with: JSONEncoder().encode(locked)),
            "plugins":try JSONSerialization.jsonObject(with: JSONEncoder().encode([plugin]))])
        let decoded = try IKUpdateFeed.decode(validExtras)
        precondition(decoded.access == locked && decoded.plugins == [plugin])
        let malicious = String(decoding: validExtras, as: UTF8.self).replacingOccurrences(of: "newplayer", with: "foo?other")
        let filtered = try IKUpdateFeed.decode(Data(malicious.utf8))
        precondition(filtered.plugins == nil && filtered.access == locked)
        print("Swift access: grant, denial, no secrets in shared cache, offline grace, revocation, disable and plugin routes passed")
        print("Fixed download page, QQ and NetEase DEBs, portrait origin, cached About, malformed optional content and manual details passed")
    }

}
