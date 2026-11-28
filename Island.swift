// Окно «как Dynamic Island»: выезжает из выреза (чёлки) экрана и прячется обратно.
// Анимация — пружина в духе Dynamic Island (форма чёлки растягивается из выреза)
// плюс собственная анимация щита: сборка при появлении, рассыпание в радужную пыльцу при закрытии приложения. Окно не перехватывает клики и не берёт фокус.

import Cocoa
import SwiftUI

enum IslandStyle {
    case active, paused, off, bypass, closed

    var colors: [Color] {
        switch self {
        case .active, .closed: return [Color(red: 0.20, green: 0.95, blue: 0.55), Color(red: 0.05, green: 0.70, blue: 0.95)]
        case .paused: return [Color(red: 1.00, green: 0.38, blue: 0.35), Color(red: 1.00, green: 0.18, blue: 0.45)]
        case .off: return [Color(white: 0.85), Color(white: 0.55)]
        case .bypass: return [Color(red: 1.00, green: 0.78, blue: 0.25), Color(red: 1.00, green: 0.50, blue: 0.15)]
        }
    }
}

final class IslandModel: ObservableObject {
    @Published var expanded = false
    @Published var style: IslandStyle = .active
    @Published var title = ""
    @Published var subtitle = ""
    @Published var run = 0
    var notch = CGSize(width: 190, height: 32)
}

/// Силуэт чёлки: вогнутые «ушки» сверху, скруглённый низ.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = bottomRadius
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Щит, нарисованный вручную (чтобы анимировать контур, заливку и знак по отдельности)

private func pt(_ r: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height)
}

/// Контур щита. `half`: nil — весь щит, иначе одна сторона от верха к низу
/// (две стороны прорисовываются одновременно, сходясь к острию).
struct ShieldShape: Shape {
    var half: Bool? = nil   // true — правая, false — левая
    func path(in r: CGRect) -> Path {
        func side(_ p: inout Path, _ s: CGFloat) {   // s = 1 правая, -1 левая
            let x = { (v: CGFloat) in 0.5 + s * (v - 0.5) }
            p.addCurve(to: pt(r, x(0.94), 0.17), control1: pt(r, x(0.65), 0.12), control2: pt(r, x(0.82), 0.16))
            p.addLine(to: pt(r, x(0.94), 0.46))
            p.addCurve(to: pt(r, 0.5, 0.98), control1: pt(r, x(0.94), 0.75), control2: pt(r, x(0.72), 0.90))
        }
        var p = Path()
        p.move(to: pt(r, 0.5, 0.03))
        if let half { side(&p, half ? 1 : -1); return p }
        side(&p, 1)
        // левая сторона снизу вверх
        p.addCurve(to: pt(r, 0.06, 0.46), control1: pt(r, 0.28, 0.90), control2: pt(r, 0.06, 0.75))
        p.addLine(to: pt(r, 0.06, 0.17))
        p.addCurve(to: pt(r, 0.5, 0.03), control1: pt(r, 0.18, 0.16), control2: pt(r, 0.35, 0.12))
        p.closeSubpath()
        return p
    }
}

/// Знак внутри щита — линии, чтобы его можно было «дописать» через trim.
struct GlyphShape: Shape {
    let style: IslandStyle
    func path(in r: CGRect) -> Path {
        var p = Path()
        switch style {
        case .active, .closed:
            p.move(to: pt(r, 0.31, 0.52)); p.addLine(to: pt(r, 0.45, 0.66)); p.addLine(to: pt(r, 0.71, 0.37))
        case .paused:
            p.move(to: pt(r, 0.35, 0.35)); p.addLine(to: pt(r, 0.65, 0.65))
            p.move(to: pt(r, 0.65, 0.35)); p.addLine(to: pt(r, 0.35, 0.65))
        case .bypass:
            p.move(to: pt(r, 0.5, 0.27)); p.addLine(to: pt(r, 0.5, 0.56))
            p.move(to: pt(r, 0.5, 0.72)); p.addLine(to: pt(r, 0.5, 0.721))
        case .off:
            p.move(to: pt(r, 0.30, 0.30)); p.addLine(to: pt(r, 0.70, 0.72))
        }
        return p
    }
}

/// Анимированный щит: «собирается» при появлении. Для `.closed` — рассыпается в пыльцу (`ShieldDissolve`).
struct ShieldMark: View {
    let style: IslandStyle

    var body: some View {
        if style == .closed { ShieldDissolve() } else { ShieldAssemble(style: style) }
    }
}

struct ShieldAssemble: View {
    let style: IslandStyle

    @State private var outline: CGFloat = 0     // прорисовка контура
    @State private var fill: CGFloat = 0        // заливка снизу вверх
    @State private var glyph: CGFloat = 0       // прорисовка знака
    @State private var scale: CGFloat = 0.5
    @State private var gather = false           // искры слетелись
    @State private var sparkO: Double = 0
    @State private var glint: CGFloat = -1.2    // блик по поверхности
    @State private var ringS: CGFloat = 0.8      // одна волна в момент «защёлкивания»
    @State private var ringO: Double = 0
    @State private var glow = false

    private let size = CGSize(width: 30, height: 34)

    var body: some View {
        let grad = LinearGradient(colors: style.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            sparks
            Circle().stroke(style.colors[0].opacity(0.8), lineWidth: 1.5)
                .frame(width: 40, height: 40)
                .scaleEffect(ringS)
                .opacity(ringO)
            whole(grad)
        }
        .scaleEffect(scale)
        .frame(width: 50, height: 50)
        .onAppear(perform: assemble)
    }

    /// Искры слетаются к центру.
    private var sparks: some View {
        let d: CGFloat = gather ? 3 : 30
        return ForEach(0..<8, id: \.self) { (i: Int) in
            let a = Double(i) / 8 * 2 * Double.pi + 0.3
            let dot: CGFloat = i % 2 == 0 ? 3.5 : 2.5
            Circle().fill(style.colors[i % 2])
                .frame(width: dot, height: dot)
                .offset(x: CGFloat(cos(a)) * d, y: CGFloat(sin(a)) * d)
                .opacity(sparkO)
        }
    }

    /// Целый щит: контур + заливка + знак + блик.
    private func whole(_ grad: LinearGradient) -> some View {
        ZStack {
            ShieldShape().fill(grad)
                .mask(alignment: .bottom) { Rectangle().frame(height: size.height * fill) }
            ShieldShape(half: true).trim(from: 0, to: outline)
                .stroke(grad, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            ShieldShape(half: false).trim(from: 0, to: outline)
                .stroke(grad, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            GlyphShape(style: style).trim(from: 0, to: glyph)
                .stroke(Color.black.opacity(0.85), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
            ZStack {
                LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 12, height: size.height * 1.4)
                    .rotationEffect(.degrees(20))
                    .offset(x: glint * size.width)
            }
            .frame(width: size.width, height: size.height)
            .mask(ShieldShape())
            .blendMode(.plusLighter)
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: style.colors[0].opacity(glow ? 0.75 : 0.25), radius: glow ? 9 : 4)
    }

    private func at(_ t: Double, _ a: Animation, _ body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { withAnimation(a, body) }
    }

    /// Сборка: искры слетаются → контур прорисовывается → заливка → знак → «щелчок» и блик.
    private func assemble() {
        at(0.12, .easeIn(duration: 0.38)) { gather = true; sparkO = 0.9 }
        at(0.12, .spring(response: 0.55, dampingFraction: 0.7)) { scale = 1 }
        at(0.22, .easeInOut(duration: 0.5)) { outline = 1 }
        at(0.46, .easeOut(duration: 0.12)) { sparkO = 0 }
        at(0.55, .easeOut(duration: 0.32)) { fill = 1 }
        at(0.80, .spring(response: 0.32, dampingFraction: 0.65)) { glyph = 1 }
        at(0.88, .spring(response: 0.22, dampingFraction: 0.45)) { scale = 1.14 }
        at(1.00, .spring(response: 0.35, dampingFraction: 0.55)) { scale = 1 }
        at(0.92, .linear(duration: 0)) { ringO = 0.8 }
        at(0.93, .easeOut(duration: 0.7)) { ringS = 1.5; ringO = 0 }
        at(1.05, .easeInOut(duration: 0.65)) { glint = 1.2 }
        if style == .active {
            at(1.6, .easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { glow = true }
        }
    }
}

// MARK: - Рассыпание в радужную пыльцу

/// Одна пылинка: где родилась, куда летит, какого цвета.
struct Pollen {
    let p: CGPoint        // точка рождения относительно центра щита
    let v: CGVector       // начальная скорость, pt/с
    let hue: Double
    let r: CGFloat
    let birth: Double     // момент рождения, с от начала анимации
    let life: Double
    let phase: Double
}

/// Щит переливается радужным, затем фронт проходит сверху вниз и щит
/// распадается на светящиеся частицы, которые всплывают и закручиваются, как пыльца.
struct ShieldDissolve: View {
    static let size = CGSize(width: 30, height: 34)
    static let erase = 0.25       // начало стирания галочки
    static let start = 0.75       // начало рассыпания
    static let sweep = 0.55       // за сколько фронт проходит щит сверху вниз

    @State private var t0 = Date()
    @State private var dust = ShieldDissolve.make()

    static func make() -> [Pollen] {
        let r = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        let path = ShieldShape().path(in: r)
        var out: [Pollen] = []
        while out.count < 190 {
            let p = CGPoint(x: .random(in: r.minX...r.maxX), y: .random(in: r.minY...r.maxY))
            guard path.contains(p) else { continue }
            let ny = Double((p.y - r.minY) / r.height)               // 0 — верх, 1 — острие
            let ang = atan2(Double(p.y), Double(p.x)) + .random(in: -0.6...0.6)
            let speed = Double.random(in: 8...30)
            out.append(Pollen(
                p: p,
                v: CGVector(dx: cos(ang) * speed, dy: sin(ang) * speed * 0.5 - .random(in: 6...20)),
                hue: (0.52 + Double(p.x / size.width) * 0.55 + ny * 0.3 + .random(in: -0.04...0.04)).truncatingRemainder(dividingBy: 1),
                r: .random(in: 0.6...1.7),
                birth: start + ny * sweep + .random(in: 0...0.1),
                life: .random(in: 0.8...1.35),
                phase: .random(in: 0...(2 * .pi))))
        }
        return out
    }

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(t0)
            ZStack {
                shield(t)
                Canvas { gc, sz in draw(&gc, sz, t) }
                    .frame(width: 170, height: 120)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 50, height: 50)
    }

    private static func smooth(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }

    /// Сам щит: галочка стирается, поверхность становится радужной, фронт растворения идёт сверху вниз.
    private func shield(_ t: Double) -> some View {
        let s = Self.self
        let grad = LinearGradient(colors: IslandStyle.active.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        let iris = s.smooth((t - 0.45) / 0.3)
        let f = (t - s.start) / s.sweep
        let a = min(max(f * 1.15 - 0.15, 0), 1), b = min(max(f * 1.15, 0), 1)
        let pop = 1 + 0.07 * s.smooth((t - 0.55) / 0.2) - 0.07 * s.smooth((t - 0.75) / 0.3)
        return ZStack {
            ShieldShape().fill(grad)
            ShieldShape().fill(AngularGradient(colors: [.pink, .orange, .yellow, .mint, .cyan, .blue, .purple, .pink],
                                               center: .center, angle: .degrees(t * 160)))
                .opacity(iris * 0.7)
            GlyphShape(style: .closed).trim(from: 0, to: 1 - s.smooth((t - s.erase) / 0.3))
                .stroke(Color.black.opacity(0.85), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: s.size.width, height: s.size.height)
        .mask(LinearGradient(stops: [.init(color: .clear, location: a), .init(color: .black, location: b)],
                             startPoint: .top, endPoint: .bottom))
        .shadow(color: .white.opacity(0.35 * iris), radius: 6)
        .scaleEffect(pop)
    }

    private func draw(_ gc: inout GraphicsContext, _ sz: CGSize, _ t: Double) {
        let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
        var live: [(CGPoint, CGFloat, Double, Double)] = []   // позиция, радиус, прозрачность, оттенок
        for d in dust {
            let age = t - d.birth
            guard age >= 0, age < d.life else { continue }
            let k = age / d.life
            let drag = 1 - 0.4 * k
            // дрейф вверх + лёгкое закручивание, как у пыльцы в воздухе
            let x = d.p.x + d.v.dx * age * drag + sin(age * 4 + d.phase) * 3.5 * k
            let y = d.p.y + d.v.dy * age * drag - 9 * age * age + cos(age * 3 + d.phase) * 1.5 * k
            let flash = 1 + 1.2 * max(0, 1 - age / 0.12)              // вспышка при рождении
            let twinkle = 0.7 + 0.3 * sin(age * 16 + d.phase)
            let alpha = min(1, age / 0.06) * pow(1 - k, 1.4) * twinkle
            live.append((CGPoint(x: c.x + x, y: c.y + y), d.r * flash, alpha, (d.hue + age * 0.25).truncatingRemainder(dividingBy: 1)))
        }
        guard !live.isEmpty else { return }
        gc.blendMode = .plusLighter
        // мягкий ореол
        gc.drawLayer { l in
            l.addFilter(.blur(radius: 3))
            for (p, r, a, h) in live {
                let rr = r * 3
                l.fill(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)),
                       with: .color(Color(hue: h, saturation: 0.9, brightness: 1).opacity(a * 0.55)))
            }
        }
        // яркие ядра
        for (p, r, a, h) in live {
            gc.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                    with: .color(Color(hue: h, saturation: 0.35, brightness: 1).opacity(a)))
        }
    }
}

struct IslandView: View {
    @ObservedObject var m: IslandModel
    let openSize = CGSize(width: 400, height: 96)

    var body: some View {
        let w = m.expanded ? openSize.width : m.notch.width
        let h = m.expanded ? openSize.height : m.notch.height
        let grad = LinearGradient(colors: m.style.colors, startPoint: .topLeading, endPoint: .bottomTrailing)

        ZStack(alignment: .top) {
            NotchShape(topRadius: m.expanded ? 14 : 6, bottomRadius: m.expanded ? 30 : 10)
                .fill(Color.black)
                .frame(width: w, height: h)
                .shadow(color: .black.opacity(m.expanded ? 0.45 : 0), radius: 18, y: 8)

            if m.expanded {
                HStack(spacing: 14) {
                    ShieldMark(style: m.style).id(m.run)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.title)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(m.subtitle)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Circle().fill(grad).frame(width: 9, height: 9)
                        .shadow(color: m.style.colors[0], radius: 6)
                }
                .padding(.horizontal, 34)
                .padding(.top, max(m.notch.height - 6, 0))
                .frame(width: w, height: h)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.6, anchor: .top)).combined(with: .offset(y: -10)).animation(.spring(response: 0.45, dampingFraction: 0.75).delay(0.12)),
                    removal: .opacity.animation(.easeIn(duration: 0.12))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

final class Island {
    let model = IslandModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let canvas = CGSize(width: 520, height: 150)

    /// Экран с чёлкой (встроенный), иначе основной.
    private func screen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: IslandView(m: model))
        host.layer?.backgroundColor = .clear
        p.contentView = host
        return p
    }

    func show(_ style: IslandStyle, _ title: String, _ subtitle: String, for seconds: Double = 3.2, completion: (() -> Void)? = nil) {
        guard let s = screen() else { completion?(); return }
        let p = panel ?? makePanel(); panel = p

        // Размер выреза: ширина экрана минус области слева/справа от чёлки.
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
        } else {
            model.notch = CGSize(width: 180, height: 0)  // без чёлки — капля выезжает из-за верхнего края
        }
        p.setFrame(NSRect(x: s.frame.midX - canvas.width / 2, y: s.frame.maxY - canvas.height, width: canvas.width, height: canvas.height), display: true)
        p.orderFrontRegardless()

        hideWork?.cancel()
        let wasOpen = model.expanded
        model.style = style
        model.title = title
        model.subtitle = subtitle
        model.run += 1  // каждый показ — анимация щита заново
        if !wasOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.68)) { self.model.expanded = true }
            }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) { self.model.expanded = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if !self.model.expanded { self.panel?.orderOut(nil) }
                completion?()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
