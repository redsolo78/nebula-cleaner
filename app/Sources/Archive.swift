import Foundation

/// L'archivio dei residui: quello dentro l'app, o uno più recente scaricato da GitHub.
/// Scarica soltanto: non manda niente sulle app di questo Mac.
enum Archive {
    static let address = "https://raw.githubusercontent.com/redsolo78/nebula-cleaner/archivio/residui.tsv"
    static let host = "raw.githubusercontent.com"
    static let maxBytes = 20_000_000

    static var folder: URL {
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Nebula Cleaner", isDirectory: true)
    }
    static var downloaded: URL { return folder.appendingPathComponent("residui.tsv") }
    static var bundled: URL { return URL(fileURLWithPath: Engine.resource("residui.tsv")) }

    /// Data scritta nella seconda riga: "# Aggiornato: 2026-12-30".
    static func date(in text: Substring) -> String {
        for line in text.split(separator: "\n", maxSplits: 3).prefix(3) where line.hasPrefix("# Aggiornato: ") {
            let value = String(line.dropFirst(14))
            if value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil { return value }
        }
        return ""
    }

    static func date(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        let head = handle.readData(ofLength: 600)
        try? handle.close()
        return date(in: Substring(String(decoding: head, as: UTF8.self)))
    }

    static func currentDate() -> String { return max(date(of: bundled), date(of: downloaded)) }

    private static func rows(_ text: String) -> [Substring] {
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }
    }

    /// Lo script cancella in base a questo file: al minimo dubbio si tiene quello di prima.
    static func isValid(_ text: String) -> Bool {
        guard text.hasPrefix("# Residui per app"), !date(in: text.prefix(600)).isEmpty else { return false }
        let new = rows(text)
        let old = rows((try? String(contentsOf: bundled, encoding: .utf8)) ?? "")
        guard !old.isEmpty, new.count * 10 >= old.count * 8 else { return false }
        let roots = ["~/", "/Library/", "/Users/Shared/", "/opt/", "/usr/local/"]
        for row in new {
            let f = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 4, !f[0].isEmpty, !f[3].isEmpty else { return false }
            if f[2] == "ID" { continue }
            guard f[2] == "P", !f[3].contains(".."), roots.contains(where: { f[3].hasPrefix($0) }) else { return false }
        }
        return true
    }

    /// Controlla al massimo una volta al giorno. `done` riceve "ok" oppure "failed".
    static func update(done: @escaping (String) -> Void) {
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: "archiveCheck")
        let now = Date().timeIntervalSince1970
        if now - last < 86_400, last <= now { return done("ok") }
        guard let url = URL(string: address) else { return done("failed") }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if FileManager.default.fileExists(atPath: downloaded.path), let tag = defaults.string(forKey: "archiveTag") {
            request.setValue(tag, forHTTPHeaderField: "If-None-Match")
        }
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard let http = response as? HTTPURLResponse,
                  http.url?.scheme == "https", http.url?.host == host else { return done("failed") }
            if http.statusCode == 304 {
                defaults.set(now, forKey: "archiveCheck")
                return done("ok")
            }
            guard http.statusCode == 200, let data = data, data.count < maxBytes,
                  let text = String(data: data, encoding: .utf8), isValid(text) else { return done("failed") }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: downloaded, options: .atomic)
            } catch {
                return done("failed")
            }
            defaults.set(now, forKey: "archiveCheck")
            defaults.set(http.value(forHTTPHeaderField: "ETag"), forKey: "archiveTag")
            done("ok")
        }.resume()
    }
}
