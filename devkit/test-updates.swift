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
                let beforeNotice = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.82", build: 104)
                precondition(beforeNotice.isEmpty && defaults.string(forKey: IKUsageDiagnostics.installation) == nil)
                _ = try await IKUpdateFeed.fetch(url, headers: beforeNotice)
                IKUsageDiagnostics.acknowledge(sharing: true, defaults: defaults)
                let first = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.82", build: 104)
                let second = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.82", build: 104)
                precondition(first == second && UUID(uuidString: first["X-IK-Installation"]!) != nil)
                _ = try await IKUpdateFeed.fetch(url, headers: first)
                _ = try await IKUpdateFeed.fetch(url, headers: second)
                IKUsageDiagnostics.acknowledge(sharing: false, defaults: defaults)
                let off = IKUsageDiagnostics.headers(defaults: defaults, version: "0.7.82", build: 104)
                precondition(off.isEmpty)
                _ = try await IKUpdateFeed.fetch(url, headers: off)
                print("Swift usage transport: check before notice without identifiers, two acknowledged opens, opt-out passed")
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
        let picture = URL(string: "https://cdn.example.test/custom.jpg?param=first&next=second")!
        var avatar: URL? = picture
        var failure: Error?, calls = 0
        var observedHeaders = [[String: String]]()
        var firstResponse: CheckedContinuation<Void, Never>?
        let suite = "IKUpdateNoticeTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(IKUsageDiagnostics.diagnosticCode(for: "98D008FD-6B86-418C-BA12-B8AE2FFA3ACF") == "1DAC654C")
        precondition(IKUsageDiagnostics.diagnosticCode(for: "") == nil)
        IKUsageDiagnostics.acknowledge(sharing: false, defaults: defaults)
        precondition(defaults.bool(forKey: IKUsageDiagnostics.notice) && defaults.string(forKey: IKUsageDiagnostics.installation) == nil)
        IKUsageDiagnostics.acknowledge(sharing: true, defaults: defaults)
        func center(_ installed: Int = 101) -> IKUpdateCenter {
            IKUpdateCenter(pinned: endpoint, build: installed, version: "0.7.82", defaults: defaults, file: file, fetch: { url, headers in
                precondition(url.absoluteString == endpoint)
                observedHeaders.append(headers)
                calls += 1
                if calls == 1 { await withCheckedContinuation { firstResponse = $0 } }
                if let failure { throw failure }
                return IKUpdateFeed.Manifest(release: result, avatarURL: avatar)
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
        let site = first.downloadTarget(for: optional)!
        first.downloadOpened(false, for: optional, target: site)
        precondition(first.downloadMessage?.contains("无法打开") == true)
        first.downloadOpened(true, for: optional, target: site)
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
        for (url, hosts, direct) in [("https://updates.example.test/pkg", [], true),
                                     ("https://cdn.example.test/pkg", ["CDN.example.test"], true),
                                     ("https://cdn.example.test:444/pkg", ["cdn.example.test"], false),
                                     ("https://elsewhere.example.test/pkg", [], false)] {
            let candidate = URL(string: url)!
            precondition(IKUpdateFeed.downloadTarget(candidate, address: feed, extraHosts: hosts) == (direct ? candidate : home))
        }
        print("Malformed manifests, HTTPS validation, exact download origins and trusted site fallback passed")
    }

}
