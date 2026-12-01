import CoreGraphics
import Foundation

@main
struct GlideWordDecoderSmoke {
    static func main() {
        let centers = keyCenters()
        let decoder = GlideWordDecoder(wordFrequencies: [
            "google": 1_500_000,
            "giggle": 100_000,
            "glucose": 80_000,
            "hello": 375_000,
            "hallo": 40_000,
            "test": 2_800_000
        ])

        precondition(decoder.decode(points: points(for: "google", in: centers), keyCenters: centers) == "google", "clean google swipe should decode")
        let noisy = Array("ghioiuhghjklkjhre").compactMap { centers[$0] }
        precondition(decoder.decode(points: noisy, keyCenters: centers) == "google", "noisy google swipe should decode")
        precondition(decoder.decode(points: points(for: "hello", in: centers), keyCenters: centers) == "hello", "hello swipe should decode")
        precondition(decoder.suggestions(for: "goo", previousWord: nil).first == "google", "prefix suggestions should rank the matching word")
        precondition(decoder.suggestions(for: "g", previousWord: nil).first == "google", "single-letter prefix suggestions should retain frequent matches")
        precondition(decoder.suggestions(for: "", previousWord: "thank").first == "you", "context suggestions should include likely next words")
        checkTapDoesNotStartGlide()

        let emojiURL = URL(fileURLWithPath: "KeyboardExtension/Resources/emoji_by_group.json")
        let emojiData = try! Data(contentsOf: emojiURL)
        let emojiGroups = try! JSONSerialization.jsonObject(with: emojiData) as! [[String: Any]]
        let emojiCount = emojiGroups.reduce(0) { total, group in
            total + ((group["emojis"] as? [[String: Any]])?.count ?? 0)
        }
        precondition(emojiGroups.first?["name"] as? String == "Smileys & Emotion", "emoji picker should open on the full Smileys category")
        precondition(emojiGroups.count == 9 && emojiCount > 1800, "full emoji groups should be available")
        print("Glide and emoji smoke tests passed: google, noisy google, hello, 9 categories, \(emojiCount) emoji")
    }

    private static func checkTapDoesNotStartGlide() {
        let tapDrift = hypot(CGFloat(24 - 22), CGFloat(26 - 25))
        let intentionalSwipe = hypot(CGFloat(80 - 22), CGFloat(25 - 25))
        precondition(!GlideWordDecoder.crossesGlideThreshold(from: .zero, to: CGPoint(x: tapDrift, y: 0)), "small tap drift must remain a tap")
        precondition(GlideWordDecoder.crossesGlideThreshold(from: .zero, to: CGPoint(x: intentionalSwipe, y: 0)), "intentional swipe should trigger glide")
        precondition(KeyboardInteractionTiming.deleteRepeatInterval == 0.075, "backspace repeat cadence should be stable")
        precondition(KeyboardInteractionTiming.suggestionRefreshDelayNanoseconds == 45_000_000, "suggestion refresh should stay debounced")
        precondition(KeyboardInteractionTiming.deleteRepeatInterval == 0.075, "held backspace should repeat at the configured cadence")
    }

    private static func points(for word: String, in centers: [Character: CGPoint]) -> [CGPoint] {
        Array(word).compactMap { centers[$0] }
    }

    private static func keyCenters() -> [Character: CGPoint] {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var result: [Character: CGPoint] = [:]
        for (rowIndex, row) in rows.enumerated() {
            let offset: CGFloat = rowIndex == 0 ? 0 : rowIndex == 1 ? 0.45 : 1.0
            for (columnIndex, character) in row.enumerated() {
                result[character] = CGPoint(x: (CGFloat(columnIndex) + offset) * 40, y: CGFloat(rowIndex) * 48)
            }
        }
        return result
    }
}
