import AppKit
import Combine
import Foundation

struct RedlineRelease: Identifiable {
    let tagName: String
    let version: String
    let title: String
    let downloadURL: URL
    let downloadSize: Int

    var id: String { tagName }
    var versionLabel: String { "\(version) — \(title)" }
}

@MainActor
final class GitHubReleaseCatalog: ObservableObject {
    @Published private(set) var availableReleases: [RedlineRelease] = []
    @Published var selectedTag: String?
    @Published private(set) var isBusy = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    var selectedRelease: RedlineRelease? {
        availableReleases.first { $0.tagName == selectedTag }
    }

    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        statusMessage = "Checking GitHub releases…"
        defer { isBusy = false }

        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/nicobar97/redline-api-client/releases?per_page=30")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Redline macOS app", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw CatalogError.releaseListUnavailable
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let payload = try decoder.decode([GitHubRelease].self, from: data)
            availableReleases = payload.compactMap(Self.makeRelease)
            if selectedRelease == nil {
                selectedTag = availableReleases.first?.tagName
            }
            statusMessage = availableReleases.isEmpty
                ? "No stable releases with a DMG were found."
                : "\(availableReleases.count) release\(availableReleases.count == 1 ? "" : "s") available."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func downloadAndOpenSelectedRelease() async {
        guard let release = selectedRelease, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        statusMessage = "Downloading Redline \(release.version)…"
        defer { isBusy = false }

        do {
            let (temporaryURL, response) = try await URLSession.shared.download(from: release.downloadURL)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw CatalogError.downloadFailed
            }

            let values = try temporaryURL.resourceValues(forKeys: [.fileSizeKey])
            guard values.fileSize == release.downloadSize else {
                throw CatalogError.downloadIncomplete
            }

            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Redline/Updates", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let destination = cache.appendingPathComponent("Redline-\(release.version).dmg")
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: destination)

            guard NSWorkspace.shared.open(destination) else {
                throw CatalogError.couldNotOpenDiskImage
            }
            statusMessage = "Redline \(release.version) disk image opened. Drag Redline to Applications and choose Replace to install it."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private static func makeRelease(_ release: GitHubRelease) -> RedlineRelease? {
        guard !release.draft, !release.prerelease,
              let version = normalizedVersion(release.tagName),
              let asset = release.assets.first(where: { $0.name == "Redline-\(version).dmg" }),
              asset.contentType == "application/x-apple-diskimage",
              asset.size > 0, asset.size < 500_000_000,
              asset.browserDownloadURL.host == "github.com",
              asset.browserDownloadURL.path.hasPrefix("/nicobar97/redline-api-client/releases/download/") else {
            return nil
        }

        return RedlineRelease(
            tagName: release.tagName,
            version: version,
            title: release.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Redline \(version)",
            downloadURL: asset.browserDownloadURL,
            downloadSize: asset.size
        )
    }

    private static func normalizedVersion(_ tag: String) -> String? {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let allowed = CharacterSet(charactersIn: "0123456789.")
        guard !version.isEmpty,
              version.unicodeScalars.allSatisfy(allowed.contains),
              version.split(separator: ".").count >= 2 else { return nil }
        return version
    }

    private enum CatalogError: LocalizedError {
        case releaseListUnavailable
        case downloadFailed
        case downloadIncomplete
        case couldNotOpenDiskImage

        var errorDescription: String? {
            switch self {
            case .releaseListUnavailable:
                return "GitHub did not return the Redline release list. Try again later."
            case .downloadFailed:
                return "GitHub could not provide the selected release DMG."
            case .downloadIncomplete:
                return "The downloaded DMG size did not match the published release asset. It was not opened."
            case .couldNotOpenDiskImage:
                return "The DMG downloaded, but macOS could not open it."
            }
        }
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubReleaseAsset: Decodable {
    let name: String
    let contentType: String
    let size: Int
    let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case contentType = "content_type"
        case size
        case browserDownloadURL = "browser_download_url"
    }
}
