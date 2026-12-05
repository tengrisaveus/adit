import CryptoKit
import Foundation

/// The Python that runs Adit's scripts, found or fetched without asking.
///
/// /usr/bin/python3 is only a stub until Apple's Command Line Tools are
/// installed: running it then pops up macOS's install dialog. So it is used
/// only when the tools are there. Otherwise Adit downloads a self-contained
/// Python (python-build-standalone, ~25 MB, checksum pinned below) into its
/// support folder, once, in the background. Nobody is asked anything.
final class PythonRuntime: ObservableObject {
    static let shared = PythonRuntime()

    enum State: Equatable { case checking, ready, downloading(Double), failed(String) }
    @Published private(set) var state = State.checking

    private static let release = "20261201"
    private static let version = "3.12.16"
    private static let checksums = [
        "aarch64": "36a3944fac60849b70a557f7b3ae6bbe71ffd8776a903b836e9517067de83f65",
        "x86_64": "67787e702e1deee0e5b718668371b122ae3df669298890c47a5a1b03874b1607",
    ]

    private static var folder: URL { Adit.support.appendingPathComponent("python", isDirectory: true) }
    private static var ownPython: URL { folder.appendingPathComponent("bin/python3") }

    /// The interpreter to run, or nil while there is none yet.
    private(set) var path: String?
    private var started = false
    private let lock = NSLock()

    /// Looks for a usable Python and downloads one if there is none. Safe to call often.
    func ensure() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .utility).async { self.prepare() }
    }

    /// Waits (off the main thread) while Python is being fetched; nil if it could not be.
    func waitForPath(timeout: TimeInterval = 300) -> String? {
        ensure()
        let end = Date().addingTimeInterval(timeout)
        while path == nil, Date() < end {
            lock.lock(); let running = started; lock.unlock()
            if !running { return nil }   // the download failed; the next call tries again
            Thread.sleep(forTimeInterval: 0.25)
        }
        return path
    }

    private func set(_ state: State) { DispatchQueue.main.async { self.state = state } }

    private func prepare() {
        if FileManager.default.isExecutableFile(atPath: Self.ownPython.path) {
            path = Self.ownPython.path
        } else if !Self.ignoreSystem, Self.commandLineToolsPython() {
            path = "/usr/bin/python3"
        }
        if path != nil { set(.ready); return }
        download()
    }

    /// Test build: `--own-python` acts as if the Command Line Tools were missing.
    #if ADIT_TEST
    private static let ignoreSystem = CommandLine.arguments.contains("--own-python")
    #else
    private static let ignoreSystem = false
    #endif

    /// True when /usr/bin/python3 is real: Xcode or the Command Line Tools are installed.
    static func commandLineToolsPython() -> Bool {
        let developer = SetupModel.run("/usr/bin/xcode-select", ["-p"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return !developer.isEmpty && FileManager.default.isExecutableFile(atPath: developer + "/usr/bin/python3")
    }

    private func download() {
        #if arch(arm64)
        let arch = "aarch64"
        #else
        let arch = "x86_64"
        #endif
        let name = "cpython-\(Self.version)+\(Self.release)-\(arch)-apple-darwin-install_only_stripped.tar.gz"
        let url = URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/\(Self.release)/"
                      + name.replacingOccurrences(of: "+", with: "%2B"))!
        set(.downloading(0))
        log("python: downloading \(name)")
        let task = URLSession.shared.downloadTask(with: url) { file, response, error in
            guard let file, (response as? HTTPURLResponse)?.statusCode == 200 else {
                return self.fail("download: \(error?.localizedDescription ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")")
            }
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == Self.checksums[arch] else {
                return self.fail("checksum mismatch")
            }
            self.install(file)
        }
        let observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            self.set(.downloading(progress.fractionCompleted))
        }
        objc_setAssociatedObject(task, "progress", observation, .OBJC_ASSOCIATION_RETAIN)
        task.resume()
    }

    /// The archive holds python/bin/python3 …: unpack next to the target, then move in place.
    private func install(_ archive: URL) {
        let fm = FileManager.default
        let staging = Adit.support.appendingPathComponent("python-unpacking", isDirectory: true)
        try? fm.removeItem(at: staging)
        try? fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", staging.path]
        guard (try? tar.run()) != nil else { return fail("tar did not start") }
        tar.waitUntilExit()
        let unpacked = staging.appendingPathComponent("python", isDirectory: true)
        guard tar.terminationStatus == 0,
              fm.isExecutableFile(atPath: unpacked.appendingPathComponent("bin/python3").path) else {
            return fail("unpack failed (\(tar.terminationStatus))")
        }
        try? fm.removeItem(at: Self.folder)
        do { try fm.moveItem(at: unpacked, to: Self.folder) } catch { return fail("move: \(error.localizedDescription)") }
        try? fm.removeItem(at: staging)
        path = Self.ownPython.path
        log("python: ready at \(Self.ownPython.path)")
        set(.ready)
    }

    private func fail(_ reason: String) {
        log("python: \(reason)")
        lock.lock()
        started = false   // the next lookup or setup check tries again
        lock.unlock()
        set(.failed(reason))
    }
}
