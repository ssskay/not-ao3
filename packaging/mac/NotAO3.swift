// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Sara Kay (https://sarakay.me)
//
// The Mac app for I Can't Believe It's Not AO3: starts the bundled Python server
// (notao3.py serve) and shows the archive in its own window.
// Your files live in ~/not-ao3 (shelf/, site/, logs/, audits/), never inside the app.

import Cocoa
@preconcurrency import WebKit

let appName = "Not AO3"
let readable: Set<String> = ["md", "markdown", "txt", "html", "htm", "epub", "pdf"]
let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("not-ao3")
let shelf = home.appendingPathComponent("shelf")
let logDir = home.appendingPathComponent("logs")
let appLogURL = logDir.appendingPathComponent("app.log")

func appLog(_ msg: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    let line = "\(stamp) \(msg)\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
    try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: appLogURL) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: appLogURL, atomically: true, encoding: .utf8)
    }
}

func freePort() -> Int {
    // Try the usual port first so bookmarks keep working, then let the system pick one.
    for candidate in [8033, 0] {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(candidate).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if ok != 0 { continue }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) }
        }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
    return 8033
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var server: Process?
    var port = 8033
    var base: URL { URL(string: "http://127.0.0.1:\(port)/")! }
    var ready = false
    var pendingFiles: [URL] = []
    var quitting = false
    var downloads: [ObjectIdentifier: URL] = [:]

    func applicationDidFinishLaunching(_ note: Notification) {
        try? FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        appLog("launch \(appName) \(v), data folder \(home.path)")
        buildMenu()
        buildWindow()
        showMessage("Opening your archive…", detail: "The first launch takes a few seconds while the demo shelf is built.")
        startServer()
        if !pendingFiles.isEmpty { addToShelf(pendingFiles); pendingFiles = [] }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ note: Notification) {
        quitting = true
        if let s = server, s.isRunning { appLog("stopping server pid \(s.processIdentifier)"); s.terminate() }
    }

    // Files dropped on the Dock icon or opened with the app go onto the shelf.
    func application(_ app: NSApplication, open urls: [URL]) {
        if window == nil { pendingFiles += urls } else { addToShelf(urls) }
    }

    // MARK: server

    func startServer() {
        guard let res = Bundle.main.resourceURL else { return }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let python = res.appendingPathComponent("python-\(arch)/bin/python3")
        let script = res.appendingPathComponent("notao3/notao3.py")
        port = freePort()
        let p = Process()
        p.executableURL = python
        p.arguments = [script.path, "serve", "--no-open", "--idle-hours", "0", "--port", String(port)]
        var env = ProcessInfo.processInfo.environment
        env["NOTAO3_HOME"] = home.path
        env["NOTAO3_APP"] = "1"
        env["PYTHONPATH"] = res.appendingPathComponent("site-packages").path
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        p.environment = env
        let outURL = logDir.appendingPathComponent("server-output.log")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: outURL) { p.standardOutput = h; p.standardError = h }
        p.terminationHandler = { [weak self] proc in
            appLog("server exited with status \(proc.terminationStatus)")
            DispatchQueue.main.async { self?.serverDied(status: proc.terminationStatus) }
        }
        do {
            try p.run()
            server = p
            appLog("server pid \(p.processIdentifier) on port \(port) (\(arch))")
            waitForServer(tries: 0)
        } catch {
            appLog("couldn't start the server: \(error)")
            showMessage("The archive couldn't start.", detail: "\(error.localizedDescription)\nDetails: \(logDir.path)")
        }
    }

    func waitForServer(tries: Int) {
        let ping = base.appendingPathComponent("api/ping")
        URLSession.shared.dataTask(with: ping) { [weak self] _, resp, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if (resp as? HTTPURLResponse)?.statusCode == 200 {
                    appLog("server ready after \(tries) checks")
                    self.ready = true
                    self.web.load(URLRequest(url: self.base))
                } else if self.server?.isRunning == true && tries < 600 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.waitForServer(tries: tries + 1) }
                } else if self.server?.isRunning == true {
                    self.showMessage("The archive is taking a long time to build.",
                                     detail: "It's still working. Details: \(logDir.path)")
                }
            }
        }.resume()
    }

    func serverDied(status: Int32) {
        guard !quitting else { return }
        ready = false
        showMessage("The archive stopped (status \(status)).",
                    detail: "Choose File → Restart Archive to start it again. Details are in \(logDir.path).")
    }

    @objc func restartServer(_ sender: Any?) {
        if let s = server, s.isRunning { s.terminationHandler = nil; s.terminate(); s.waitUntilExit() }
        showMessage("Restarting…", detail: "")
        startServer()
    }

    // MARK: window

    func buildWindow() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // keeps kudos and Mark for Later between launches
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.setValue(false, forKey: "drawsBackground")
        let saved = UserDefaults.standard.double(forKey: "pageZoom")
        web.pageZoom = saved > 0 ? saved : 1.1

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "I Can't Believe It's Not AO3"
        window.contentView = web
        window.center()
        window.setFrameAutosaveName("NotAO3Main")
        window.makeKeyAndOrderFront(nil)
    }

    func showMessage(_ title: String, detail: String) {
        let esc = { (s: String) in s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        let page = """
        <html><body style="font-family: Georgia, serif; color:#2a2a2a; background:#fff; display:flex; align-items:center;
        justify-content:center; height:90vh; text-align:center"><div><h1 style="color:#900; font-weight:normal">\(esc(title))</h1>
        <p style="font-size:1.1em; white-space:pre-wrap">\(esc(detail))</p></div></body></html>
        """
        web.loadHTMLString(page, baseURL: nil)
    }

    // MARK: menus

    func buildMenu() {
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            if let t = target { item.target = t }
            menu.addItem(item)
        }
        func top(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(); let m = NSMenu(title: title); build(m); item.submenu = m; main.addItem(item)
        }
        top(appName) { m in
            add(m, "About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
            m.addItem(.separator())
            add(m, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
            add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            add(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)), "")
            m.addItem(.separator())
            add(m, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")
        }
        top("File") { m in
            add(m, "Post New Work", #selector(postNewWork(_:)), "n", target: self)
            add(m, "Add Files to Shelf…", #selector(addFiles(_:)), "o", target: self)
            add(m, "Open Shelf Folder", #selector(openShelf(_:)), "o", [.command, .shift], target: self)
            m.addItem(.separator())
            add(m, "Show Logs", #selector(openLogs(_:)), "", target: self)
            add(m, "Restart Archive", #selector(restartServer(_:)), "", target: self)
            m.addItem(.separator())
            add(m, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        }
        top("Edit") { m in
            add(m, "Undo", Selector(("undo:")), "z")
            add(m, "Redo", Selector(("redo:")), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cut", #selector(NSText.cut(_:)), "x")
            add(m, "Copy", #selector(NSText.copy(_:)), "c")
            add(m, "Paste", #selector(NSText.paste(_:)), "v")
            add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
        }
        top("View") { m in
            add(m, "Home", #selector(goHome(_:)), "h", [.command, .shift], target: self)
            add(m, "Reload", #selector(reload(_:)), "r", target: self)
            m.addItem(.separator())
            add(m, "Bigger Text", #selector(zoomIn(_:)), "+", target: self)
            add(m, "Smaller Text", #selector(zoomOut(_:)), "-", target: self)
            add(m, "Actual Size", #selector(zoomReset(_:)), "0", target: self)
            m.addItem(.separator())
            add(m, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }
        top("History") { m in
            add(m, "Back", #selector(goBack(_:)), "[", target: self)
            add(m, "Forward", #selector(goForward(_:)), "]", target: self)
        }
        top("Window") { m in
            add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, "Zoom", #selector(NSWindow.performZoom(_:)), "")
            NSApp.windowsMenu = m
        }
        top("Help") { m in
            add(m, "\(appName) on GitHub", #selector(openRepo(_:)), "", target: self)
            NSApp.helpMenu = m
        }
        NSApp.mainMenu = main
    }

    @objc func postNewWork(_ s: Any?) { if ready { web.load(URLRequest(url: base.appendingPathComponent("works/new.html"))) } }
    @objc func goHome(_ s: Any?) { if ready { web.load(URLRequest(url: base)) } }
    @objc func reload(_ s: Any?) { if ready { web.reload() } }
    @objc func goBack(_ s: Any?) { web.goBack() }
    @objc func goForward(_ s: Any?) { web.goForward() }
    @objc func zoomIn(_ s: Any?) { setZoom(web.pageZoom + 0.1) }
    @objc func zoomOut(_ s: Any?) { setZoom(web.pageZoom - 0.1) }
    @objc func zoomReset(_ s: Any?) { setZoom(1.0) }
    func setZoom(_ z: CGFloat) {
        web.pageZoom = min(3, max(0.5, z))
        UserDefaults.standard.set(Double(web.pageZoom), forKey: "pageZoom")
    }
    @objc func openShelf(_ s: Any?) { NSWorkspace.shared.open(shelf) }
    @objc func openLogs(_ s: Any?) { NSWorkspace.shared.open(logDir) }
    @objc func openRepo(_ s: Any?) { NSWorkspace.shared.open(URL(string: "https://github.com/ssskay/not-ao3")!) }

    @objc func addFiles(_ s: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Pick files (or a folder of them) to add to your shelf."
        panel.prompt = "Add to Shelf"
        panel.beginSheetModal(for: window) { [weak self] r in
            if r == .OK { self?.addToShelf(panel.urls) }
        }
    }

    func addToShelf(_ urls: [URL]) {
        let fm = FileManager.default
        var added = 0, skipped: [String] = []
        for src in urls {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: src.path, isDirectory: &isDir)
            if !isDir.boolValue && !readable.contains(src.pathExtension.lowercased()) {
                skipped.append(src.lastPathComponent); continue
            }
            var dest = shelf.appendingPathComponent(src.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let stem = src.deletingPathExtension().lastPathComponent
                let ext = src.pathExtension
                dest = shelf.appendingPathComponent(ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"); n += 1
            }
            do { try fm.copyItem(at: src, to: dest); added += 1; appLog("added to shelf: \(dest.lastPathComponent)") }
            catch { appLog("couldn't add \(src.path): \(error)"); skipped.append(src.lastPathComponent) }
        }
        if !skipped.isEmpty {
            let a = NSAlert()
            a.messageText = added > 0 ? "Added \(added), skipped \(skipped.count)" : "Nothing added"
            a.informativeText = "This reader can open Markdown, text, saved web pages, EPUB and PDF files. Skipped: "
                + skipped.prefix(8).joined(separator: ", ")
            a.beginSheetModal(for: window)
        }
        // The server notices shelf changes within a few seconds and rebuilds.
        if added > 0 && ready {
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                self?.web.load(URLRequest(url: self!.base.appendingPathComponent("works/index.html")))
            }
        }
    }

    // MARK: web view

    func isLocal(_ url: URL?) -> Bool {
        guard let u = url else { return true }
        if u.scheme == "about" || u.scheme == "data" || u.scheme == "blob" { return true }
        return (u.host == "127.0.0.1" || u.host == "localhost") && u.port == port
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { return decisionHandler(.download) }
        if let u = action.request.url, u.isFileURL {   // a file dropped on the window
            addToShelf([u])
            return decisionHandler(.cancel)
        }
        if !isLocal(action.request.url), let u = action.request.url, action.targetFrame?.isMainFrame != false {
            appLog("opening outside link in the browser: \(u.absoluteString)")
            NSWorkspace.shared.open(u)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var dest = dl.appendingPathComponent(suggestedFilename)
        var n = 2
        let stem = (suggestedFilename as NSString).deletingPathExtension, ext = (suggestedFilename as NSString).pathExtension
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dl.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"); n += 1
        }
        appLog("downloading to \(dest.path)")
        downloads[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        appLog("download finished")
        if let p = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            NSWorkspace.shared.activateFileViewerSelecting([p])
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        appLog("download failed: \(error)")
    }

    // target=_blank links: local ones open in this window, others in the browser
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url {
            if isLocal(u) { webView.load(action.request) } else { NSWorkspace.shared.open(u) }
        }
        return nil
    }

    // <input type="file"> on Post New Work
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        panel.allowedContentTypes = []
        panel.beginSheetModal(for: window) { r in completionHandler(r == .OK ? panel.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message
        a.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in completionHandler(r == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, didFail nav: WKNavigation!, withError error: Error) { appLog("page failed: \(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError error: Error) {
        appLog("page failed to load: \(error)")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
