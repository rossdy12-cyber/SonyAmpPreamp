import XCTest
@testable import CrimsonKeysKeyboard

final class GlideWordDecoderTests: XCTestCase {
    private let centers: [Character: CGPoint] = {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var result: [Character: CGPoint] = [:]
        for (rowIndex, row) in rows.enumerated() {
            let offset: CGFloat = rowIndex == 0 ? 0 : rowIndex == 1 ? 0.45 : 1.0
            for (columnIndex, character) in row.enumerated() {
                result[character] = CGPoint(x: (CGFloat(columnIndex) + offset) * 40, y: CGFloat(rowIndex) * 48)
            }
        }
        return result
    }()

    func testRecognizesGoogleFromCleanGlidePath() {
        let decoder = GlideWordDecoder(wordFrequencies: ["google": 1_500_000, "giggle": 100_000, "glucose": 80_000])
        let path = ["g", "o", "o", "g", "l", "e"].compactMap { centers[Character($0)] }
        XCTAssertEqual(decoder.decode(points: path, keyCenters: centers), "google")
    }

    func testIgnoresSmallNoisyMovementAroundGooglePath() {
        let decoder = GlideWordDecoder(wordFrequencies: ["google": 1_500_000, "giggle": 100_000, "glucose": 80_000])
        let sequence = ["g", "g", "h", "o", "o", "g", "l", "l", "e", "e"]
        let path = sequence.compactMap { centers[Character($0)] }
        XCTAssertEqual(decoder.decode(points: path, keyCenters: centers), "google")
    }

    func testFindsGoogleInsideNoisyTrace() {
        let decoder = GlideWordDecoder(wordFrequencies: ["google": 1_500_000, "giggle": 100_000, "glucose": 80_000])
        let sequence = ["g", "h", "i", "o", "i", "u", "h", "g", "h", "j", "k", "l", "k", "j", "h", "r", "e"]
        let path = sequence.compactMap { centers[Character($0)] }
        XCTAssertEqual(decoder.decode(points: path, keyCenters: centers), "google")
    }

    func testRejectsGestureWithUnrelatedEndpoints() {
        let decoder = GlideWordDecoder(wordFrequencies: ["google": 1_500_000])
        let path = ["q", "a", "z", "x", "c"].compactMap { centers[Character($0)] }
        XCTAssertNil(decoder.decode(points: path, keyCenters: centers))
    }
}
