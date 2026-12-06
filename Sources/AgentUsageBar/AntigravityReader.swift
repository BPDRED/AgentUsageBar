import Darwin
import Foundation

/// Antigravity local language server quota reader: while the app runs, its local
/// language server writes `~/.gemini/antigravity/daemon/hub_<port>.json` with
/// its loopback ports and a per-run CSRF token. Its `GetUserStatus` RPC returns
/// each model's `quotaInfo` (remainingFraction + resetTime). This is an
/// undocumented, local-only endpoint, so it may change with Antigravity updates.
/// The token stays in memory; name and e-mail in the reply are ignored.
enum AntigravityReader {
    struct Hub {
        let pid: Int32
        let httpPort: Int?
        let httpsPort: Int?
        let token: String
    }

    static func hubs(home: String) -> [Hub] {
        let folder = URL(fileURLWithPath: home + "/.gemini/antigravity/daemon", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("hub_") && $0.pathExtension == "json" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url), data.count < 64 * 1024,
                      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let pid = JSONValue.int(json["pid"]), let token = json["csrfToken"] as? String, !token.isEmpty
                else { return nil }
                // Only a server that is still running can answer.
                guard kill(Int32(pid), 0) == 0 || errno == EPERM else { return nil }
                return Hub(pid: Int32(pid), httpPort: JSONValue.int(json["httpPort"]),
                           httpsPort: JSONValue.int(json["httpsPort"]), token: token)
            }
    }

    static func read(home: String = NSHomeDirectory(), sandboxHome: String? = nil,
                     forceMetadata: Bool = false) async -> ProviderReport {
        guard FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
                || FileManager.default.fileExists(atPath: home + "/.gemini/antigravity") else {
            return .failed(.antigravity, "Antigravity isn't installed.")
        }
        // First choice: the Antigravity CLI, which works with the app closed.
        var cliProblem: String?
        if let agy = cliExecutable(home: home, forceRescan: forceMetadata) {
            switch await runBlocking({ readCLI(agy, home: home, sandboxHome: sandboxHome) }) {
            case .success(var report):
                if sandboxHome == nil { report.plan = await currentPlan(home: home, force: forceMetadata) }
                return report
            case .failure(let problem): cliProblem = problem
            }
        }
        if sandboxHome != nil {
            return .failed(.antigravity, cliProblem ?? "Sign in to this Antigravity CLI account.")
        }
        let live = hubs(home: home)
        guard !live.isEmpty else {
            return .failed(.antigravity, cliProblem
                ?? "Install the Antigravity CLI (agy) to read quota with the app closed, or open Antigravity.")
        }
        var lastProblem = "Antigravity didn't answer."
        for hub in live {
            switch await status(hub) {
            case .success(let json): return report(json)
            case .failure(let problem): lastProblem = problem
            }
        }
        return .failed(.antigravity, lastProblem)
    }


    static func status(_ hub: Hub) async -> Result<[String: Any], String> {
        var endpoints: [URL] = []
        if let port = hub.httpPort { endpoints.append(URL(string: "http://127.0.0.1:\(port)")!) }
        if let port = hub.httpsPort { endpoints.append(URL(string: "https://127.0.0.1:\(port)")!) }
        let body: [String: Any] = ["metadata": ["ideName": "antigravity", "extensionName": "antigravity", "locale": "en"]]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return .failure("Bad request.") }
        var lastProblem = "Antigravity's local server isn't reachable."
        for base in endpoints {
            var request = URLRequest(url: base.appending(path: "exa.language_server_pb.LanguageServerService/GetUserStatus"))
            request.httpMethod = "POST"
            request.timeoutInterval = 8
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            request.setValue(hub.token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            do {
                let (data, response) = try await LoopbackSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    lastProblem = code == 401 ? "Antigravity rejected the request (restart Antigravity)." : "Antigravity answered \(code)."
                    continue
                }
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    lastProblem = "Antigravity answered in an unknown format."
                    continue
                }
                return .success(json)
            } catch {
                lastProblem = "Antigravity's local server isn't reachable."
            }
        }
        return .failure(lastProblem)
    }

    static func report(_ json: [String: Any], now: Date = Date()) -> ProviderReport {
        let status = json["userStatus"] as? [String: Any] ?? [:]
        let planStatus = status["planStatus"] as? [String: Any]
        let planInfo = planStatus?["planInfo"] as? [String: Any]
        let plan = planName(planInfo)
        if let plan { UserDefaults.standard.set(plan, forKey: planKey) }
        var report = ProviderReport(provider: .antigravity, plan: plan, source: "Antigravity language server (live)")

        let configs = (status["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] ?? []
        // Models that differ only by effort ("(High)", "(Low)") share a quota:
        // group them under their base name, keeping the most-used figure.
        var order: [String] = []
        var groups: [String: (used: Double, reset: Date?)] = [:]
        for config in configs {
            guard let label = config["label"] as? String, let quota = config["quotaInfo"] as? [String: Any] else { continue }
            // proto3 JSON omits zero values: a quota without a fraction is empty.
            let remaining = JSONValue.double(quota["remainingFraction"]) ?? 0
            let used = min(100, max(0, (1 - remaining) * 100))
            let reset = JSONValue.iso(quota["resetTime"]).flatMap { $0 > now ? $0 : nil }
            let base = baseName(label)
            if let existing = groups[base] {
                if used > existing.used { groups[base] = (used, reset) }
            } else {
                order.append(base)
                groups[base] = (used, reset)
            }
        }
        // When every model shares one quota state, one row says it all.
        let states = Set(order.compactMap { groups[$0] }.map { "\(Int($0.used.rounded()))|\($0.reset?.timeIntervalSince1970 ?? 0)" })
        if order.count > 1, states.count == 1, let group = groups[order[0]] {
            report.windows.append(UsageWindow(id: "ag.all", title: "All models (\(order.count))", usedPercent: group.used,
                                              resetsAt: group.used > 0.5 ? group.reset : nil, isSession: true))
            order = []
        }
        for name in order {
            guard let group = groups[name] else { continue }
            // A full quota's reset time rolls forward; only show it once used.
            report.windows.append(UsageWindow(id: "ag.\(name)", title: name, usedPercent: group.used,
                                              resetsAt: group.used > 0.5 ? group.reset : nil, isSession: true))
        }
        if report.windows.isEmpty { report.problem = "Antigravity reported no model quotas." }
        return report
    }

    // MARK: Plan

    /// agy prints the plan only in its interactive banner, so the plan comes
    /// from the app's local server while Antigravity is open, and is
    /// remembered for when it's closed. No tokens are read.
    static let planKey = "antigravity.plan"
    static let planFetchedAtKey = "antigravity.planFetchedAt.v1"
    /// Multi-week cache (14 days) for Antigravity plan metadata; manual Refresh overrides.
    static let planCacheTTL: TimeInterval = 14 * 86_400

    static func planName(_ planInfo: [String: Any]?) -> String? {
        if let name = planInfo?["planName"] as? String, !name.isEmpty { return name }
        guard let tier = planInfo?["teamsTier"] as? String, tier != "TEAMS_TIER_UNSPECIFIED" else { return nil }
        return tier.replacingOccurrences(of: "TEAMS_TIER_", with: "").replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func currentPlan(home: String, force: Bool = false) async -> String? {
        let now = Date().timeIntervalSince1970
        let cached = UserDefaults.standard.string(forKey: planKey)
        let fetchedAt = UserDefaults.standard.double(forKey: planFetchedAtKey)
        if !force, let cached, !cached.isEmpty, fetchedAt > 0, now - fetchedAt < planCacheTTL {
            return cached
        }
        for hub in hubs(home: home) {
            if case .success(let json) = await status(hub),
               let info = ((json["userStatus"] as? [String: Any])?["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any],
               let plan = planName(info) {
                if plan != cached {
                    UserDefaults.standard.set(plan, forKey: planKey)
                }
                UserDefaults.standard.set(now, forKey: planFetchedAtKey)
                return plan
            }
        }
        if let cached, !cached.isEmpty {
            if fetchedAt == 0 {
                UserDefaults.standard.set(now, forKey: planFetchedAtKey)
            }
            return cached
        }
        return nil
    }

    static func baseName(_ label: String) -> String {
        guard label.hasSuffix(")"), let open = label.lastIndex(of: "(") else { return label }
        let inner = label[label.index(after: open)..<label.index(before: label.endIndex)].lowercased()
        let efforts = ["low", "medium", "high", "xhigh", "max", "minimal", "thinking", "fast"]
        guard efforts.contains(inner) else { return label }
        return label[..<open].trimmingCharacters(in: .whitespaces)
    }
}

/// URLSession that accepts the self-signed certificate of a 127.0.0.1 server
/// (Antigravity's HTTPS port) and nothing else.
final class LoopbackSession: NSObject, URLSessionDelegate {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: LoopbackSession(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           challenge.protectionSpace.host == "127.0.0.1", let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
