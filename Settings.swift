// Окно VPN Guard: какие приложения защищать и какие IP считать «своим» VPN.

import Cocoa
import SwiftUI

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: Guard
    private var window: NSWindow?

    init(model: Guard) { self.model = model }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.title = "VPN Guard"
            w.delegate = self
            let hc = NSHostingController(rootView: SettingsView(m: model))
            hc.sizingOptions = [.preferredContentSize]   // высота окна следует за содержимым
            w.contentViewController = hc
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) { model.settingsClosed() }
}

// MARK: - Вид

struct SettingsView: View {
    @ObservedObject var m: Guard
    @State private var newIP = ""
    @State private var shieldRun = 0

    private var headerStyle: IslandStyle {
        if !m.enabled { return .off }
        if m.bypassing { return .bypass }
        if m.frozen || (m.active && !m.verdict.ok) { return .paused }
        return .active
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            appsCard
            ipCard
            footer
        }
        .padding(.horizontal, 22)
        .padding(.top, 34)
        .padding(.bottom, 20)
        .frame(width: 460)
        .background(VisualEffect().ignoresSafeArea())
    }

    // Шапка: щит, статус, главный переключатель.
    private var header: some View {
        HStack(spacing: 14) {
            ShieldMark(style: headerStyle).id("\(headerStyle)-\(shieldRun)")
                .onTapGesture { shieldRun += 1 }
            VStack(alignment: .leading, spacing: 2) {
                Text("VPN Guard").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(m.statusText).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { m.enabled }, set: { m.setEnabled($0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.large)
                .help("Защита включена")
        }
    }

    private var appsCard: some View {
        Card(title: "Приложения под защитой", trailing: "\(m.apps.count) / \(maxApps)") {
            if m.apps.isEmpty {
                Text("Добавьте приложения, которые должны работать только через VPN. Если VPN пропадёт, они встанут на паузу — окна замрут, ничего не уйдёт в сеть, а когда VPN вернётся, работа продолжится с того же места.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            }
            if m.apps.count > 6 {
                ScrollView { VStack(spacing: 0) { rows } }.frame(height: 6 * 44)
            } else {
                rows
            }
            Button { m.addApps() } label: {
                Label("Добавить приложение", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(m.apps.count >= maxApps)
            .padding(.top, 4)
        }
    }

    private var rows: some View {
        ForEach(m.apps) { app in AppRow(app: app, m: m) }
    }

    private var ipCard: some View {
        Card(title: "IP вашего VPN", trailing: m.allowed.isEmpty ? "любой" : nil) {
            Text(m.allowed.isEmpty
                 ? "Сейчас проверяется только, что включён VPN-туннель. Добавьте IP своего VPN-сервера — тогда приложения будут работать только через него, а утечки и чужие сервера тоже поставят их на паузу."
                 : "Приложения работают, только если внешний IP — один из этих.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !m.allowed.isEmpty {
                Flow(spacing: 6) {
                    ForEach(m.allowed, id: \.self) { ip in
                        HStack(spacing: 4) {
                            Text(ip).font(.system(size: 12, weight: .medium, design: .monospaced))
                            Button { m.removeIP(ip) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Capsule().fill(.quaternary))
                    }
                }
            }
            HStack {
                TextField("IP вашего VPN-сервера", text: $newIP)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { m.addIP(newIP); newIP = "" }
                Button("Добавить") { m.addIP(newIP); newIP = "" }
                    .disabled(newIP.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if m.verdict.tunnel, !m.verdict.ip.isEmpty, !m.allowed.contains(m.verdict.ip) {
                Button { m.addIP(m.verdict.ip) } label: {
                    Label("Добавить текущий IP \(m.verdict.ip)", systemImage: "location.fill")
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Запускать при входе в систему", isOn: Binding(get: { m.launchAtLogin }, set: { m.launchAtLogin = $0 }))
                .font(.system(size: 12))
            if let e = m.loginError { Text(e).font(.system(size: 11)).foregroundStyle(.orange) }
            Text("VPN Guard не меняет сеть, DNS и файрвол — он только ставит выбранные приложения на паузу, пока VPN не подтверждён.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppRow: View {
    let app: ProtectedApp
    @ObservedObject var m: Guard
    @State private var hover = false

    var body: some View {
        let running = m.running.contains(app.bundleID)
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.system(size: 13, weight: .semibold))
                Text(!running ? "не запущено" : (m.frozen ? "на паузе" : "работает"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if running {
                Circle().fill(m.frozen ? Color.red : Color.green).frame(width: 7, height: 7)
                    .shadow(color: m.frozen ? .red : .green, radius: 4)
            }
            Button { withAnimation(.snappy) { m.remove(app) } } label: {
                Image(systemName: "minus.circle.fill").font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hover ? Color.red : Color.secondary.opacity(0.5))
            .help("Убрать из защиты")
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(hover ? Color.primary.opacity(0.06) : .clear))
        .onHover { hover = $0 }
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }
}

struct Card<Content: View>: View {
    let title: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// Простая раскладка «в строку с переносом» для IP-адресов.
struct Flow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > w, x > 0 { x = 0; y += line + spacing; line = 0 }
            x += sz.width + spacing; line = max(line, sz.height)
        }
        return CGSize(width: w, height: y + line)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, line: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > b.maxX, x > b.minX { x = b.minX; y += line + spacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; line = max(line, sz.height)
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
