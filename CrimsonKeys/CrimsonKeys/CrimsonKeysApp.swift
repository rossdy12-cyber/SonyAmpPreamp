import SwiftUI
import UIKit

@main
struct CrimsonKeysApp: App {
    var body: some Scene {
        WindowGroup {
            CrimsonKeysHomeView()
                .preferredColorScheme(.dark)
        }
    }
}

private struct CrimsonFeature: Identifiable {
    let icon: String
    let title: String
    let subtitle: String
    var id: String { title }
}

private enum CrimsonPalette {
    static let ink = Color(red: 0.035, green: 0.025, blue: 0.035)
    static let panel = Color(red: 0.075, green: 0.015, blue: 0.028)
    static let blood = Color(red: 0.70, green: 0.018, blue: 0.10)
    static let ruby = Color(red: 1.0, green: 0.055, blue: 0.19)
    static let rose = Color(red: 1.0, green: 0.20, blue: 0.34)
    static let bone = Color(red: 0.95, green: 0.88, blue: 0.83)
    static let muted = Color(red: 0.55, green: 0.43, blue: 0.43)
}

struct CrimsonKeysHomeView: View {
    @State private var typingTest = ""

    private let features = [
        CrimsonFeature(icon: "keyboard", title: "A full iPhone keyboard", subtitle: "QWERTY, glide typing, local autocorrect, shift and symbols."),
        CrimsonFeature(icon: "moon.stars.fill", title: "Vampire red & black", subtitle: "A dark velvet deck with vivid crimson accents."),
        CrimsonFeature(icon: "lock.fill", title: "Private by design", subtitle: "No network access, analytics, clipboard reading or full-access permission.")
    ]

    var body: some View {
        ZStack {
            CrimsonPalette.ink.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    header
                    liveKeyboardTest
                    KeyboardMockup()
                    VStack(spacing: 12) {
                        ForEach(features) { feature in
                            HStack(alignment: .top, spacing: 13) {
                                Image(systemName: feature.icon)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(CrimsonPalette.rose)
                                    .frame(width: 34, height: 34)
                                    .background(CrimsonPalette.blood.opacity(0.28), in: RoundedRectangle(cornerRadius: 11))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(feature.title)
                                        .font(.system(size: 15, weight: .semibold, design: .serif))
                                        .foregroundStyle(CrimsonPalette.bone)
                                    Text(feature.subtitle)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(CrimsonPalette.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(17)
                    .background(CrimsonPalette.panel, in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(CrimsonPalette.blood.opacity(0.28), lineWidth: 1))

                    VStack(spacing: 12) {
                        Text("AWAKEN THE KEYBOARD")
                            .font(.system(size: 11, weight: .bold, design: .serif))
                            .tracking(2)
                            .foregroundStyle(CrimsonPalette.rose)
                        Text("Open Settings → General → Keyboard → Keyboards → Add New Keyboard, then choose Crimson Keys. Switch keyboards with the 🌐 key.")
                            .font(.system(size: 13))
                            .lineSpacing(4)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(CrimsonPalette.bone.opacity(0.85))
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 12)
                }
                .padding(.horizontal, 20)
                .padding(.top, 22)
            }
        }
    }

    private var liveKeyboardTest: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Circle().fill(CrimsonPalette.ruby).frame(width: 8, height: 8)
                Text("TRY YOUR KEYBOARD")
                    .font(.system(size: 11, weight: .bold, design: .serif))
                    .tracking(1.3)
                    .foregroundStyle(CrimsonPalette.rose)
            }
            TextField("Tap here to type…", text: $typingTest, axis: .vertical)
                .font(.system(size: 16, design: .rounded))
                .foregroundStyle(CrimsonPalette.bone)
                .tint(CrimsonPalette.rose)
                .padding(13)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(CrimsonPalette.ruby.opacity(0.8), lineWidth: 1))
            Text("When the keyboard opens, tap and hold 🌐 at the bottom-left and choose Crimson Keys.")
                .font(.system(size: 12))
                .foregroundStyle(CrimsonPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(CrimsonPalette.panel, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(CrimsonPalette.ruby.opacity(0.5), lineWidth: 1))
    }

    private var header: some View {
        VStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [CrimsonPalette.blood.opacity(0.48), .clear], center: .center, startRadius: 8, endRadius: 48))
                    .frame(width: 92, height: 92)
                Image("CrimsonKeysIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .foregroundStyle(CrimsonPalette.rose)
                    .shadow(color: CrimsonPalette.ruby.opacity(0.75), radius: 16)
            }
            Text("CRIMSON KEYS")
                .font(.system(size: 27, weight: .bold, design: .serif))
                .tracking(2.1)
                .foregroundStyle(CrimsonPalette.bone)
            Text("A LITTLE NIGHT MAGIC, EVERYWHERE YOU TYPE")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.25)
                .foregroundStyle(CrimsonPalette.muted)
                .multilineTextAlignment(.center)
        }
    }
}

private struct KeyboardMockup: View {
    private let rows: [[String]] = [
        Array("QWERTYUIOP").map { String($0) },
        Array("ASDFGHJKL").map { String($0) },
        Array("ZXCVBNM").map { String($0) }
    ]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("✦  ").foregroundStyle(CrimsonPalette.rose)
                Spacer()
                Text("the night is yours").foregroundStyle(CrimsonPalette.muted)
                Spacer()
                Image(systemName: "chevron.down")
                    .foregroundStyle(CrimsonPalette.rose.opacity(0.8))
            }
            .font(.system(size: 12, weight: .medium, design: .serif))
            .padding(.horizontal, 9)
            .frame(height: 26)

            keyRow(rows[0])
            keyRow(rows[1])
            HStack(spacing: 5) {
                accessoryKey("shift.fill", width: 37)
                ForEach(rows[2], id: \.self) { key in letterKey(key) }
                accessoryKey("delete.left.fill", width: 37)
            }
            HStack(spacing: 5) {
                specialKey("123", width: 43)
                specialKey("☺", width: 37)
                letterKey(",", width: 37)
                letterKey("English", width: nil)
                letterKey(".", width: 37)
                specialKey("return", width: 63)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(
            LinearGradient(colors: [Color(red: 0.085, green: 0.037, blue: 0.047), Color(red: 0.045, green: 0.027, blue: 0.035)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(CrimsonPalette.blood.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }

    private func keyRow(_ letters: [String]) -> some View {
        HStack(spacing: 5) {
            ForEach(letters, id: \.self) { letter in letterKey(letter) }
        }
    }

    private func letterKey(_ title: String, width: CGFloat? = nil) -> some View {
        Text(title)
            .font(.system(size: title == "English" ? 11 : 17, weight: .medium, design: .rounded))
            .foregroundStyle(CrimsonPalette.bone)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width, height: 39)
            .background(Color(red: 0.34, green: 0.018, blue: 0.075), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(CrimsonPalette.ruby.opacity(0.75), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 2, y: 2)
    }

    private func accessoryKey(_ icon: String, width: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(CrimsonPalette.rose)
            .frame(width: width, height: 39)
            .background(CrimsonPalette.blood.opacity(0.48), in: RoundedRectangle(cornerRadius: 7))
    }

    private func specialKey(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .font(.system(size: title.count > 3 ? 11 : 13, weight: .semibold, design: .rounded))
            .foregroundStyle(CrimsonPalette.bone)
            .frame(width: width, height: 39)
            .background(title == "return" ? CrimsonPalette.ruby : Color(red: 0.24, green: 0.012, blue: 0.052), in: RoundedRectangle(cornerRadius: 7))
    }
}
