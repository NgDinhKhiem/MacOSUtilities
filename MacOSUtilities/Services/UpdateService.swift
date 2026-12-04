import AppKit
import CryptoKit
import Foundation

struct AppRelease: Equatable {
    let version: String
    let tagName: String
    let pageURL: URL
    let dmgURL: URL
    let checksumURL: URL?
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(AppRelease)
    case downloading(AppRelease, progress: Double)
    case installing(AppRelease)
    case installFailed(AppRelease, message: String)
    case failed(String)
}

struct UpdateError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Checks GitHub Releases for a newer build, then downloads, verifies and installs it.
///
/// Install flow: download the DMG, check it against the release's .sha256 file, copy the app
/// out of the mounted DMG, verify bundle ID, version and code signature, then hand off to a
/// small shell script that waits for this app to quit, swaps the bundle and relaunches it.
@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()
    nonisolated static let repository = "NgDinhKhiem/MacOSUtilities"
    private static let staleCheckInterval: TimeInterval = 6 * 60 * 60
    private static let retryCheckInterval: TimeInterval = 15 * 60

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var lastCheckedAt: Date?

    let currentVersion: String
    private let session: URLSession
    private var automaticCheckTimer: Timer?
    private var nextAutomaticCheckAt = Date.distantPast

    init(
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        session: URLSession = .shared
    ) {
        self.currentVersion = currentVersion
        self.session = session
    }

    var availableRelease: AppRelease? {
        switch state {
        case .available(let release), .installFailed(let release, _):
            return release
        default:
            return nil
        }
    }

    var isUpdateAvailable: Bool {
        availableRelease != nil
    }

    private var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing:
            return true
        case .idle, .upToDate, .available, .installFailed, .failed:
            return false
        }
    }

    /// Why this copy of the app cannot replace itself, or nil when it can.
    var installBlocker: String? {
        if let release = availableRelease, release.checksumURL == nil {
            return "This release has no matching checksum. Download it manually."
        }
        return Self.installBlocker(for: Bundle.main.bundleURL)
    }

    func startAutomaticChecks() {
        guard automaticCheckTimer == nil else { return }

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkIfStale() }
        }
        timer.tolerance = 15
        automaticCheckTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        checkIfStale()
    }

    deinit {
        automaticCheckTimer?.invalidate()
    }

    func checkForUpdates(userInitiated: Bool = true) {
        guard !isBusy else {
            return
        }

        let previousState = state
        state = .checking

        Task {
            do {
                let release = try await fetchLatestRelease()
                lastCheckedAt = Date()
                nextAutomaticCheckAt = Date().addingTimeInterval(Self.staleCheckInterval)

                if case .installFailed(let previousRelease, _) = previousState, previousRelease == release {
                    state = previousState
                    return
                }

                if Self.compareVersions(release.version, currentVersion) == .orderedDescending {
                    state = .available(release)
                } else {
                    state = .upToDate
                }
            } catch {
                nextAutomaticCheckAt = Date().addingTimeInterval(Self.retryCheckInterval)
                // Background checks stay quiet; only a button press shows the error.
                state = userInitiated ? .failed("Could not check for updates: \(error.localizedDescription)") : previousState
            }
        }
    }

    func checkIfStale() {
        if Date() >= nextAutomaticCheckAt {
            checkForUpdates(userInitiated: false)
        }
    }

    func openReleasePage() {
        let url = availableRelease?.pageURL
            ?? URL(string: "https://github.com/\(Self.repository)/releases/latest")!
        NSWorkspace.shared.open(url)
    }

    func installUpdate() {
        guard let release = availableRelease else { return }

        if let installBlocker {
            state = .installFailed(release, message: installBlocker)
            return
        }

        state = .downloading(release, progress: 0)
        Task {
            await performInstall(release)
        }
    }

    // MARK: - Install

    private func performInstall(_ release: AppRelease) async {
        let targetAppURL = Bundle.main.bundleURL
        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacOSUtilities-Update-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

            guard let checksumURL = release.checksumURL else {
                throw UpdateError("The release has no checksum file, so the download cannot be verified.")
            }

            let dmgURL = workDirectory.appendingPathComponent("update.dmg")
            try await download(release.dmgURL, to: dmgURL) { [weak self] progress in
                guard let self, case .downloading = self.state else { return }
                self.state = .downloading(release, progress: progress)
            }

            let (checksumData, checksumResponse) = try await session.data(from: checksumURL)
            try Self.requireSuccess(checksumResponse)
            guard let expectedChecksum = Self.parseChecksum(String(decoding: checksumData, as: UTF8.self)) else {
                throw UpdateError("The release checksum file is not readable.")
            }

            state = .installing(release)

            let bundleIdentifier = Bundle.main.bundleIdentifier
            let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                let actualChecksum = try Self.sha256Hex(of: dmgURL)
                guard actualChecksum == expectedChecksum else {
                    throw UpdateError("The download does not match the release checksum. Nothing was installed.")
                }

                let stagedAppURL = try Self.extractApp(
                    from: dmgURL,
                    into: workDirectory,
                    bundleIdentifier: bundleIdentifier
                )
                try Self.validateStagedApp(
                    stagedAppURL,
                    expectedVersion: release.version,
                    bundleIdentifier: bundleIdentifier
                )
                return stagedAppURL
            }.value

            try Self.launchInstaller(
                stagedAppURL: stagedAppURL,
                targetAppURL: targetAppURL,
                workDirectory: workDirectory
            )

            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: workDirectory)
            state = .installFailed(release, message: error.localizedDescription)
        }
    }

    private func fetchLatestRelease() async throws -> AppRelease {
        var request = URLRequest(
            url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacOSUtilities/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        try Self.requireSuccess(response)
        return try Self.parseRelease(data)
    }

    private func download(
        _ url: URL,
        to destination: URL,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var observation: NSKeyValueObservation?
            let task = session.downloadTask(with: url) { temporaryURL, response, error in
                observation?.invalidate()

                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                do {
                    try Self.requireSuccess(response)
                    guard let temporaryURL else {
                        throw UpdateError("The download finished without a file.")
                    }

                    // The temporary file is deleted when this handler returns, so move it now.
                    try FileManager.default.moveItem(at: temporaryURL, to: destination)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }

            observation = task.progress.observe(\.fractionCompleted) { taskProgress, _ in
                let value = taskProgress.fractionCompleted
                Task { @MainActor in
                    progress(value)
                }
            }
            task.resume()
        }
    }

    // MARK: - Pure helpers (tested)

    nonisolated static func parseRelease(_ data: Data) throws -> AppRelease {
        struct GitHubAsset: Decodable {
            let name: String
            let browser_download_url: URL
        }

        struct GitHubRelease: Decodable {
            let tag_name: String
            let html_url: URL
            let assets: [GitHubAsset]
        }

        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let version = release.tag_name.hasPrefix("v") || release.tag_name.hasPrefix("V")
            ? String(release.tag_name.dropFirst())
            : release.tag_name

        guard isReleaseVersion(version) else {
            throw UpdateError("The latest release tag has an invalid version.")
        }

        let prefix = "MacOSUtilities-"
        let candidates = release.assets.filter { asset in
            guard asset.name.hasPrefix(prefix), asset.name.hasSuffix(".dmg") else { return false }
            let assetVersion = String(asset.name.dropFirst(prefix.count).dropLast(4))
            return isReleaseVersion(assetVersion) && compareVersions(assetVersion, version) == .orderedSame
        }
        guard let dmgAsset = candidates.first(where: { $0.name == "\(prefix)\(version).dmg" }) ?? candidates.first,
              isReleaseAsset(dmgAsset.browser_download_url, tag: release.tag_name, name: dmgAsset.name) else {
            throw UpdateError("The latest release has no MacOSUtilities DMG matching its tag.")
        }

        let checksumName = dmgAsset.name.dropLast(4) + ".sha256"
        let checksumURL = release.assets
            .first { $0.name == checksumName }
            .map(\.browser_download_url)
            .flatMap { isReleaseAsset($0, tag: release.tag_name, name: String(checksumName)) ? $0 : nil }

        return AppRelease(
            version: version,
            tagName: release.tag_name,
            pageURL: release.html_url,
            dmgURL: dmgAsset.browser_download_url,
            checksumURL: checksumURL
        )
    }

    nonisolated private static func isReleaseVersion(_ version: String) -> Bool {
        version.range(of: #"^[0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
    }

    nonisolated private static func isReleaseAsset(_ url: URL, tag: String, name: String) -> Bool {
        url.scheme == "https" && url.host == "github.com"
            && url.path == "/\(repository)/releases/download/\(tag)/\(name)"
    }

    /// Compares dotted numeric versions; missing parts count as 0, so "1.0" equals "1.0.0".
    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ version: String) -> [Int] {
            version.split(separator: ".").map { part in
                Int(part.prefix { $0.isNumber }) ?? 0
            }
        }

        let left = parts(lhs)
        let right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let leftPart = index < left.count ? left[index] : 0
            let rightPart = index < right.count ? right[index] : 0
            if leftPart != rightPart {
                return leftPart < rightPart ? .orderedAscending : .orderedDescending
            }
        }

        return .orderedSame
    }

    /// Reads `shasum -a 256` output: "<64 hex chars>  <path>".
    nonisolated static func parseChecksum(_ text: String) -> String? {
        guard let token = text.split(whereSeparator: \.isWhitespace).first else {
            return nil
        }

        let checksum = token.lowercased()
        guard checksum.count == 64, checksum.allSatisfy(\.isHexDigit) else {
            return nil
        }

        return checksum
    }

    nonisolated static func installBlocker(for appURL: URL) -> String? {
        let path = appURL.path
        if path.contains("/DerivedData/") || path.contains("/Build/Products/") {
            return "This copy is in an Xcode build folder. Install the app in Applications to use in-app updates."
        }

        let parentPath = appURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parentPath),
              FileManager.default.isWritableFile(atPath: path) else {
            return "No permission to replace the app in \(parentPath). Download the update manually."
        }

        return nil
    }

    // MARK: - File and process work (off the main thread)

    nonisolated private static func requireSuccess(_ response: URLResponse?) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UpdateError("GitHub sent an unexpected response.")
        }

        guard httpResponse.statusCode == 200 else {
            throw UpdateError("GitHub returned HTTP \(httpResponse.statusCode).")
        }
    }

    nonisolated private static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func extractApp(
        from dmgURL: URL,
        into workDirectory: URL,
        bundleIdentifier: String?
    ) throws -> URL {
        let mountPoint = workDirectory.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        try runProcess("/usr/bin/hdiutil", [
            "attach", "-nobrowse", "-readonly", "-noautoopen", "-quiet",
            "-mountpoint", mountPoint.path,
            dmgURL.path
        ])
        defer {
            _ = try? runProcess("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force", "-quiet"])
        }

        let appURLs = try FileManager.default
            .contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }

        guard let sourceAppURL = appURLs.first(where: { Bundle(url: $0)?.bundleIdentifier == bundleIdentifier }) else {
            throw UpdateError("The DMG does not contain this app.")
        }

        let stagedAppURL = workDirectory.appendingPathComponent(sourceAppURL.lastPathComponent)
        try runProcess("/usr/bin/ditto", [sourceAppURL.path, stagedAppURL.path])
        return stagedAppURL
    }

    nonisolated private static func validateStagedApp(
        _ appURL: URL,
        expectedVersion: String,
        bundleIdentifier: String?
    ) throws {
        guard let bundle = Bundle(url: appURL),
              bundle.bundleIdentifier == bundleIdentifier else {
            throw UpdateError("The downloaded app has a different bundle identifier.")
        }

        let stagedVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard compareVersions(stagedVersion, expectedVersion) == .orderedSame else {
            throw UpdateError("The downloaded app is version \(stagedVersion), expected \(expectedVersion).")
        }

        do {
            try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])
        } catch {
            throw UpdateError("The downloaded app's code signature is invalid.")
        }
    }

    /// Paths go in as arguments, never into the script text.
    private static let installerScript = """
    #!/bin/sh
    pid="$1"; staged="$2"; target="$3"; workdir="$4"
    PATH=/usr/bin:/bin

    # Wait up to 30s for the running app to quit.
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -gt 300 ]; then
        rm -rf "$workdir"
        exit 1
      fi
      sleep 0.1
    done

    if ! swapdir=$(mktemp -d "${target}.update.XXXXXXXX"); then
      rm -rf "$workdir"
      open "$target"
      exit 1
    fi
    replacement="$swapdir/replacement.app"
    backup="$swapdir/backup.app"

    cleanup() {
      rm -rf "$swapdir" "$workdir"
    }

    if ! ditto "$staged" "$replacement"; then
      cleanup
      open "$target"
      exit 1
    fi

    if ! mv "$target" "$backup"; then
      cleanup
      open "$target"
      exit 1
    fi

    if mv "$replacement" "$target"; then
      if open "$target"; then
        cleanup
        exit 0
      fi
      mv "$target" "$replacement" || exit 1
    fi

    mv "$backup" "$target" || exit 1
    open "$target"
    cleanup
    exit 1
    """

    private static func launchInstaller(
        stagedAppURL: URL,
        targetAppURL: URL,
        workDirectory: URL
    ) throws {
        let scriptURL = workDirectory.appendingPathComponent("install.sh")
        try installerScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            stagedAppURL.path,
            targetAppURL.path,
            workDirectory.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    @discardableResult
    nonisolated private static func runProcess(_ executablePath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output

        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let name = URL(fileURLWithPath: executablePath).lastPathComponent
            throw UpdateError("\(name) failed: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        return text
    }
}
