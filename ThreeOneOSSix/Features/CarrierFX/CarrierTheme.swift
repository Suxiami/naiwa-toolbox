//
//  CarrierTheme.swift
//
//  CarrierSwitch's Theme.swift is not vendored. The cs* colour names the
//  ported views use are mapped onto 3106's AppTheme / system colours so
//  CarrierFX follows the host app's appearance, and the generic upstream
//  view names (Card, AppBackground, SectionHeading, StatusDot) are
//  prefixed to avoid colliding with 3106 types.
//

import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: alpha
        )
    }

    static let csBackground = AppTheme.pageBackground
    static let csCard = Color(uiColor: .secondarySystemGroupedBackground)
    static let csCardStroke = Color.primary.opacity(0.08)
    static let csMuted = Color.secondary
    static let csAccent = AppTheme.accent
    static let csTeal = Color.teal
    static let csOrange = Color.orange
    static let csGreen = Color.green
    static let csPurple = Color.purple
}

struct CarrierBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            Color.csBackground.ignoresSafeArea()
            Circle()
                .fill(Color.csAccent.opacity(colorScheme == .dark ? 0.16 : 0.11))
                .frame(width: 390, height: 390)
                .blur(radius: 72)
                .offset(x: 155, y: -210)
            Circle()
                .fill(Color.csTeal.opacity(colorScheme == .dark ? 0.10 : 0.08))
                .frame(width: 300, height: 300)
                .blur(radius: 68)
                .offset(x: -190, y: 40)
        }
        .ignoresSafeArea()
    }
}

struct CarrierCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.contentCardCornerRadius, style: .continuous)
                    .fill(Color.csCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.contentCardCornerRadius, style: .continuous)
                    .strokeBorder(Color.csCardStroke, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0 : 0.045),
                    radius: 18, x: 0, y: 8)
    }
}

struct CarrierSectionHeading: View {
    let title: String
    let subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundColor(Color.csMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CarrierStatusDot: View {
    let color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .overlay(Circle().stroke(color.opacity(0.25), lineWidth: 4).padding(-3))
    }
}

extension View {
    func csPressable() -> some View {
        buttonStyle(CSPlainButtonStyle())
    }
}

struct CSPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
