import Foundation

/// Motore: lancia uninstall.sh --porcelain, che scrive
/// una riga per evento, campi separati da TAB.
enum Engine {
    static let bundleID = "it.redsolo78.nebula-cleaner"

    static func resource(_ name: String) -> String {
        return (Bundle.main.resourcePath ?? "") + "/" + name
    }

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["__CFBundleIdentifier"] = bundleID
        env["SUDO_ASKPASS"] = resource("askpass.sh")
        env["LANG"] = "it_IT.UTF-8"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// Due posti leggibili solo con l'Accesso completo al disco: ne basta uno, come in uninstall.sh.
    static func hasFullDiskAccess() -> Bool {
        let library = NSHomeDirectory() + "/Library"
        let fd = open(library + "/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: library + "/Safari")) != nil
    }

    // Processi in corso, per fermarli tutti quando l'app si chiude.
    private static let lock = NSLock()
    private static var running: [Process] = []
    private static var quitting = false

    /// Ferma un processo e tutto quello che ha lanciato.
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: "/bin/sh")
        killer.arguments = ["-c", "k(){ for c in $(/usr/bin/pgrep -P \"$1\"); do (k \"$c\"); kill \"$c\" 2>/dev/null; done; }; k \"$1\"; kill \"$1\" 2>/dev/null",
                            "nebula", String(process.processIdentifier)]
        if (try? killer.run()) != nil { killer.waitUntilExit() } else { process.terminate() }
    }

    static func stopAll() {
        lock.lock()
        quitting = true
        let list = running
        lock.unlock()
        for process in list { stop(process) }
    }

    /// Lancia un comando e consegna ogni riga di stdout. Blocca: va chiamata fuori dal main thread.
    static func run(_ launchPath: String, _ args: [String], onStart: (Process) -> Void = { _ in }, onLine: (String) -> Void) -> (code: Int32, errors: String) {
        let errURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nebula-" + UUID().uuidString + ".log")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        process.environment = environment()
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        if let errHandle = try? FileHandle(forWritingTo: errURL) {
            process.standardError = errHandle
        } else {
            process.standardError = FileHandle.nullDevice
        }
        lock.lock()
        if quitting {
            lock.unlock()
            return (143, "")
        }
        do {
            try process.run()
        } catch {
            lock.unlock()
            return (127, error.localizedDescription)
        }
        running.append(process)
        lock.unlock()
        onStart(process)

        var buffer = Data()
        while true {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: nl)...])
                onLine(line)
            }
        }
        if !buffer.isEmpty { onLine(String(decoding: buffer, as: UTF8.self)) }
        process.waitUntilExit()
        lock.lock()
        running.removeAll { $0 === process }
        lock.unlock()
        let errors = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return (process.terminationStatus, errors)
    }

    /// "resti:Nome" indica un'app che non c'è più, di cui restano solo i dati.
    static let leftovers = "resti:"

    /// Tutti i resti di app che non ci sono più, trovati dallo script.
    static let orphans = "orfani:"

    static func target(_ path: String) -> [String] {
        if path == orphans { return ["--orphans"] }
        guard path.hasPrefix(leftovers) else { return [path] }
        var name = String(path.dropFirst(leftovers.count)).replacingOccurrences(of: "/", with: "")
        while name.hasPrefix("-") { name.removeFirst() }
        return [name, "--leftovers"]
    }

    static func exists(_ path: String) -> Bool {
        return path == orphans || path.hasPrefix(leftovers) || FileManager.default.fileExists(atPath: path)
    }

    static func size(of path: String) -> Int {
        var kb = 0
        _ = run("/usr/bin/du", ["-sk", path]) { line in
            if let first = line.split(separator: "\t").first, let n = Int(first) { kb = n }
        }
        return kb * 1024
    }

    /// App disinstallabili: niente app di sistema, niente Nebula stessa.
    static func installedApps() -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        for base in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for name in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                let path = base + "/" + name
                if name.hasSuffix(".app") {
                    found.append(path)
                } else {
                    var isDir: ObjCBool = false
                    guard !name.hasPrefix("."),
                          fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                    for inner in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") {
                        found.append(path + "/" + inner)
                    }
                }
            }
        }
        return found.filter { path in
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if real.hasPrefix("/System/") { return false }
            let id = Bundle(path: path)?.bundleIdentifier ?? ""
            return id != bundleID && id != "com.apple.Safari"
        }
    }
}
