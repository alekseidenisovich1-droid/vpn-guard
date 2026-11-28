// VPN Guard — kill switch для выбранных приложений macOS (до 10 штук).
//
// Пока защита включена и VPN не подтверждён, все процессы защищённых приложений
// (окна, помощники, терминалы и запущенные из них программы) ставятся на паузу
// через SIGSTOP. Когда VPN возвращается — продолжают работу (SIGCONT).
// Сеть, DNS, маршруты и файрвол программа не трогает.
//
// VPN считается в порядке, когда одновременно:
//   1) маршрут в интернет идёт через туннель (интерфейс utun*);
//   2) если задан список разрешённых IP — внешний IPv4 из этого списка
//      (минимум один сервис ответил, ни один не назвал чужой IP)
//      и нет утечки IPv6 (внешний IPv6 не виден или он разрешён).
//   Пустой список — проверяется только наличие туннеля.

import Cocoa
import Network
import ServiceManagement

let ipv4Services = ["https://api.ipify.org", "https://ipv4.icanhazip.com", "https://ifconfig.me/ip"]
let ipv6Services = ["https://api6.ipify.org", "https://ipv6.icanhazip.com"]
let maxApps = 10
/// Эти приложения ставить на паузу нельзя — сломается сам Mac или VPN Guard.
let forbiddenBundleIDs: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.loginwindow"]

// MARK: - Проверки сети

func run(_ path: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Интерфейс, через который идёт трафик в интернет (на примере 1.1.1.1).
func routeInterface() -> String {
    for line in run("/sbin/route", ["-n", "get", "1.1.1.1"]).split(separator: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("interface:") { return t.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces) }
    }
    return ""
}

let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 5
    c.timeoutIntervalForResource = 6
    c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    c.connectionProxyDictionary = [:]
    return URLSession(configuration: c)
}()

func fetchIPs(_ urls: [String], done: @escaping ([String]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var ips: [String] = []
    for u in urls {
        guard let url = URL(string: u) else { continue }
        group.enter()
        session.dataTask(with: url) { data, resp, _ in
            defer { group.leave() }
            guard let data, (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            let ip = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ip.isEmpty, ip.count < 64, ip.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return }
            lock.lock(); ips.append(ip); lock.unlock()
        }.resume()
    }
    group.notify(queue: .main) { done(ips) }
}

struct Verdict { let ok: Bool; let text: String; let ip: String; var tunnel = false }

func checkVPN(allowed: Set<String>, done: @escaping (Verdict) -> Void) {
    let iface = routeInterface()
    guard iface.hasPrefix("utun") else {
        done(Verdict(ok: false, text: "VPN-туннель не активен (трафик идёт через \(iface.isEmpty ? "—" : iface))", ip: ""))
        return
    }
    fetchIPs(ipv4Services) { v4 in
        fetchIPs(ipv6Services) { v6 in
            let ip = v4.first ?? ""
            if allowed.isEmpty {
                // Режим «только туннель»: IP не сравниваем, но показываем его.
                done(Verdict(ok: true, text: ip.isEmpty ? "Туннель активен" : "Туннель активен · \(ip)", ip: ip, tunnel: true))
                return
            }
            let bad4 = v4.filter { !allowed.contains($0) }
            let bad6 = v6.filter { !allowed.contains($0) }
            if let b = bad4.first { done(Verdict(ok: false, text: "Чужой IP: \(b)", ip: b, tunnel: true)); return }
            if let b = bad6.first { done(Verdict(ok: false, text: "Утечка IPv6: \(b)", ip: b, tunnel: true)); return }
            if v4.isEmpty { done(Verdict(ok: false, text: "Нет ответа сервисов проверки IP", ip: "", tunnel: true)); return }
            done(Verdict(ok: true, text: "VPN в порядке · \(ip)", ip: ip, tunnel: true))
        }
    }
}

// MARK: - Пауза процессов

/// Все процессы приложения и их потомки (помощники, терминалы, запущенные программы).
func processTree(roots: [pid_t]) -> [pid_t] {
    var children: [pid_t: [pid_t]] = [:]
    for line in run("/bin/ps", ["-axo", "pid=,ppid="]).split(separator: "\n") {
        let parts = line.split(separator: " ").compactMap { Int32($0) }
        if parts.count == 2 { children[parts[1], default: []].append(parts[0]) }
    }
    var result: [pid_t] = []
    var queue = roots
    var seen = Set<pid_t>()
    while let p = queue.first {
        queue.removeFirst()
        if p <= 1 || seen.contains(p) { continue }
        seen.insert(p); result.append(p)
        queue.append(contentsOf: children[p] ?? [])
    }
    return result
}

func runningPIDs(_ bundleIDs: [String]) -> [pid_t] {
    bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).map { $0.processIdentifier } }
}

/// Все PID, которые мы ставили на паузу. Если приложение закрылось, его помощники уходят к launchd
/// и выпадают из дерева — по этому списку они всё равно получат SIGCONT. SIGCONT безвреден для
/// процесса, который не на паузе, так что переиспользованный PID ничего не сломает.
var pausedPIDs = Set<pid_t>()

func signalTree(_ roots: [pid_t], _ sig: Int32) -> Int {
    let me = getpid()
    let pids = processTree(roots: roots).filter { $0 != me }
    for p in pids { kill(p, sig) }
    if sig == SIGSTOP { pausedPIDs.formUnion(pids) }
    return pids.count
}

/// Снять паузу со всего: с текущего дерева и со всех процессов, которые мы когда-либо остановили.
func resumeAll(_ roots: [pid_t]) {
    _ = signalTree(roots, SIGCONT)
    for p in pausedPIDs { kill(p, SIGCONT) }
    pausedPIDs.removeAll()
}

// MARK: - Состояние и логика

struct ProtectedApp: Codable, Hashable, Identifiable {
    let bundleID: String
    let name: String
    let path: String
    var id: String { bundleID }
}

final class Guard: NSObject, ObservableObject, NSApplicationDelegate {
    var d = UserDefaults.standard
    let island = Island()

    @Published var apps: [ProtectedApp] = [] { didSet { saveApps() } }
    @Published var allowed: [String] = [] { didSet { d.set(allowed, forKey: "allowedIPs") } }
    @Published var enabled = true { didSet { d.set(enabled, forKey: "enabled") } }
    @Published private(set) var verdict = Verdict(ok: false, text: "Проверяю…", ip: "")
    @Published private(set) var frozen = false
    @Published private(set) var running: Set<String> = []
    @Published private(set) var bypassUntil = Date.distantPast
    @Published var loginError: String?

    /// Пока нет свежего результата проверки — не ставим на паузу (кроме явной пропажи туннеля).
    var haveVerdict = false
    var checking = false
    /// Растёт при сне и пробуждении: результат проверки, начатой до этого, считается устаревшим.
    var checkGen = 0
    var pendingAnnounce: [String] = []
    var settingsVisible = false

    var item: NSStatusItem!
    let statusLine = NSMenuItem(title: "Проверяю…", action: nil, keyEquivalent: "")
    let toggleItem = NSMenuItem(title: "Защита включена", action: #selector(toggleMenu), keyEquivalent: "")
    let bypassItem = NSMenuItem(title: "Снять паузу на 5 минут (без VPN)", action: #selector(bypass), keyEquivalent: "")
    let monitor = NWPathMonitor()
    var signalSources: [DispatchSourceSignal] = []
    lazy var settings = SettingsWindow(model: self)

    var bundleIDs: [String] { apps.map(\.bundleID) }
    var bypassing: Bool { enabled && Date() < bypassUntil }
    var shouldFreeze: Bool { enabled && haveVerdict && !bypassing && !verdict.ok }
    /// Проверяем сеть только когда это кому-то нужно: запущено защищённое приложение или открыто окно.
    var active: Bool { !running.isEmpty || settingsVisible }

    // MARK: Настройки

    func load() {
        let legacy = d.object(forKey: "enabled") != nil   // настройки от старой версии (только VS Code)
        enabled = d.object(forKey: "enabled") as? Bool ?? true
        allowed = d.stringArray(forKey: "allowedIPs") ?? []
        if let data = d.data(forKey: "apps"), let list = try? JSONDecoder().decode([ProtectedApp].self, from: data) {
            apps = list
        } else if legacy,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") {
            // Переход со старой версии, которая защищала только VS Code.
            apps = [ProtectedApp(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code", path: url.path)]
        }
    }

    func saveApps() {
        if let data = try? JSONEncoder().encode(apps) { d.set(data, forKey: "apps") }
    }

    func name(_ id: String) -> String { apps.first { $0.bundleID == id }?.name ?? id }
    func names(_ ids: [String]) -> String {
        let n = ids.map(name)
        return n.count == 1 ? n[0] : "\(n[0]) и ещё \(n.count - 1)"
    }

    /// Добавление через стандартное окно выбора файла.
    func addApps() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.prompt = "Защитить"
        p.message = "Выберите приложения, которые должны работать только через VPN (до \(maxApps))"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK else { return }
        var skipped: [String] = []
        for url in p.urls {
            let display = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            guard let id = Bundle(url: url)?.bundleIdentifier else { skipped.append(display); continue }
            if apps.contains(where: { $0.bundleID == id }) { continue }
            if forbiddenBundleIDs.contains(id) || id == Bundle.main.bundleIdentifier { skipped.append(display); continue }
            if apps.count >= maxApps { skipped.append(display); continue }
            apps.append(ProtectedApp(bundleID: id, name: display, path: url.path))
        }
        if !skipped.isEmpty {
            let a = NSAlert()
            a.messageText = "Не все приложения добавлены"
            a.informativeText = "Пропущено: \(skipped.joined(separator: ", ")). Максимум — \(maxApps) приложений; системные (Finder, Dock) и сам VPN Guard защищать нельзя."
            a.runModal()
        }
        refreshRunning()
        haveVerdict = false
        fastTick(); checkNow()
    }

    func remove(_ app: ProtectedApp) {
        // Если приложение стоит на паузе — сначала отпускаем.
        _ = signalTree(runningPIDs([app.bundleID]), SIGCONT)
        apps.removeAll { $0.bundleID == app.bundleID }
        refreshRunning()
        apply()
    }

    func addIP(_ raw: String) {
        let ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty, !allowed.contains(ip),
              IPv4Address(ip) != nil || IPv6Address(ip) != nil else { return }
        allowed.append(ip)
        checkNow()
    }

    func removeIP(_ ip: String) { allowed.removeAll { $0 == ip }; checkNow() }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginError = SMAppService.mainApp.status == .requiresApproval ? "Разрешите VPN Guard в Настройках → Основные → Объекты входа" : nil
            } catch { loginError = error.localizedDescription }
        }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        bypassUntil = .distantPast
        apply()
        if on { checkNow() }
    }

    /// Режим для скриншотов (`--showcase`): примерные данные в отдельном хранилище, без проверок сети и пауз.
    func showcase() {
        let suite = "vpnguard.showcase"
        d = UserDefaults(suiteName: suite)!
        let pick = [("com.microsoft.VSCode", "Visual Studio Code"), ("ru.keepcoder.Telegram", "Telegram"),
                    ("com.google.Chrome", "Google Chrome"), ("com.apple.Safari", "Safari")]
        apps = pick.compactMap { id, name in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { ProtectedApp(bundleID: id, name: name, path: $0.path) }
        }
        allowed = ["203.0.113.7"]
        verdict = Verdict(ok: true, text: "VPN в порядке · 203.0.113.7", ip: "203.0.113.7", tunnel: true)
        running = Set(apps.prefix(2).map(\.bundleID))
        UserDefaults.standard.removePersistentDomain(forName: suite)
        settings.show()
    }

    // MARK: Жизненный цикл

    func applicationDidFinishLaunching(_ n: Notification) {
        load()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        for i in [toggleItem, bypassItem] { i.target = self; menu.addItem(i) }
        let check = NSMenuItem(title: "Проверить сейчас", action: #selector(checkNow), keyEquivalent: "r"); check.target = self; menu.addItem(check)
        let open = NSMenuItem(title: "Приложения и настройки…", action: #selector(showSettings), keyEquivalent: ","); open.target = self; menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Выйти (приложения продолжат работу)", action: #selector(quit), keyEquivalent: "q"); quit.target = self; menu.addItem(quit)
        item.menu = menu

        // Любая смена сети — немедленная проверка.
        monitor.pathUpdateHandler = { [weak self] _ in DispatchQueue.main.async { self?.fastTick(); self?.checkNow() } }
        monitor.start(queue: .global())
        // Быстрая проверка туннеля — каждую секунду; полная проверка IP — каждые 8 секунд.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.fastTick() }
        Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in self?.checkNow() }
        // Корректно снимаем паузу при любом завершении.
        for s in [SIGTERM, SIGINT, SIGHUP] {
            signal(s, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
            src.setEventHandler { [weak self] in self?.quit() }
            src.resume()
            signalSources.append(src)
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        refreshRunning()
        pendingAnnounce = Array(running)
        refresh()
        if active { fastTick(); checkNow() }
        // Открыли сами (а не вместе с защищённым приложением) — показываем окно.
        if !launchedAlongsideApp() { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !launchedAlongsideApp() { showSettings() }
        return false
    }

    /// Защищённое приложение запустилось только что — значит, нас открыл его лаунчер, окно не нужно.
    func launchedAlongsideApp() -> Bool {
        bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .contains { ($0.launchDate ?? .distantPast).timeIntervalSinceNow > -20 }
    }

    @objc func showSettings() {
        settings.show()
        settingsVisible = true
        fastTick(); checkNow()
    }

    func settingsClosed() { settingsVisible = false }

    func refreshRunning() {
        running = Set(bundleIDs.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty })
    }

    func bundleID(_ n: Notification) -> String? {
        guard let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier,
              bundleIDs.contains(id) else { return nil }
        return id
    }

    @objc func appLaunched(_ n: Notification) {
        guard let id = bundleID(n) else { return }
        refreshRunning()
        if !pendingAnnounce.contains(id) { pendingAnnounce.append(id) }
        haveVerdict = false
        fastTick()
        checkNow()
    }

    @objc func appTerminated(_ n: Notification) {
        guard let id = bundleID(n) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            guard runningPIDs([id]).isEmpty else { return }
            refreshRunning()
            pendingAnnounce.removeAll { $0 == id }
            // Закрыли приложение, пока оно было на паузе: его осиротевшие помощники тоже отпускаем.
            if running.isEmpty { resumeAll([]); frozen = false }
            island.show(.closed, "Защита снята", "\(name(id)) закрыт", for: 2.4)
            refresh()
        }
    }

    /// Перед сном ставим приложения на паузу заранее: после пробуждения Wi‑Fi может появиться
    /// раньше VPN, и без этого приложения успели бы отправить запросы мимо туннеля.
    @objc func willSleep() {
        checkGen += 1
        checking = false
        verdict = Verdict(ok: false, text: "Mac засыпает — проверю VPN после пробуждения", ip: "")
        haveVerdict = true
        apply()
    }

    /// После пробуждения пауза держится, пока новая полная проверка (туннель + IP) не пройдёт.
    @objc func didWake() {
        checkGen += 1
        checking = false
        verdict = Verdict(ok: false, text: "Проверяю VPN после пробуждения…", ip: "")
        haveVerdict = true
        apply()
        checkNow()
        // Сеть и VPN поднимаются не сразу — несколько быстрых повторов, не ждём 8-секундного таймера.
        for delay in [2.0, 4.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.verdict.ok else { return }
                self.checkNow()
            }
        }
    }

    /// Первое сообщение после запуска защищённого приложения.
    func announce() {
        let ids = pendingAnnounce.filter { running.contains($0) }
        pendingAnnounce.removeAll()
        guard !ids.isEmpty else { return }
        let who = names(ids)
        if !enabled { island.show(.off, "Защита отключена", "\(who) работает без проверки VPN"); return }
        if bypassing { island.show(.bypass, "Пауза защиты", "\(who) · без VPN до \(timeString(bypassUntil))"); return }
        if verdict.ok { island.show(.active, "Защита активна", "\(who) · \(verdict.ip.isEmpty ? "VPN" : verdict.ip)") }
        else { island.show(.paused, "\(who) на паузе", verdict.text) }
    }

    /// Мгновенная реакция на пропажу туннеля, без ожидания сетевых запросов.
    func fastTick() {
        guard active else { return }
        if enabled && !routeInterface().hasPrefix("utun") {
            verdict = Verdict(ok: false, text: "VPN-туннель не активен", ip: "")
            haveVerdict = true
        }
        apply()
        if haveVerdict && !pendingAnnounce.isEmpty && !verdict.ok { announce() }
    }

    @objc func checkNow() {
        guard active, !checking else { return }
        checking = true
        let gen = checkGen
        checkVPN(allowed: Set(allowed)) { [weak self] v in
            guard let self, gen == self.checkGen else { return }
            self.checking = false
            self.verdict = v
            self.haveVerdict = true
            self.apply()
            self.announce()
        }
    }

    func apply() {
        let ids = Array(running)
        let roots = runningPIDs(ids)
        if shouldFreeze && !roots.isEmpty {
            // Повторяем каждый тик: так на паузу встают и новые процессы (новый терминал, перезапуск).
            _ = signalTree(roots, SIGSTOP)
            if !frozen {
                frozen = true
                if pendingAnnounce.isEmpty { island.show(.paused, "\(names(ids)) на паузе", verdict.text, for: 4) }
            }
        } else if frozen {
            resumeAll(roots)
            frozen = false
            if !roots.isEmpty {
                if !enabled { island.show(.off, "Защита отключена", "\(names(ids)) работает без проверки VPN") }
                else if bypassing { island.show(.bypass, "Пауза снята", "5 минут без VPN") }
                else { island.show(.active, "Защита активна", "VPN вернулся · \(verdict.ip)") }
            }
        }
        refresh()
    }

    func timeString(_ d: Date) -> String { DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short) }

    var statusText: String {
        if !enabled { return "Защита выключена" }
        if bypassing { return "Пауза защиты до \(timeString(bypassUntil))" }
        if frozen { return "На паузе · \(verdict.text)" }
        if !active { return apps.isEmpty ? "Добавьте приложения" : "Ждёт запуска приложений" }
        return verdict.text
    }

    func refresh() {
        // Значок строки меню — SF Symbols; «в порядке» и «выключено» монохромные, как системные.
        let sym: String, color: NSColor?
        if !enabled { sym = "shield.slash"; color = nil }
        else if bypassing { sym = "exclamationmark.shield.fill"; color = .systemOrange }
        else if frozen { sym = "xmark.shield.fill"; color = .systemRed }
        else if verdict.ok || !active { sym = "checkmark.shield.fill"; color = nil }
        else { sym = "shield.lefthalf.filled"; color = .systemYellow }
        var cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        if let color { cfg = cfg.applying(.init(paletteColors: [color])) }
        let img = NSImage(systemSymbolName: sym, accessibilityDescription: "VPN Guard")?.withSymbolConfiguration(cfg)
        img?.isTemplate = color == nil
        item?.button?.image = img
        statusLine.title = statusText
        toggleItem.state = enabled ? .on : .off
        bypassItem.isHidden = !(enabled && (frozen || bypassing))
        bypassItem.title = bypassing ? "Вернуть защиту сейчас" : "Снять паузу на 5 минут (без VPN)"
    }

    @objc func toggleMenu() { setEnabled(!enabled) }

    @objc func bypass() {
        if bypassing { bypassUntil = .distantPast } else {
            let a = NSAlert()
            a.messageText = "Снять паузу без VPN?"
            a.informativeText = "На 5 минут защищённые приложения будут работать с вашего настоящего IP. Используйте, чтобы сохранить работу. Потом защита включится сама."
            a.addButton(withTitle: "Снять на 5 минут"); a.addButton(withTitle: "Отмена")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
            bypassUntil = Date().addingTimeInterval(300)
        }
        apply()
    }

    @objc func quit() {
        resumeAll(runningPIDs(bundleIDs))
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ n: Notification) { resumeAll(runningPIDs(bundleIDs)) }
}

// MARK: - Точка входа

let args = CommandLine.arguments
if args.count >= 2 && args[1] == "--check" {
    // Разовая проверка без интерфейса.
    checkVPN(allowed: Set(UserDefaults.standard.stringArray(forKey: "allowedIPs") ?? [])) { v in
        print("route=\(routeInterface()) ok=\(v.ok) \(v.text)"); exit(v.ok ? 0 : 1)
    }
    RunLoop.main.run()
} else if args.count >= 2 && args[1] == "--showcase" {
    // Окно с примерными данными — для скриншотов. Ничего не ставит на паузу и не ходит в сеть.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let g = Guard()
    g.showcase()
    app.run()
} else if args.count >= 2 && args[1] == "--demo" {
    // Показ всех состояний окна в чёлке, без пауз процессов.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let island = Island()
    let steps: [(Double, IslandStyle, String, String)] = [
        (0.3, .active, "Защита активна", "Visual Studio Code и ещё 1 · VPN в порядке"),
        (4.5, .paused, "Google Chrome на паузе", "VPN-туннель не активен"),
        (8.7, .closed, "Защита снята", "Telegram закрыт"),
    ]
    for (t, st, a, b) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { island.show(st, a, b, for: st == .closed ? 2.4 : 3.2) } }
    DispatchQueue.main.asyncAfter(deadline: .now() + 13) { exit(0) }
    app.run()
} else {
    let app = NSApplication.shared
    let delegate = Guard()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
