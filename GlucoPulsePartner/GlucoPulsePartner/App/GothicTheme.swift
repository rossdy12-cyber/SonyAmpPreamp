import SwiftUI
import UIKit

enum GothicTheme {
    static let void      = Color(red: 0.020, green: 0.008, blue: 0.012)
    static let crypt     = Color(red: 0.071, green: 0.024, blue: 0.035)
    static let sepulchre = Color(red: 0.110, green: 0.039, blue: 0.059)
    static let tomb      = Color(red: 0.227, green: 0.071, blue: 0.098)
    static let bloodDeep = Color(red: 0.361, green: 0.039, blue: 0.094)
    static let blood     = Color(red: 0.620, green: 0.059, blue: 0.157)
    static let bloodHi   = Color(red: 0.831, green: 0.086, blue: 0.227)
    static let bone      = Color(red: 0.937, green: 0.894, blue: 0.882)
    static let ash       = Color(red: 0.612, green: 0.522, blue: 0.537)
}

enum PartnerTheme {
    static let background = GothicTheme.void
    static let card = GothicTheme.crypt
    static let cardElevated = GothicTheme.sepulchre
    static let border = GothicTheme.blood.opacity(0.35)
    static let textPrimary = GothicTheme.bone
    static let textSecondary = GothicTheme.ash
    static let tint = GothicTheme.bone
    static let inRangeGreen = Color(red: 0.18, green: 0.84, blue: 0.48)
    static let highAmber = Color(red: 0.98, green: 0.68, blue: 0.16)
    static let lowRed = Color(red: 0.96, green: 0.32, blue: 0.36)
    static let urgentRed = Color(red: 0.90, green: 0.14, blue: 0.24)
    static let tandemCyan = Color(red: 0.62, green: 0.78, blue: 0.94)
    static let controlIQPurple = Color(red: 0.72, green: 0.50, blue: 0.88)
}
