import MetroCore
import SwiftUI

public extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}
public extension RailLine { var color: Color { Color(hex: hex) } }

public struct Theme: Sendable {
    public let id: ThemeID
    public let background: Color, panel: Color, primary: Color, secondary: Color, accent: Color, warning: Color
    public let water: Color
    public var isLED: Bool { id == .board }

    public static func of(_ id: ThemeID) -> Theme {
        switch id {
        case .board: Theme(id: id, background: Color(hex: 0x070605), panel: Color(hex: 0x100D09), primary: Color(hex: 0xFFB000),
                           secondary: Color(hex: 0xB98427), accent: Color(hex: 0xFFB000), warning: Color(hex: 0xFF6A3D), water: Color(hex: 0x100E0B))
        case .map: Theme(id: id, background: Color(hex: 0x0B1118), panel: Color(hex: 0x111A24), primary: Color(hex: 0xF2F6FA),
                         secondary: Color(hex: 0x93A4B5), accent: Color(hex: 0x5CC8FF), warning: Color(hex: 0xFFB454), water: Color(hex: 0x0E1B29))
        case .minimal: Theme(id: id, background: Color(hex: 0x0C0C0D), panel: Color(hex: 0x151516), primary: Color(hex: 0xF5F5F4),
                             secondary: Color(hex: 0x9A9A98), accent: Color(hex: 0xF5F5F4), warning: Color(hex: 0xF5F5F4), water: Color(hex: 0x111113))
        }
    }
}

public extension Font {
    static func transit(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// 5x7 dot-matrix glyphs, one byte per column, least significant bit at the top.
enum DotFont {
    static let glyphs: [Character: [UInt8]] = {
        let rows = """
        0 3E5149453E|1 00427F4000|2 7249494946|3 2141494D33|4 1814127F10|5 2745454539|6 3C4A494931|7 4121110907|8 3649494936|9 464949291E
        A 7C1211127C|B 7F49494936|C 3E41414122|D 7F4141413E|E 7F49494941|F 7F09090901|G 3E41415173|H 7F0808087F|I 00417F4100|J 2040413F01
        K 7F08142241|L 7F40404040|M 7F021C027F|N 7F0408107F|O 3E4141413E|P 7F09090906|Q 3E4151215E|R 7F09192946|S 2649494932|T 03017F0103
        U 3F4040403F|V 1F2040201F|W 3F4038403F|X 6314081463|Y 0304780403|Z 6159494D43
        - 0808080808|. 0000606000|, 0080703000|/ 2010080402|: 0000140000|& 3649562050|' 0008070300|( 001C224100|) 0041221C00|! 00005F0000
        ? 0201590906|+ 08083E0808|% 2313086462|# 147F147F14
        """
        var out: [Character: [UInt8]] = [" ": [0, 0, 0, 0, 0]]
        for item in rows.split(whereSeparator: { $0 == "|" || $0 == "\n" }) {
            let hex = Array(item.dropFirst(2))
            out[item.first!] = stride(from: 0, to: 10, by: 2).map { UInt8(String(hex[$0...$0 + 1]), radix: 16)! }
        }
        return out
    }()
}

/// Amber LED lettering drawn as dots, with unlit dots faintly visible.
public struct DotText: View {
    let text: String, height: CGFloat, color: Color, columns: Int?
    /// `columns` clips to a fixed number of characters so boards stay aligned.
    public init(_ text: String, height: CGFloat, color: Color, columns: Int? = nil) {
        let folded = text.folding(options: .diacriticInsensitive, locale: nil).uppercased().replacingOccurrences(of: "’", with: "'")
        self.text = columns.map { String(folded.prefix($0)) } ?? folded
        self.height = height; self.color = color; self.columns = columns
    }
    public static func width(characters: Int, height: CGFloat) -> CGFloat { CGFloat(characters * 6 - 1) * height / 7 }

    public var body: some View {
        let count = columns ?? text.count
        Canvas(rendersAsynchronously: false) { ctx, size in
            let pitch = size.height / 7, d = pitch * 0.8, inset = (pitch - d) / 2
            var lit = Path(), dim = Path()
            let chars = Array(text)
            for i in 0..<count {
                let g = i < chars.count ? DotFont.glyphs[chars[i]] ?? DotFont.glyphs["?"]! : DotFont.glyphs[" "]!
                for x in 0..<5 {
                    for y in 0..<7 {
                        let r = CGRect(x: CGFloat(i * 6 + x) * pitch + inset, y: CGFloat(y) * pitch + inset, width: d, height: d)
                        if g[x] >> UInt8(y) & 1 == 1 { lit.addEllipse(in: r) } else { dim.addEllipse(in: r) }
                    }
                }
            }
            if pitch > 1.6 { ctx.fill(dim, with: .color(color.opacity(0.07))) }
            ctx.fill(lit, with: .color(color))
        }
        .frame(width: max(1, Self.width(characters: count, height: height)), height: height)
        .accessibilityElement()
        .accessibilityLabel(text.capitalized)
    }
}

/// Theme-aware text: dots on the Departure Board, monospaced type elsewhere.
public struct BoardText: View {
    let text: String, size: CGFloat, theme: Theme, color: Color?, columns: Int?
    public init(_ text: String, size: CGFloat, theme: Theme, color: Color? = nil, columns: Int? = nil) {
        self.text = text; self.size = size; self.theme = theme; self.color = color; self.columns = columns
    }
    public var body: some View {
        if theme.isLED {
            DotText(text, height: size * 0.78, color: color ?? theme.primary, columns: columns)
        } else {
            Text(text).font(.transit(size)).foregroundStyle(color ?? theme.primary).lineLimit(1).truncationMode(.tail)
                .contentTransition(.numericText())
        }
    }
}

public struct LineBadge: View {
    let line: String, kind: TransitKind, size: CGFloat, theme: Theme
    public init(line: String, kind: TransitKind, size: CGFloat, theme: Theme) { self.line = line; self.kind = kind; self.size = size; self.theme = theme }
    public init(_ d: Departure, size: CGFloat, theme: Theme) { self.init(line: d.line, kind: d.kind, size: size, theme: theme) }
    public var body: some View {
        if let rail = RailLine(rawValue: line), kind == .rail {
            if theme.id == .minimal {
                HStack(spacing: size * 0.35) {
                    RoundedRectangle(cornerRadius: 1).fill(rail.color).frame(width: size * 0.22, height: size)
                    Text(line).font(.transit(size * 0.72)).foregroundStyle(theme.secondary)
                }.accessibilityLabel("\(rail.name) Line")
            } else {
                Text(line).font(.transit(size * 0.62, .bold)).foregroundStyle(.black)
                    .frame(width: size * 1.45, height: size)
                    .background(rail.color, in: RoundedRectangle(cornerRadius: size * 0.22))
                    .accessibilityLabel("\(rail.name) Line")
            }
        } else {
            Text(line).font(.transit(size * 0.6, .semibold)).foregroundStyle(theme.primary).fixedSize()
                .padding(.horizontal, size * 0.18).frame(minWidth: size * 1.45, minHeight: size)
                .overlay(RoundedRectangle(cornerRadius: size * 0.22).stroke(theme.secondary.opacity(0.7), lineWidth: 1))
                .accessibilityLabel("Bus \(line)")
        }
    }
}
