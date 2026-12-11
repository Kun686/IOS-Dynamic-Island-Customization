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
        var offline = false, calls = 0, stops = 0
        var firstResponse: CheckedContinuation<Void, Never>?
        func center(_ build: Int = 101, pinned: String = endpoint) -> IKUpdateCenter {
            IKUpdateCenter(pinned: pinned, build: build, file: file, fetch: { _ in
                calls += 1
                if calls == 1 { await withCheckedContinuation { firstResponse = $0 } }
                if offline { throw URLError(.notConnectedToInternet) }
                return result
            }, stopHUD: { stops += 1 })
        }
        let first = center()
        precondition(first.blocked)
        let launch = Task { await first.launch() }
        for _ in 0..<100 where firstResponse == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        precondition(first.checking && firstResponse != nil)
        await first.check(manually: true)
        firstResponse?.resume()
        await launch.value
        await first.launch()
        precondition(calls == 1 && first.offer && !first.blocked)
        first.skip()
        let again = center()
        await again.launch()
        precondition(calls == 2 && !again.offer && !again.blocked)
        await again.check(manually: true)
        precondition(again.offer)
        again.skip()
        result = release(102, true)
        await again.check()
        precondition(again.blocked && again.required && !again.offer && stops == 1)
        again.skip()
        precondition(again.blocked && again.newer?.downloadURL.scheme == "https")
        offline = true
        let cached = center()
        precondition(cached.blocked && cached.required)
        await cached.launch()
        precondition(cached.required && cached.blocked && !cached.checking && cached.message != nil)
        offline = false
        result = release(102, false)
        await cached.check()
        precondition(!cached.blocked && !cached.offer)
        result = release(103, false)
        await cached.check()
        precondition(cached.offer)
        result = release(103, true)
        let upgraded = center(103)
        await upgraded.launch()
        precondition(!upgraded.blocked && !upgraded.offer && upgraded.statusText == "已是最新版本")
        let ahead = center(104)
        await ahead.launch()
        precondition(!ahead.blocked && ahead.statusText.contains("高于"))
        result = nil
        await upgraded.check(manually: true)
        precondition(!upgraded.blocked && upgraded.statusText.contains("尚未发布"))
        print("Launch/manual coalescing, skip per build, optional to required, offline lock, withdrawal and upgraded build passed")

        try FileManager.default.removeItem(at: file)
        let test = center(pinned: "")
        await test.launch()
        precondition(!test.blocked && test.address.isEmpty)
        await test.check(manually: true, binding: "http://updates.example.test")
        precondition(test.address.isEmpty && !FileManager.default.fileExists(atPath: file.path))
        offline = true
        await test.check(manually: true, binding: endpoint)
        precondition(test.address.isEmpty)
        let firstOffline = center()
        await firstOffline.launch()
        precondition(firstOffline.blocked && !firstOffline.offer && firstOffline.message != nil)
        offline = false
        await test.check(manually: true, binding: endpoint)
        precondition(test.address == endpoint && center(pinned: "").address == endpoint)
        let fixed = center(pinned: "https://production.example.test/api.php")
        await fixed.check(manually: true, binding: endpoint)
        precondition(fixed.address == "https://production.example.test/api.php")
        let unwritable = IKUpdateCenter(pinned: endpoint, build: 101, file: dir, fetch: { _ in release(999, true) },
                                       stopHUD: { stops += 1 })
        await unwritable.launch()
        precondition(unwritable.blocked && unwritable.required && unwritable.message != nil)
        let currentReadOnly = IKUpdateCenter(pinned: endpoint, build: 101, file: dir, fetch: { _ in release(101, true) },
                                            stopHUD: { fatalError("current build rejected") })
        await currentReadOnly.launch()
        precondition(currentReadOnly.admitted && !currentReadOnly.blocked && currentReadOnly.message != nil)
        print("First binding, pinned endpoint, unavailable site and failed policy write passed")

        for (build, required, expected) in [(101, true, true), (102, true, false), (102, false, true)] {
            let ok = await IKUpdateAccess.permitsHUD(address: endpoint, installed: 101) { _ in release(build, required) }
            precondition(ok == expected)
        }
        let disconnected = await IKUpdateAccess.permitsHUD(address: endpoint, installed: 101) { _ in throw URLError(.timedOut) }
        precondition(!disconnected)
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
        print("HUD startup admission, invalid manifests and HTTPS validation passed")
    }
}
