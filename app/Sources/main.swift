import Cocoa
import WebKit

/// Vista web che accetta un'app trascinata dal Finder.
final class DropWebView: WKWebView {
    var onHover: ((Bool) -> Void)?
    var onDrop: ((String) -> Void)?

    private func appPath(_ info: NSDraggingInfo) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)
        guard let urls = objects as? [URL] else { return nil }
        return urls.first(where: { $0.pathExtension.lowercased() == "app" })?.path
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard appPath(sender) != nil else { return [] }
        onHover?(true)
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return appPath(sender) != nil ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { onHover?(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { return appPath(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHover?(false)
        guard let path = appPath(sender) else { return false }
        onDrop?(path)
        return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}
}

/// Fascia trasparente in alto: trascinandola si sposta la finestra, con il doppio clic si ingrandisce.
final class DragStrip: NSView {
    static let height: CGFloat = 36     // i pulsanti della pagina cominciano a 38

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var window: NSWindow!
    private var web: DropWebView!
    private var pageReady = false
    private var pendingPath: String?
    private var busy = false
    private var scanning: Process?
    private var scanCount = 0
    private let pendingKey = "pendingPath"
    private let ignoreQueue = DispatchQueue(label: "nebula.ignore", qos: .userInitiated)

    // MARK: Avvio

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "app")
        web = DropWebView(frame: NSRect(x: 0, y: 0, width: 860, height: 580), configuration: config)
        web.navigationDelegate = self
        web.registerForDraggedTypes([.fileURL])
        web.onHover = { [weak self] over in self?.send(["type": "hover", "over": over]) }
        web.onDrop = { [weak self] path in self?.open(path) }

        window = NSWindow(contentRect: web.frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Nebula"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        // La pagina occupa tutta la finestra, barra del titolo compresa: sopra ci va la fascia per spostarla.
        let content = NSView(frame: web.frame)
        web.autoresizingMask = [.width, .height]
        content.addSubview(web)
        let strip = DragStrip(frame: NSRect(x: 0, y: web.frame.height - DragStrip.height, width: web.frame.width, height: DragStrip.height))
        strip.autoresizingMask = [.width, .minYMargin]
        content.addSubview(strip, positioned: .above, relativeTo: web)
        window.contentView = content
        window.makeFirstResponder(web)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let ui = URL(fileURLWithPath: Engine.resource("ui"), isDirectory: true)
        web.loadFileURL(ui.appendingPathComponent("index.html"), allowingReadAccessTo: ui)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Mai chiudersi a metà di una cancellazione.
        if busy { return .terminateCancel }
        Engine.stopAll()
        return .terminateNow
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.pathExtension.lowercased() == "app" }) { open(url.path) }
    }

    private func open(_ path: String) {
        guard !busy else { return }
        if pageReady { scan(path) } else { pendingPath = path }
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Nascondi Nebula", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Esci da Nebula", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Modifica")
        editMenu.addItem(withTitle: "Taglia", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copia", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Incolla", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Seleziona tutto", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Finestra")
        winMenu.addItem(withTitle: "Contrai", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Chiudi", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        main.addItem(winItem)

        NSApp.mainMenu = main
    }

    // MARK: Ponte con la pagina

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.nebula.receive(" + json + ")", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Solo i file dell'app: niente siti, niente file trascinati.
        let base = URL(fileURLWithPath: Engine.resource("ui"), isDirectory: true).path + "/"
        guard let url = navigationAction.request.url, url.isFileURL, url.path.hasPrefix(base) else { return .cancel }
        return .allow
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "ready":
            pageReady = true
            listApps()
            updateArchive()
            let saved = UserDefaults.standard.string(forKey: pendingKey)
            UserDefaults.standard.removeObject(forKey: pendingKey)
            if saved == "storico:" { send(["type": "showHistory"]) }
            if let path = pendingPath ?? saved, Engine.exists(path) { scan(path) }
            pendingPath = nil
        case "list":
            listApps()
        case "scan":
            if let path = body["path"] as? String { scan(path) }
        case "pick":
            pickApp()
        case "delete":
            if let path = body["path"] as? String, let items = body["items"] as? [String] {
                delete(path, items: items, kill: body["kill"] as? Bool ?? false, keep: body["keep"] as? Bool ?? false,
                       trash: body["trash"] as? Bool ?? true)
            }
        case "history":
            DispatchQueue.global(qos: .userInitiated).async {
                var found: [[String]] = []
                _ = Engine.run("/bin/sh", [Engine.resource("uninstall.sh"), "--history", "--porcelain"]) { line in
                    found.append(line.components(separatedBy: "\t"))
                }
                let rows = found
                DispatchQueue.main.async { self.send(["type": "history", "rows": rows]) }
            }
        case "restore":
            if let id = body["id"] as? String {
                guard !busy else { break }
                guard Engine.hasFullDiskAccess() else {
                    send(["type": "restoreAccess", "id": id])
                    break
                }
                job([Engine.resource("uninstall.sh"), "--restore", id, "--porcelain"], progress: "restoreProgress", done: "restoreDone") {}
            }
        case "access":
            send(["type": "access", "granted": Engine.hasFullDiskAccess()])
        case "ignore":
            // Elenco dei file che non sono resti. Una modifica alla volta, nell'ordine dei clic.
            var args = [Engine.resource("uninstall.sh"), "--ignored", "--porcelain"]
            for path in body["add"] as? [String] ?? [] { args += ["--ignore", path] }
            for path in body["remove"] as? [String] ?? [] { args += ["--unignore", path] }
            let list = args
            ignoreQueue.async {
                var found: [String] = []
                let result = Engine.run("/bin/sh", list) { line in
                    if line.hasPrefix("IGNORED\t") { found.append(String(line.dropFirst(8))) }
                }
                let paths = found
                DispatchQueue.main.async {
                    self.send(["type": "ignored", "paths": paths, "ok": result.code == 0, "log": result.errors])
                }
            }
        case "openSettings":
            // macOS può riavviare Nebula appena dai il permesso: ricorda dove eravamo.
            if let path = body["path"] as? String { UserDefaults.standard.set(path, forKey: pendingKey) }
            if body["silent"] as? Bool == true { break }
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        case "resetAccess":
            // Toglie la voce rimasta da una versione precedente: in elenco sembra attiva ma non vale.
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Engine.run("/usr/bin/tccutil", ["reset", "SystemPolicyAllFiles", Engine.bundleID]) { _ in }
                DispatchQueue.main.async { self.send(["type": "accessReset", "ok": result.code == 0]) }
            }
        case "cancelScan":
            stopScan()
        case "forget":
            UserDefaults.standard.removeObject(forKey: pendingKey)
        case "revealSelf":
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case "reveal":
            if let path = body["path"] as? String {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        case "relaunch":
            relaunch()
        default:
            break
        }
    }

    // MARK: Azioni

    private func iconData(_ path: String) -> String {
        let side = 320
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        // Senza una dimensione grande macOS consegna la versione da 32 punti.
        let icon = NSWorkspace.shared.icon(forFile: path == Engine.orphans ? Bundle.main.bundlePath : path)
        icon.size = NSSize(width: side, height: side)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return "" }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    private func displayName(_ path: String) -> String {
        if path == Engine.orphans { return "Resti orfani" }
        if path.hasPrefix(Engine.leftovers) { return String(path.dropFirst(Engine.leftovers.count)) }
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private func listApps() {
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = Engine.installedApps()
            DispatchQueue.main.async {
                let apps = paths.map { ["path": $0, "name": self.displayName($0)] }
                self.send(["type": "apps", "apps": apps, "home": NSHomeDirectory()])
            }
            // Icone e dimensioni arrivano dopo, una alla volta, così la finestra si apre subito.
            for path in paths {
                DispatchQueue.main.async { self.send(["type": "icon", "path": path, "icon": self.iconData(path)]) }
            }
            for path in paths {
                let bytes = Engine.size(of: path)
                DispatchQueue.main.async { self.send(["type": "size", "path": path, "bytes": bytes]) }
            }
        }
    }

    private func updateArchive() {
        send(["type": "archive", "state": "checking", "date": Archive.currentDate()])
        Archive.update { state in
            let date = Archive.currentDate()
            DispatchQueue.main.async { self.send(["type": "archive", "state": state, "date": date]) }
        }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Scegli"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            if url.pathExtension.lowercased() == "app" { self.scan(url.path) }
        }
    }

    /// Ferma la ricerca in corso, se c'è. Legge soltanto, quindi si può interrompere in ogni momento.
    private func stopScan() {
        scanCount += 1
        if let process = scanning { Engine.stop(process) }
        scanning = nil
    }

    private func scan(_ path: String) {
        guard !busy else { return }
        stopScan()
        let ticket = scanCount
        send(["type": "scanStart", "path": path, "name": displayName(path), "icon": iconData(path)])
        DispatchQueue.global(qos: .userInitiated).async {
            var events: [[String]] = []
            let result = Engine.run("/bin/sh", [Engine.resource("uninstall.sh")] + Engine.target(path) + ["--porcelain"], onStart: { process in
                DispatchQueue.main.async {
                    // Nel frattempo la ricerca può essere stata annullata
                    if ticket == self.scanCount { self.scanning = process } else { Engine.stop(process) }
                }
            }) { line in
                let row = line.components(separatedBy: "\t")
                guard row[0] == "PROGRESS", row.count >= 3 else {
                    events.append(row)
                    return
                }
                let percent = Int(row[1]) ?? 0, step = row[2]
                DispatchQueue.main.async {
                    guard ticket == self.scanCount else { return }
                    self.send(["type": "scanProgress", "path": path, "percent": percent, "step": step])
                }
            }
            let rows = events
            DispatchQueue.main.async {
                guard ticket == self.scanCount else { return }
                self.scanning = nil
                self.send(["type": "scan", "path": path, "rows": rows,
                           "code": Int(result.code), "log": result.errors,
                           "access": Engine.hasFullDiskAccess()])
            }
        }
    }

    private func delete(_ path: String, items: [String], kill: Bool, keep: Bool, trash: Bool) {
        guard !busy, !items.isEmpty else { return }
        guard Engine.hasFullDiskAccess() else {
            send(["type": "access", "granted": false, "needed": true])
            return
        }
        let list = FileManager.default.temporaryDirectory
            .appendingPathComponent("nebula-" + UUID().uuidString + ".txt")
        do {
            try (items.joined(separator: "\n") + "\n").write(to: list, atomically: true, encoding: .utf8)
        } catch {
            send(["type": "done", "code": 1, "log": error.localizedDescription])
            return
        }
        var args = [Engine.resource("uninstall.sh")] + Engine.target(path) + ["--delete", "--porcelain", "--only", list.path]
        if kill { args.append("--kill") }
        if keep { args.append("--keep-fda") }
        if trash { args.append("--trash") }
        job(args, progress: "progress", done: "done") {
            try? FileManager.default.removeItem(at: list)
        }
    }

    /// Lancia lo script e racconta alla pagina ogni passo. Un solo lavoro alla volta.
    private func job(_ args: [String], progress: String, done: String, cleanup: @escaping () -> Void) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Engine.run("/bin/sh", args) { line in
                let row = line.components(separatedBy: "\t")
                DispatchQueue.main.async { self.send(["type": progress, "row": row]) }
            }
            DispatchQueue.main.async {
                cleanup()
                self.busy = false
                self.send(["type": done, "code": Int(result.code), "log": result.errors])
            }
        }
    }

    private func relaunch() {
        guard !busy else { return }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
                            "nebula", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? helper.run()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
