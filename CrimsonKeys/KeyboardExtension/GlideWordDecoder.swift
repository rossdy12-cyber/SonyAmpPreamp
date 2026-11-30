import CoreGraphics
import Foundation

struct GlideKeyHit {
    let letter: Character
    let center: CGPoint
}

final class GlideWordDecoder {
    private let entries: [Entry]
    private let maximumCandidatesPerLength = 1_000

    private struct Entry {
        let word: String
        let frequency: Double
    }

    init() {
        let url = Bundle.main.url(forResource: "word_freq_32k", withExtension: "json")
            ?? Bundle.main.url(forResource: "word_freq_32k", withExtension: "json", subdirectory: "Resources")
        guard let url, let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: NSNumber] else {
            entries = []
            return
        }
        entries = Self.makeEntries(raw.mapValues(\.doubleValue))
    }

    init(wordFrequencies: [String: Double]) {
        entries = Self.makeEntries(wordFrequencies)
    }

    private static let nextWordHints: [String: [String]] = [
        "i": ["am", "want", "think", "can", "will", "have", "need", "like"],
        "you": ["can", "should", "want", "know", "have", "are", "will"],
        "we": ["can", "should", "need", "could", "have", "are"],
        "can": ["you", "we", "i", "also"],
        "could": ["you", "we", "i"],
        "what": ["is", "are", "about", "do"],
        "the": ["app", "keyboard", "best", "same", "way"],
        "to": ["the", "type", "a", "make", "go"],
        "want": ["to", "a", "the", "it"],
        "need": ["to", "a", "the", "help"],
        "hello": ["there", "world"],
        "good": ["morning", "night", "to", "idea"],
        "thank": ["you"],
        "how": ["are", "do", "can", "about"]
    ]

    private static func makeEntries(_ frequencies: [String: Double]) -> [Entry] {
        frequencies.compactMap { word, count in
            let normalized = word.lowercased()
            guard (2...18).contains(normalized.count),
                  normalized.unicodeScalars.allSatisfy({ (97...122).contains(Int($0.value)) }) else { return nil }
            return Entry(word: normalized, frequency: log(1 + count))
        }.sorted { $0.frequency > $1.frequency }
    }

    func suggestions(for prefix: String, previousWord: String?, limit: Int = 3) -> [String] {
        let normalizedPrefix = prefix.lowercased()
        let contextual = Self.nextWordHints[previousWord?.lowercased() ?? ""] ?? []
        var results = contextual.filter { normalizedPrefix.isEmpty || $0.hasPrefix(normalizedPrefix) }
        for entry in entries where normalizedPrefix.isEmpty || entry.word.hasPrefix(normalizedPrefix) {
            if !results.contains(entry.word) { results.append(entry.word) }
            if results.count >= limit { break }
        }
        return Array(results.prefix(limit))
    }

    func suggestions(for prefix: String, previousWord: String?, limit: Int = 3) -> [String] {
        let prefix = prefix.lowercased()
        let contextual = Self.nextWordHints[previousWord?.lowercased() ?? ""] ?? []
        var result = contextual.filter { prefix.isEmpty || $0.hasPrefix(prefix) }
        for entry in entries where prefix.isEmpty || entry.word.hasPrefix(prefix) {
            if !result.contains(entry.word) { result.append(entry.word) }
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    func decode(points: [CGPoint], keyCenters: [Character: CGPoint]) -> String? {
        guard points.count >= 3, keyCenters.count >= 26 else { return nil }
        let path = simplify(points, minimumDistance: 3)
        guard path.count >= 3 else { return nil }
        let signature = collapse(path.map { point in
            keyCenters.min(by: { distance(point, $0.value) < distance(point, $1.value) })?.key
        }.compactMap { $0 })
        guard signature.count >= 2 else { return nil }
        let startLetters = Set(signature.prefix(3))
        let endLetters = Set(signature.suffix(3))
        let lengthTolerance = max(7, signature.count * 3 / 4)
        let candidates = entries
            .filter { entry in
                guard let first = entry.word.first, let last = entry.word.last else { return false }
                return startLetters.contains(first) && endLetters.contains(last)
                    && abs(entry.word.count - signature.count) <= lengthTolerance
            }
            .sorted { $0.frequency > $1.frequency }
            .prefix(maximumCandidatesPerLength)

        var bestWord: String?
        var bestScore = -Double.infinity
        for entry in candidates {
            let word = Array(entry.word)
            let geometry = pathScore(path, letters: word, keyCenters: keyCenters)
            let sequence = sequenceScore(word, signature: signature)
            let frequency = min(entry.frequency / 20, 1)
            let score = geometry * 2.8 + sequence * 0.24 + frequency * 0.012
            if score > bestScore {
                bestScore = score
                bestWord = entry.word
            }
        }
        return bestScore > 0.72 ? bestWord : nil
    }

    private func pathScore(_ path: [CGPoint], letters: [Character], keyCenters: [Character: CGPoint]) -> Double {
        let template = letters.compactMap { keyCenters[$0] }
        guard template.count == letters.count else { return 0 }
        let sampleCount = max(16, min(32, max(path.count, template.count * 2)))
        let lhs = normalize(resample(path, count: sampleCount))
        let rhs = normalize(resample(template, count: sampleCount))
        var distanceTotal: CGFloat = 0
        for index in 0..<sampleCount {
            distanceTotal += distance(lhs[index], rhs[index])
        }
        let meanDistance = distanceTotal / CGFloat(sampleCount)
        return exp(-Double(meanDistance) * 5.2)
    }

    private func normalize(_ points: [CGPoint]) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let minX = points.map(\.x).min() ?? 0
        let maxX = points.map(\.x).max() ?? 1
        let minY = points.map(\.y).min() ?? 0
        let maxY = points.map(\.y).max() ?? 1
        let scale = max(max(maxX - minX, maxY - minY), 1)
        return points.map { CGPoint(x: ($0.x - minX) / scale, y: ($0.y - minY) / scale) }
    }

    private func sequenceScore(_ word: [Character], signature: [Character]) -> Double {
        guard !word.isEmpty, !signature.isEmpty else { return 0 }
        var previousIndex = 0
        var matches = 0
        for (index, letter) in word.enumerated() {
            guard let found = signature[previousIndex...].firstIndex(of: letter) else { continue }
            let skipped = found - previousIndex
            matches += 1
            previousIndex = found + 1
            if skipped > 2 && index > 0 { matches -= 1 }
        }
        return Double(max(matches, 0)) / Double(word.count)
    }

    private func simplify(_ points: [CGPoint], minimumDistance: CGFloat) -> [CGPoint] {
        guard let first = points.first else { return [] }
        var result = [first]
        for point in points.dropFirst() where distance(point, result[result.count - 1]) >= minimumDistance {
            result.append(point)
        }
        if let last = points.last, distance(last, result[result.count - 1]) > 0 { result.append(last) }
        return result
    }

    private func collapse(_ letters: [Character]) -> [Character] {
        var result: [Character] = []
        for letter in letters where result.last != letter { result.append(letter) }
        return result
    }

    private func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count > 1, count > 1 else { return points }
        var lengths = [CGFloat](repeating: 0, count: points.count)
        for index in 1..<points.count {
            lengths[index] = lengths[index - 1] + distance(points[index - 1], points[index])
        }
        let total = lengths.last ?? 0
        guard total > 0 else { return Array(repeating: points[0], count: count) }
        var result: [CGPoint] = []
        result.reserveCapacity(count)
        var upper = 1
        for sample in 0..<count {
            let target = total * CGFloat(sample) / CGFloat(count - 1)
            while upper < lengths.count - 1 && lengths[upper] < target { upper += 1 }
            let lower = max(0, upper - 1)
            let span = lengths[upper] - lengths[lower]
            let fraction = span > 0 ? (target - lengths[lower]) / span : 0
            let a = points[lower], b = points[upper]
            result.append(CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction))
        }
        return result
    }

    private func normalized(_ points: [CGPoint]) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let minX = points.map(\.x).min() ?? 0
        let maxX = points.map(\.x).max() ?? 1
        let minY = points.map(\.y).min() ?? 0
        let maxY = points.map(\.y).max() ?? 1
        let scale = max(max(maxX - minX, maxY - minY), 1)
        return points.map { CGPoint(x: ($0.x - minX) / scale, y: ($0.y - minY) / scale) }
    }

    private func distance(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }
}

