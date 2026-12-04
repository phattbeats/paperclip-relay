import SwiftUI

/// Relay's visual language has two honest renderings:
///
/// - iOS 26+ uses the system's Liquid Glass. It is deliberately applied to
///   custom control surfaces only; navigation bars, toolbars and tab bars
///   already receive the correct system treatment and should not be wrapped
///   in a fake glass card.
/// - iOS 16–25 keeps the same hierarchy, spacing and contrast with a
///   material surface. The floor stays at iOS 16 for the installed phone.
///
/// The compiler guard matters as much as the availability check. CI's legacy
/// lane uses Xcode 16 / iOS 18 SDK to prove the fallback, and that compiler
/// cannot parse iOS 26-only SwiftUI symbols even inside `#available`.
struct RelayDesign {
    static let cardRadius: CGFloat = 20
    static let compactRadius: CGFloat = 14
    static let cardPadding: CGFloat = 14

    /// The board's warm orange is the app's only primary action colour.
    /// Everything else is semantic status colour or neutral hierarchy, so
    /// the eye can find the next action without competing accents.
    static let accent = Color(red: 0.878, green: 0.478, blue: 0.122)
    static let accentSoft = accent.opacity(0.14)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let hairline = Color.primary.opacity(0.07)

    static let background = LinearGradient(
        colors: [
            Color(uiColor: .systemGroupedBackground),
            Color(uiColor: .systemGroupedBackground).opacity(0.92),
            accent.opacity(0.10)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension View {
    /// A custom floating control surface which becomes Liquid Glass on iOS
    /// 26. Use this for banners, decision cards and compact summaries — not
    /// for every list row, where the system list material is clearer.
    func relayGlassCard(radius: CGFloat = RelayDesign.cardRadius) -> some View {
        modifier(RelayGlassCardModifier(radius: radius))
    }

    /// Consistent page background for the modern grouped-card hierarchy.
    func relayPageBackground() -> some View {
        background(RelayDesign.background.ignoresSafeArea())
    }

    /// A list row rendered as a quiet card. This keeps native List behavior
    /// (diffing, refresh, swipe gestures and accessibility) while avoiding a
    /// wall of separators on the dense board surfaces.
    func relayListCard() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RelayDesign.card, in: RoundedRectangle(cornerRadius: RelayDesign.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: RelayDesign.cardRadius, style: .continuous)
                    .strokeBorder(RelayDesign.hairline, lineWidth: 1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }
}

private struct RelayGlassCardModifier: ViewModifier {
    let radius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
    }
}
