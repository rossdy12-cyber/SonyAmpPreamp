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

        let clean = points(for: "google", in: centers)
        precondition(decoder.decode(points: clean, keyCenters: centers) == "google", "clean google swipe should decode")

        let noisyLetters = Array("ghioiuhghjklkjhre")
        let noisy = noisyLetters.compactMap { centers[$0] }
        precondition(decoder.decode(points: noisy, keyCenters: centers) == "google", "noisy google swipe should decode")

        let hello = points(for: "hello", in: centers)
        precondition(decoder.decode(points: hello, keyCenters: centers) == "hello", "hello swipe should decode")

        print("Glide decoder smoke tests passed: google, noisy google, hello")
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
