import SwiftUI

/// v13 UI：全 App 胶囊与按钮统一透明玻璃质感。
/// 半透明毛玻璃底（ultraThinMaterial，iOS 15+，不用 iOS 26 的 Liquid Glass API）
/// + 细描边 + 轻阴影；文字/图标保持高对比：
/// - 普通按钮：primary 文字压毛玻璃，浅色背景上可读；
/// - 主按钮（prominent）：橙色半透明叠毛玻璃，白字；
/// - 压在实时取景画面上的胶囊（HUD/REC/原图）：深色半透明叠毛玻璃，白字，不糊成一团；
/// - 按下缩 0.97 + 变淡，禁用降到 45% 不透明度，反馈可辨识。
struct GlassButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(prominent ? Color.orange.opacity(0.72) : Color.clear, in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().stroke(
                    prominent ? Color.white.opacity(0.55) : Color.primary.opacity(0.22),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(0.10), radius: 4, y: 2)
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    /// 透明玻璃按钮（替代 bordered / borderedProminent）
    func glassButton(prominent: Bool = false) -> some View {
        buttonStyle(GlassButtonStyle(prominent: prominent))
    }

    /// 透明玻璃胶囊底（参数菜单、分类、徽标等非按钮胶囊）。
    /// tint：彩色半透明叠层（如选中态橙、REC 红）；dark：压在取景画面上的深色版。
    func glassCapsule(tint: Color? = nil, dark: Bool = false) -> some View {
        background(tint?.opacity(0.72) ?? (dark ? Color.black.opacity(0.42) : Color.clear), in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().stroke(
                    dark || tint != nil ? Color.white.opacity(0.45) : Color.primary.opacity(0.20),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    }

    /// 透明玻璃圆形底（快门/录像/刷新等圆形按钮）
    func glassCircle(tint: Color? = nil) -> some View {
        background(tint?.opacity(0.55) ?? Color.clear, in: Circle())
            .background(.ultraThinMaterial, in: Circle())
            .overlay {
                Circle().stroke(Color.primary.opacity(0.22), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }
}
