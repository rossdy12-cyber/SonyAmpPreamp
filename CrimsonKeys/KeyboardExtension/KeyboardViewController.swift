import UIKit

private enum KeyboardPalette {
    static let background = UIColor(red: 0.012, green: 0.008, blue: 0.012, alpha: 1)
    static let key = UIColor(red: 0.36, green: 0.012, blue: 0.075, alpha: 1)
    static let accessory = UIColor(red: 0.68, green: 0.015, blue: 0.12, alpha: 1)
    static let accent = UIColor(red: 1.0, green: 0.08, blue: 0.22, alpha: 1)
    static let text = UIColor(red: 0.96, green: 0.90, blue: 0.86, alpha: 1)
    static let muted = UIColor(red: 0.61, green: 0.49, blue: 0.49, alpha: 1)
}

final class KeyboardViewController: UIInputViewController {
    private var isUppercase = false
    private var isShiftLocked = false
    private var isNumbers = false
    private var isSymbols = false
    private let stack = UIStackView()
    private var keyButtons: [UIButton] = []
    private let spellChecker = UITextChecker()
    private let glideDecoder = GlideWordDecoder()
    private var glideGesture: KeyboardGlideGestureRecognizer?

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 0, height: 300)
        let keyboardHeight = view.heightAnchor.constraint(equalToConstant: 300)
        keyboardHeight.priority = UILayoutPriority(999)
        keyboardHeight.identifier = "CrimsonKeys.keyboardHeight"
        keyboardHeight.isActive = true
        applyKeyboardBackground()
        view.tintColor = KeyboardPalette.accent
        setupKeyboard()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyKeyboardBackground()
    }

    private func applyKeyboardBackground() {
        view.backgroundColor = KeyboardPalette.background
        inputView?.backgroundColor = KeyboardPalette.background
        view.superview?.backgroundColor = KeyboardPalette.background
    }

    private func setupKeyboard() {
        stack.axis = .vertical
        stack.alignment = .fill
        stack.distribution = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 0)
        ])
        installGlideTyping()
        rebuildKeys()
    }

    private func rebuildKeys() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        keyButtons.removeAll()
        addRow(["✦", "The night is yours", "⌄"], kinds: [.action, .suggestion, .action], height: 50)

        if isNumbers {
            addLetterRow(Array("1234567890").map(String.init))
            if isSymbols {
                addLetterRow(["[", "]", "{", "}", "#", "%", "^", "*", "+", "="])
            } else {
                addLetterRow(["@", "#", "$", "%", "&", "-", "+", "(", ")", "/"])
            }
            addSpecialRow([(isNumbers ? (isSymbols ? "123" : "#+=") : "123", .mode), (".", .letter), (",", .letter), ("?", .letter), ("!", .letter), ("⌫", .delete)])
        } else {
            addLetterRow(Array("QWERTYUIOP").map(String.init))
            addLetterRow(Array("ASDFGHJKL").map(String.init), inset: 12)
            addSpecialRow([("⇧", .shift)] + Array("ZXCVBNM").map {
                (isUppercase ? String($0) : String($0).lowercased(), KeyKind.letter)
            } + [("⌫", .delete)])
        }

        addSpecialRow([
            (isNumbers ? "ABC" : "123", .mode),
            ("🌐", .action),
            (",", .letter),
            ("space", .space),
            (".", .letter),
            (currentReturnTitle(), .returnKey)
        ])
    }

    private func addLetterRow(_ keys: [String], inset: CGFloat = 0) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .fill
        row.distribution = .fill
        row.spacing = 5
        var deferredConstraints: [NSLayoutConstraint] = []
        if inset > 0 {
            let left = UIView(); left.translatesAutoresizingMaskIntoConstraints = false
            deferredConstraints.append(left.widthAnchor.constraint(equalToConstant: inset))
            row.addArrangedSubview(left)
        }
        var firstKey: UIButton?
        for key in keys {
            let button = makeButton(isUppercase ? key : key.lowercased(), kind: .letter)
            if let firstKey {
                deferredConstraints.append(button.widthAnchor.constraint(equalTo: firstKey.widthAnchor))
            } else {
                firstKey = button
            }
            row.addArrangedSubview(button)
        }
        if inset > 0 {
            let right = UIView(); right.translatesAutoresizingMaskIntoConstraints = false
            deferredConstraints.append(right.widthAnchor.constraint(equalToConstant: inset))
            row.addArrangedSubview(right)
        }
        stack.addArrangedSubview(row)
        NSLayoutConstraint.activate(deferredConstraints)
    }

    private func addSpecialRow(_ keys: [(String, KeyKind)]) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .fill
        row.distribution = .fill
        row.spacing = 5
        var firstLetterKey: UIButton?
        var deferredConstraints: [NSLayoutConstraint] = []
        for (title, kind) in keys {
            let button = makeButton(title, kind: kind)
            if kind == .letter {
                if let firstLetterKey {
                    deferredConstraints.append(button.widthAnchor.constraint(equalTo: firstLetterKey.widthAnchor))
                } else {
                    firstLetterKey = button
                }
            }
            switch kind {
            case .shift, .delete, .mode, .action, .returnKey:
                deferredConstraints.append(button.widthAnchor.constraint(equalToConstant: title == "return" || title == "go" || title == "next" || title == "done" ? 62 : 39))
            case .letter, .space, .suggestion:
                break
            }
            if kind == .space {
                button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            } else {
                button.setContentHuggingPriority(.required, for: .horizontal)
            }
            row.addArrangedSubview(button)
        }
        stack.addArrangedSubview(row)
        NSLayoutConstraint.activate(deferredConstraints)
    }

    private enum KeyKind: String { case letter, shift, delete, mode, action, space, returnKey, suggestion }

    private func addRow(_ titles: [String], kinds: [KeyKind], height: CGFloat) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .fillEqually
        row.spacing = 4
        for (title, kind) in zip(titles, kinds) {
            let button = makeButton(title, kind: kind)
            button.titleLabel?.font = kind == .suggestion ? .systemFont(ofSize: 12, weight: .medium) : .systemFont(ofSize: 14, weight: .semibold)
            row.addArrangedSubview(button)
        }
        row.heightAnchor.constraint(equalToConstant: height).isActive = true
        stack.addArrangedSubview(row)
    }

    private func makeButton(_ title: String, kind: KeyKind) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.65
        button.titleLabel?.lineBreakMode = .byClipping
        button.layer.cornerRadius = 6
        button.layer.borderWidth = 0.6
        button.layer.borderColor = KeyboardPalette.accent.withAlphaComponent(0.62).cgColor
        button.backgroundColor = background(for: kind)
        button.setTitleColor(color(for: kind), for: .normal)
        button.addTarget(self, action: #selector(keyPressed(_:)), for: .touchUpInside)
        button.accessibilityLabel = accessibilityLabel(for: title, kind: kind)
        button.accessibilityIdentifier = "key-\(kind.rawValue)"
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        if kind == .letter || kind == .space || kind == .suggestion { button.setContentHuggingPriority(.defaultLow, for: .horizontal) }
        keyButtons.append(button)
        return button
    }

    private func background(for kind: KeyKind) -> UIColor {
        switch kind {
        case .letter, .space: return KeyboardPalette.key
        case .returnKey: return KeyboardPalette.accessory
        case .suggestion: return .clear
        case .shift, .delete, .mode, .action: return UIColor(red: 0.25, green: 0.008, blue: 0.045, alpha: 1)
        }
    }

    private func color(for kind: KeyKind) -> UIColor {
        switch kind {
        case .letter, .space: return KeyboardPalette.text
        case .suggestion: return KeyboardPalette.muted
        case .returnKey, .shift, .delete, .mode, .action: return KeyboardPalette.accent
        }
    }

    private func accessibilityLabel(for title: String, kind: KeyKind) -> String {
        switch kind {
        case .shift: return "Shift"
        case .delete: return "Delete"
        case .space: return "Space"
        case .returnKey: return currentReturnTitle()
        case .mode: return isNumbers ? "Letters" : "Numbers and symbols"
        case .action: return title == "🌐" ? "Change keyboard" : title
        case .suggestion, .letter: return title
        }
    }

    @objc private func keyPressed(_ sender: UIButton) {
        guard let title = sender.title(for: .normal),
              let rawKind = sender.accessibilityIdentifier?.replacingOccurrences(of: "key-", with: ""),
              let kind = KeyKind(rawValue: rawKind) else { return }
        switch kind {
        case .shift:
            if isUppercase && !isShiftLocked {
                isShiftLocked = true
            } else {
                isUppercase.toggle()
                isShiftLocked = false
            }
            rebuildKeys()
        case .delete:
            textDocumentProxy.deleteBackward()
        case .mode:
            if title == "ABC" {
                isNumbers = false
                isSymbols = false
            } else if isNumbers {
                isSymbols.toggle()
            } else {
                isNumbers = true
                isSymbols = false
            }
            rebuildKeys()
        case .space:
            insertWordBoundary(" ")
        case .returnKey:
            insertWordBoundary("\n")
        case .action:
            if title == "🌐" { advanceToNextInputMode() }
        case .suggestion:
            break
        case .letter:
            if title.first?.isLetter == true {
                textDocumentProxy.insertText(title)
                consumeOneShotShift()
            } else {
                insertWordBoundary(title)
            }
        }
    }

    private func installGlideTyping() {
        let gesture = KeyboardGlideGestureRecognizer(target: self, action: #selector(handleGlideTyping(_:)))
        gesture.keyAtPoint = { [weak self] point in self?.letterKey(at: point) }
        gesture.cancelsTouchesInView = true
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        view.addGestureRecognizer(gesture)
        glideGesture = gesture
    }

    private func letterKey(at point: CGPoint) -> GlideKeyHit? {
        for button in keyButtons where button.accessibilityIdentifier == "key-letter" {
            let frame = button.convert(button.bounds, to: view)
            if frame.contains(point), let title = button.title(for: .normal), title.first?.isLetter == true {
                return GlideKeyHit(letter: Character(title.lowercased()), center: CGPoint(x: frame.midX, y: frame.midY))
            }
        }
        return nil
    }

    @objc private func handleGlideTyping(_ gesture: KeyboardGlideGestureRecognizer) {
        guard gesture.state == .ended,
              let points = gesture.completedPath,
              points.count >= 3 else { return }
        let centers = letterKeyCenters()
        guard let rawWord = glideDecoder.decode(points: points, keyCenters: centers) else { return }
        let corrected = correction(for: rawWord) ?? rawWord
        let output: String
        if isShiftLocked {
            output = corrected.uppercased()
        } else if isUppercase {
            output = corrected.prefix(1).uppercased() + String(corrected.dropFirst())
        } else {
            output = corrected
        }
        textDocumentProxy.insertText(output)
        consumeOneShotShift()
    }

    private func letterKeyCenters() -> [Character: CGPoint] {
        var centers: [Character: CGPoint] = [:]
        for button in keyButtons where button.accessibilityIdentifier == "key-letter" {
            guard let title = button.title(for: .normal), let letter = title.lowercased().first else { continue }
            let frame = button.convert(button.bounds, to: view)
            centers[letter] = CGPoint(x: frame.midX, y: frame.midY)
        }
        return centers
    }

    private func insertWordBoundary(_ boundary: String) {
        if let word = currentWordBeforeCursor(), let corrected = correction(for: word) {
            for _ in word { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(corrected)
        }
        textDocumentProxy.insertText(boundary)
    }

    private func currentWordBeforeCursor() -> String? {
        let type = textDocumentProxy.keyboardType
        guard type == .default || type == .asciiCapable,
              let context = textDocumentProxy.documentContextBeforeInput else { return nil }
        guard let token = context.split(whereSeparator: { character in
            !(character.isLetter || character == "'" || character == "’")
        }).last else { return nil }
        let word = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
        guard word.count >= 3, word.contains(where: \.isLetter), word != word.uppercased() else { return nil }
        return word
    }

    private func correction(for word: String) -> String? {
        let range = NSRange(location: 0, length: (word as NSString).length)
        let misspelling = spellChecker.rangeOfMisspelledWord(
            in: word,
            range: range,
            startingAt: 0,
            wrap: false,
            language: "en_US"
        )
        guard misspelling.location == 0, misspelling.length == range.length else { return nil }
        guard let guess = spellChecker.guesses(forWordRange: range, in: word, language: "en_US")?.first,
              guess.caseInsensitiveCompare(word) != .orderedSame else { return nil }
        if word.first?.isUppercase == true {
            return guess.prefix(1).uppercased() + String(guess.dropFirst())
        }
        return guess
    }

    private func consumeOneShotShift() {
        guard isUppercase && !isShiftLocked && !isNumbers else { return }
        isUppercase = false
        rebuildKeys()
    }

    private func currentReturnTitle() -> String {
        switch textDocumentProxy.returnKeyType {
        case .go: return "go"
        case .next: return "next"
        case .done: return "done"
        case .search: return "search"
        case .send: return "send"
        default: return "return"
        }
    }
}

private final class KeyboardGlideGestureRecognizer: UIGestureRecognizer {
    var keyAtPoint: ((CGPoint) -> GlideKeyHit?)?
    private(set) var completedPath: [CGPoint]?
    private var startPoint: CGPoint = .zero
    private var path: [CGPoint] = []
    private let recognitionDistance: CGFloat = 12

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first,
              let hit = keyAtPoint?(touch.location(in: view)) else {
            state = .failed
            return
        }
        startPoint = touch.location(in: view)
        path = [hit.center]
        completedPath = nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: view)
        if state == .possible {
            let dx = point.x - startPoint.x
            let dy = point.y - startPoint.y
            guard hypot(dx, dy) >= recognitionDistance else { return }
            guard keyAtPoint?(point) != nil else { return }
            state = .began
            path.append(point)
        }
        guard state == .began || state == .changed else { return }
        path.append(point)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .began || state == .changed else {
            state = .failed
            return
        }
        if let touch = touches.first { path.append(touch.location(in: view)) }
        completedPath = path
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        startPoint = .zero
        path.removeAll(keepingCapacity: true)
        completedPath = nil
    }
}
