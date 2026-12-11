import Foundation

@main
struct UpdateTests {
    static let endpoint = "https://updates.example.test/api.php"

    static func release(_ build: Int, _ required: Bool) -> IKRelease {
        IKRelease(version: "0.8.0", build: build, required: required,
                  downloadURL: URL(string: "https://downloads.example.test/island.tipa")!, notes: "本版说明")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 4 {
            // The real URLSession transport talks to the ephemeral PHP test server.
            if CommandLine.arguments[2] == "error" {
                do {
                    _ = try await IKUpdateFeed.fetch(URL(string: CommandLine.arguments[1])!)
                    preconditionFailure("Unavailable site accepted as a release")
                } catch IKUpdateError.response {
                    print("Swift client classified HTTP \(CommandLine.arguments[3]) as a check failure")
                }
                return
            }
            let item = try await IKUpdateFeed.fetch(URL(string: CommandLine.arguments[1])!)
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
        var failure: Error?, calls = 0, stops = 0
        var firstResponse: CheckedContinuation<Void, Never>?
        func center(_ build: Int = 101, pinned: String = endpoint) -> IKUpdateCenter {
            IKUpdateCenter(pinned: pinned, build: build, file: file, fetch: { _ in
                calls += 1
                if calls == 1 { await withCheckedContinuation { firstResponse = $0 } }
                if let failure { throw failure }
                return result
            }, stopHUD: { stops += 1 })
        }
        let first = center()
        precondition(!first.required && !first.offer, "a configured cold launch must display settings before the first response")
        let launch = Task { await first.launch() }
        for _ in 0..<100 where firstResponse == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(first.checking && firstResponse != nil && !first.required && !first.offer && stops == 0)
        await first.check(manually: true)
        firstResponse?.resume()
        await launch.value
        await first.launch()
        precondition(calls == 1 && !first.offer && !first.required && first.newer?.build == 102)
        await first.check()
        precondition(first.offer)
        first.later()
        await first.check()
        precondition(!first.offer)
        let again = center()
        await again.launch()
        precondition(again.offer && !again.required)
        again.skip()
        let skipped = center()
        await skipped.launch()
        precondition(!skipped.offer && !skipped.required)
        await again.check(manually: true)
        precondition(!again.offer && again.newer?.build == 102)
        result = release(102, true)
        await again.check()
        precondition(again.required && !again.offer && stops == 1)
        again.skip()
        precondition(again.required && again.newer?.downloadURL.scheme == "https")
        failure = URLError(.notConnectedToInternet)
        let cached = center()
        precondition(cached.required)
        await cached.launch()
        precondition(cached.required && !cached.checking && cached.message != nil && stops == 1)
        failure = nil
        result = release(102, false)
        await cached.check()
        precondition(!cached.required && !cached.offer)
        result = release(103, false)
        await cached.check()
        precondition(cached.offer)
        result = release(103, true)
        let upgraded = center(103)
        await upgraded.launch()
        precondition(!upgraded.required && !upgraded.offer && upgraded.statusText == "已是最新版本")
        let ahead = center(104)
        await ahead.launch()
        precondition(!ahead.required && ahead.statusText.contains("高于"))
        result = nil
        await upgraded.check(manually: true)
        precondition(!upgraded.required && upgraded.statusText.contains("尚未发布"))
        print("Startup available during fetch; manual coalescing, later, persistent skip, mandatory override and withdrawal passed")

        // A 0.7.79 cache has no observedAt. Exercise both processes with the same old records.
        let errors: [Error] = [URLError(.notConnectedToInternet), URLError(.timedOut),
                               URLError(.serverCertificateHasBadDate), IKUpdateError.response]
        for (item, installed, blocked) in [(nil as IKRelease?, 101, false), (release(102, false), 101, false),
                                            (release(102, true), 101, true), (release(102, true), 102, false)] {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            if let item {
                let legacy = IKUpdateFeed.State(endpoint: endpoint, release: item)
                try PropertyListEncoder().encode(legacy).write(to: file)
            }
            for error in errors {
                failure = error
                let before = stops
                let app = center(installed)
                precondition(app.required == blocked && !app.offer)
                await app.launch()
                precondition(app.required == blocked && !app.offer && app.message != nil && stops == before)
                let hud = IKUpdateAccess(pinned: endpoint, file: file, installed: installed)
                precondition(hud.cachedRequirement == blocked)
                let answer = await hud.refreshHUD { _ in throw error }
                precondition(answer.allowed == !blocked && !answer.verified && hud.cachedRequirement == blocked)
            }
        }
        print("Offline/timeout/TLS/invalid response × no cache/optional/required/upgraded: 16 settings and HUD cases, error-triggered stops=0")

        try FileManager.default.removeItem(at: file)
        let test = center(pinned: "")
        await test.launch()
        precondition(!test.required && test.address.isEmpty && test.canChangeSite)
        await test.check(manually: true, binding: "http://updates.example.test")
        precondition(test.address.isEmpty && !FileManager.default.fileExists(atPath: file.path))
        failure = URLError(.cannotConnectToHost)
        await test.check(manually: true, binding: endpoint)
        precondition(test.address.isEmpty)
        let firstOffline = center()
        await firstOffline.launch()
        precondition(!firstOffline.required && !firstOffline.offer && firstOffline.message != nil)
        failure = nil
        result = release(104, true)
        await test.check(manually: true, binding: endpoint)
        precondition(test.address == endpoint && center(pinned: "").required)
        let replacement = "https://replacement.example.test/api.php"
        failure = URLError(.cannotFindHost)
        await test.check(manually: true, binding: replacement)
        precondition(test.address == endpoint && test.required && center(pinned: "").address == endpoint)
        failure = nil
        result = release(104, false)
        await test.check(manually: true, binding: replacement)
        precondition(test.address == replacement && !test.required && center(pinned: "").address == replacement)
        let fixed = center(pinned: "https://production.example.test/api.php")
        await fixed.check(manually: true, binding: endpoint)
        precondition(!fixed.canChangeSite && fixed.address == "https://production.example.test/api.php")
        let unwritable = IKUpdateCenter(pinned: endpoint, build: 101, file: dir, fetch: { _ in release(999, true) },
                                       stopHUD: { stops += 1 })
        await unwritable.launch()
        precondition(unwritable.required && unwritable.message != nil)
        let currentReadOnly = IKUpdateCenter(pinned: endpoint, build: 101, file: dir, fetch: { _ in release(101, true) },
                                            stopHUD: { fatalError("current build rejected") })
        await currentReadOnly.launch()
        precondition(!currentReadOnly.required && currentReadOnly.message != nil)
        let cannotBind = IKUpdateCenter(pinned: "", build: 101, file: dir, fetch: { _ in release(999, true) },
                                        stopHUD: { fatalError("unbound site changed policy") })
        await cannotBind.check(binding: replacement)
        precondition(cannotBind.address.isEmpty && !cannotBind.required && cannotBind.message != nil)
        try await checkLateRequests(file: dir.appendingPathComponent("race.plist"), replacement: replacement)
        print("Test site recovery while blocked, failed switch, fixed site, stale replies and failed saves passed")

        try await checkSharedPolicy(file: dir.appendingPathComponent("shared.plist"))
        let body = #"{"schema":1,"appId":"com.YiChen.LDDMH","release":null}"#
        let empty = try IKUpdateFeed.decode(Data(body.utf8))
        precondition(empty == nil)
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

    @MainActor static func checkLateRequests(file: URL, replacement: String) async throws {
        var pending: CheckedContinuation<Void, Never>?
        var delay = false
        let app = IKUpdateCenter(pinned: "", build: 101, file: file, fetch: { url in
            if url.absoluteString == endpoint, delay {
                await withCheckedContinuation { pending = $0 }
                return release(999, true)
            }
            return nil
        }, stopHUD: { fatalError("superseded request stopped HUD") })
        await app.check(binding: endpoint)
        delay = true
        let stale = Task { await app.check() }
        for _ in 0..<100 where pending == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(pending != nil)
        await app.check(binding: replacement)
        pending?.resume()
        await stale.value
        precondition(!app.required && !app.checking && app.address == replacement && IKUpdateFeed.saved(at: file)?.endpoint == replacement)
    }

    @MainActor static func checkSharedPolicy(file: URL) async throws {
        var response: IKRelease? = release(102, false)
        let settings = IKUpdateCenter(pinned: endpoint, build: 101, file: file, fetch: { _ in response }, stopHUD: {})
        await settings.launch()
        settings.skip()
        let hud = IKUpdateAccess(pinned: endpoint, file: file, installed: 101)
        let force = await hud.refreshHUD { _ in release(102, true) }
        precondition(force.verified && !force.allowed && hud.cachedRequirement)
        settings.reloadPolicy()
        precondition(settings.required && !settings.offer && IKUpdateFeed.saved(at: file)?.skipped == 102)
        let reopened = IKUpdateAccess(pinned: endpoint, file: file, installed: 101)
        precondition(reopened.cachedRequirement)
        var pending: CheckedContinuation<Void, Never>?
        let stale = Task {
            await reopened.refreshHUD { _ in
                await withCheckedContinuation { pending = $0 }
                return release(102, true)
            }
        }
        for _ in 0..<100 where pending == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(pending != nil)
        response = nil
        await settings.check()
        pending?.resume()
        let late = await stale.value
        precondition(late.allowed && !late.verified)
        precondition(!reopened.cachedRequirement && !hud.cachedRequirement)
        let off = await reopened.refreshHUD { _ in throw URLError(.notConnectedToInternet) }
        precondition(off.allowed && !off.verified)
        response = release(103, true)
        await settings.check()
        let hudFile = file.appendingPathExtension("hud")
        try FileManager.default.removeItem(at: hudFile)
        try FileManager.default.createDirectory(at: hudFile, withIntermediateDirectories: false)
        precondition(reopened.cachedRequirement)
        let withdrawn = await reopened.refreshHUD { _ in nil }
        precondition(withdrawn.verified && withdrawn.allowed && !reopened.cachedRequirement,
                     "a stale disk policy must not override a verified withdrawal before window registration")
        print("HUD-only mandate visible to settings, settings withdrawal visible to HUD, skip retained and write failure covered")
    }
}
