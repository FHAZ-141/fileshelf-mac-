import AppKit
import Foundation

struct ReleaseInfo: Sendable {
    let version: String
    let tagName: String
    let releaseNotes: String
    let pageURL: URL
    let dmgDownloadURL: URL?
}

@MainActor
final class UpdateChecker {
    nonisolated static let repoSlug = "FHAZ-141/fileshelf-mac-"
    private static let lastCheckKey = "fileshelf.lastUpdateCheckTimestamp"

    nonisolated static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }

    nonisolated static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repoSlug)/releases")!
    }

    func checkForUpdates(interactive: Bool) {
        if !interactive {
            let lastCheck = UserDefaults.standard.double(forKey: Self.lastCheckKey)
            let now = Date().timeIntervalSince1970
            // Silent background check at most once every 24 hours.
            if now - lastCheck < 86_400 {
                return
            }
            UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
        }

        Task {
            do {
                let latest = try await Self.fetchLatestRelease()
                let isNewer = Self.isVersion(latest.version, newerThan: Self.currentVersion)
                if isNewer {
                    presentUpdateAvailableAlert(latest)
                } else if interactive {
                    presentInfoAlert(
                        title: "当前已是最新版本",
                        message: "FileShelf v\(Self.currentVersion) 已是最新正式版。"
                    )
                }
            } catch {
                if interactive {
                    presentInfoAlert(
                        title: "检查更新失败",
                        message: "暂时无法连接到 GitHub Releases（\(error.localizedDescription)）。"
                    )
                }
            }
        }
    }

    private func presentUpdateAvailableAlert(_ release: ReleaseInfo) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "发现新版本 FileShelf v\(release.version)"

        let notes = release.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.isEmpty {
            alert.informativeText = "当前版本：v\(Self.currentVersion)\n最新版本：v\(release.version)"
        } else {
            let preview = String(notes.prefix(320))
            alert.informativeText = "当前版本：v\(Self.currentVersion) → v\(release.version)\n\n\(preview)"
        }

        alert.addButton(withTitle: release.dmgDownloadURL != nil ? "下载 DMG 更新" : "打开下载页")
        alert.addButton(withTitle: "查看更新日志")
        alert.addButton(withTitle: "稍后")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(release.dmgDownloadURL ?? release.pageURL)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(release.pageURL)
        default:
            break
        }
    }

    private func presentInfoAlert(title: String, message: String) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private nonisolated static func fetchLatestRelease() async throws -> ReleaseInfo {
        let endpoint = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("FileShelf-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(
                domain: "FileShelf.UpdateChecker",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"]
            )
        }

        struct GHRelease: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: String
            }
            let tag_name: String
            let html_url: String
            let body: String?
            let assets: [Asset]?
        }

        let decoded = try JSONDecoder().decode(GHRelease.self, from: data)
        let cleanVersion = decoded.tag_name.hasPrefix("v") || decoded.tag_name.hasPrefix("V")
            ? String(decoded.tag_name.dropFirst())
            : decoded.tag_name

        let dmgAsset = decoded.assets?.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
        let dmgURL = dmgAsset.flatMap { URL(string: $0.browser_download_url) }
        let pageURL = URL(string: decoded.html_url) ?? releasesPageURL

        return ReleaseInfo(
            version: cleanVersion,
            tagName: decoded.tag_name,
            releaseNotes: decoded.body ?? "",
            pageURL: pageURL,
            dmgDownloadURL: dmgURL
        )
    }

    private nonisolated static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let rParts = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let maxCount = max(lParts.count, rParts.count)
        for i in 0..<maxCount {
            let l = i < lParts.count ? lParts[i] : 0
            let r = i < rParts.count ? rParts[i] : 0
            if l != r {
                return l > r
            }
        }
        return false
    }
}
