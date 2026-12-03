//
//  ThemeThumbnailView.swift
//  AppLocker
//
//  Created by Doe Phương on 4/10/26.
//

import SwiftUI

struct ThemeThumbnailView: View {
    let mode: ThemeMode
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            thumbnailCard
                .frame(width: 68, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isSelected ? Color(nsColor: .controlAccentColor) : Color.clear, lineWidth: 2.5)
                        .padding(-3)
                )
                .shadow(color: .black.opacity(isSelected ? 0.25 : 0.1), radius: 2, y: 1)

            Text(mode.displayName)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var thumbnailCard: some View {
        switch mode {
        case .light:
            thumbnailScene(isDark: false)
        case .dark:
            thumbnailScene(isDark: true)
        case .system:
            ZStack {
                thumbnailScene(isDark: false)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: 34)
                    }
                thumbnailScene(isDark: true)
                    .mask(alignment: .trailing) {
                        Rectangle().frame(width: 34)
                    }
            }
        }
    }

    private func thumbnailScene(isDark: Bool) -> some View {
        ZStack(alignment: .top) {
            wallpaper(isDark: isDark)

            miniMenuBar(isDark: isDark)

            miniPill(isDark: isDark)
                .padding(.top, 9)

            VStack {
                Spacer()
                miniWindow(isDark: isDark)
            }
        }
    }

    private func wallpaper(isDark: Bool) -> some View {
        let baseColors = isDark
            ? [Color(red: 0.10, green: 0.18, blue: 0.48), Color(red: 0.04, green: 0.08, blue: 0.22)]
            : [Color(red: 0.42, green: 0.70, blue: 0.98), Color(red: 0.16, green: 0.44, blue: 0.90)]
        let waveColors = isDark
            ? [Color.blue.opacity(0.35), Color.clear]
            : [Color.white.opacity(0.35), Color.blue.opacity(0.1)]

        return ZStack {
            LinearGradient(colors: baseColors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Path { path in
                path.move(to: CGPoint(x: 35, y: 0))
                path.addCurve(
                    to: CGPoint(x: 68, y: 28),
                    control1: CGPoint(x: 45, y: 12),
                    control2: CGPoint(x: 56, y: 18)
                )
                path.addLine(to: CGPoint(x: 68, y: 0))
                path.closeSubpath()
            }
            .fill(LinearGradient(colors: waveColors, startPoint: .top, endPoint: .bottom))
        }
    }

    private func miniMenuBar(isDark: Bool) -> some View {
        HStack {
            Image(systemName: "apple.logo")
                .font(.system(size: 4))
                .foregroundStyle(isDark ? .white.opacity(0.8) : .black.opacity(0.6))
                .padding(.leading, 3)
            Spacer()
        }
        .frame(height: 6)
        .background(isDark ? Color.black.opacity(0.4) : Color.white.opacity(0.5))
    }

    private func miniPill(isDark: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(isDark ? Color(red: 0.10, green: 0.20, blue: 0.60) : Color(red: 0.62, green: 0.78, blue: 0.98))
            .frame(width: 52, height: 9)
            .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
    }

    private func miniWindow(isDark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isDark ? Color(red: 0.12, green: 0.12, blue: 0.14) : Color.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)

            HStack(spacing: 3) {
                Circle().fill(Color(red: 1.0, green: 0.38, blue: 0.35)).frame(width: 4, height: 4)
                Circle().fill(Color(red: 1.0, green: 0.75, blue: 0.18)).frame(width: 4, height: 4)
                Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.26)).frame(width: 4, height: 4)
            }
            .padding(.leading, 7)
            .padding(.top, 4.5)
        }
        .frame(width: 54, height: 22)
    }
}
