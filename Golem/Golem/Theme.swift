import SwiftUI

enum Theme {
    static let ink = Color(red: 0.04, green: 0.03, blue: 0.04)
    static let bone = Color(red: 0.93, green: 0.90, blue: 0.86)
    static let ash = Color(red: 0.62, green: 0.58, blue: 0.56)
    static let blood = Color(red: 0.72, green: 0.09, blue: 0.13)
    static let ember = Color(red: 0.95, green: 0.36, blue: 0.20)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct GolemButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.mono(11, .semibold))
                .foregroundColor(Theme.bone)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.55))
                .overlay(Rectangle().stroke(Theme.blood.opacity(0.55), lineWidth: 1))
        }
    }
}
