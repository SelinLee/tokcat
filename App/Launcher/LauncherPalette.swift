import AppKit
import SwiftUI
import TokcatKit

extension LauncherPalette {
    var film: LauncherFilm? {
        switch self {
        case .original: return nil
        case .tokyo: return LauncherFilm("东京午夜", 0xF4E6D2, 0xE59654, 0x1F6E6A, 0x0A1114)
        case .california: return LauncherFilm("加州薄雾", 0xFCE3C4, 0xE08266, 0x6A587B, 0x181722)
        case .hongKong: return LauncherFilm("香港 1962", 0xF7DFC2, 0xB23532, 0x265952, 0x120A0A)
        case .paris: return LauncherFilm("巴黎黎明", 0xF8F2EC, 0xD6A4A8, 0x5E758E, 0x171C24)
        case .arrakis: return LauncherFilm("沙丘鎏金", 0xFAF0DC, 0xE2AF6F, 0x9E5B34, 0x1A130F)
        case .seoul: return LauncherFilm("首尔余晖", 0xF2EDF6, 0xD47B9E, 0x3A589C, 0x0C1020)
        case .nordic: return LauncherFilm("北欧寒冬", 0xEFF4F6, 0x9CB8C6, 0x335B5E, 0x0D171C)
        case .rome: return LauncherFilm("罗马午后", 0xFAF1E1, 0xD97B54, 0x5E6B47, 0x1C1612)
        case .ocean: return LauncherFilm("深海独白", 0xEAF3F5, 0x78B0BE, 0x244A73, 0x07111F)
        case .silver: return LauncherFilm("银盐黑白", 0xF4F3EE, 0xBAB8B1, 0x545558, 0x0D0E10)
        }
    }
}

struct LauncherFilm: Equatable {
    let name: String
    let light, left, right, ink: NSColor

    init(_ name: String, _ light: Int, _ left: Int, _ right: Int, _ ink: Int) {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        self.name = name
        self.light = rgb(light)
        self.left = rgb(left)
        self.right = rgb(right)
        self.ink = rgb(ink)
    }

    // Composite once so overlapping stops never build up an opaque surface.
    var tint: some View {
        gradient.compositingGroup().opacity(0.22).allowsHitTesting(false)
    }

    var gradient: some View {
        let base = Color(nsColor: ink)
        return LinearGradient(stops: [
            .init(color: Color(nsColor: left), location: 0.10),
            .init(color: Color(nsColor: right), location: 0.81)
        ], startPoint: .leading, endPoint: .trailing)
        .overlay(LinearGradient(stops: [
            .init(color: Color(nsColor: light), location: 0),
            .init(color: .clear, location: 0.38),
            .init(color: base.opacity(0.92), location: 0.95),
            .init(color: base, location: 1)
        ], startPoint: .top, endPoint: .bottom))
    }
}

struct LauncherPalettePicker: View {
    @Binding var selection: LauncherPalette
    let radial: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(radial ? "轮盘配色" : "列表配色")
                Spacer()
                Button("恢复原配色") { selection = .original }
                    .controlSize(.small)
                    .disabled(selection == .original)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(LauncherPalette.allCases, id: \.self) { palette in
                    if let film = palette.film {
                        Button { selection = palette } label: {
                            film.gradient
                                .frame(height: 52)
                                .overlay(alignment: .bottom) {
                                    Text(film.name).font(.caption.weight(.medium)).foregroundStyle(.white)
                                        .lineLimit(1).minimumScaleFactor(0.8).padding(.bottom, 5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(alignment: .topTrailing) {
                                    if selection == palette {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.white, .black.opacity(0.8)).padding(4)
                                    }
                                }
                                .overlay(RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(selection == palette ? Color.accentColor : .primary.opacity(0.12),
                                                  lineWidth: selection == palette ? 2 : 1))
                                .contentShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(film.name)
                        .accessibilityAddTraits(selection == palette ? .isSelected : [])
                    }
                }
            }
        }
    }
}
