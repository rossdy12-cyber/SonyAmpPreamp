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
    private var isEmojiMode = false
    private var selectedEmojiCategory = 1
    private var suggestions = ["the", "and", "to"]
    private var recentEmojis = UserDefaults.standard.stringArray(forKey: "CrimsonKeys.recentEmojis") ?? KeyboardEmojiCatalog.defaultRecents
    private let stack = UIStackView()
    private var keyButtons: [UIButton] = []
    private var suggestionButtons: [UIButton] = []
    private let spellChecker = UITextChecker()
    private let glideDecoder = GlideWordDecoder()
    private var deleteRepeatTimer: Timer?
    private var suggestionRefreshTask: Task<Void, Never>?
    private var glideGesture: KeyboardGlideGestureRecognizer?
    private var keyboardHeightConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 0, height: 300)
        let keyboardHeight = view.heightAnchor.constraint(equalToConstant: 300)
        keyboardHeight.priority = UILayoutPriority(999)
        keyboardHeight.identifier = "CrimsonKeys.keyboardHeight"
        keyboardHeight.isActive = true
        keyboardHeightConstraint = keyboardHeight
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
        refreshSuggestions()
        rebuildKeys()
    }

    private func rebuildKeys() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        keyButtons.removeAll()
        suggestionButtons.removeAll()
        if isEmojiMode {
            preferredContentSize = CGSize(width: 0, height: 410)
            keyboardHeightConstraint?.constant = 410
            addEmojiPanel()
            return
        }
        preferredContentSize = CGSize(width: 0, height: 300)
        keyboardHeightConstraint?.constant = 300
        addSuggestionRow()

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
            ("😊", .emoji),
            (",", .letter),
            ("space", .space),
            (".", .letter),
            (currentReturnTitle(), .returnKey)
        ])
    }

    private func addSuggestionRow() {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .fillEqually
        row.spacing = 4
        for _ in 0..<3 {
            let button = makeButton("", kind: .suggestion)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            suggestionButtons.append(button)
            row.addArrangedSubview(button)
        }
        stack.addArrangedSubview(row)
        updateSuggestionButtons()
    }

    private func updateSuggestionButtons() {
        for index in suggestionButtons.indices {
            let title = index < suggestions.count ? suggestions[index] : ""
            let button = suggestionButtons[index]
            button.setTitle(title, for: .normal)
            button.accessibilityLabel = title.isEmpty ? "No suggestion" : "Suggestion: " + title
            button.isEnabled = !title.isEmpty
        }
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
            case .shift, .delete, .mode, .action, .returnKey, .emoji:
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

    private func addEmojiPanel() {
        addEmojiCategoryRow()

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        let grid = UIStackView()
        grid.axis = .vertical
        grid.alignment = .fill
        grid.distribution = .fill
        grid.spacing = 2
        grid.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            grid.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            grid.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            grid.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        let emojis = selectedEmojiCategory == 0
            ? (recentEmojis.isEmpty ? KeyboardEmojiCatalog.defaultRecents : recentEmojis)
            : KeyboardEmojiCatalog.categories[selectedEmojiCategory - 1].emojis
        let columns = 8
        for start in stride(from: 0, to: emojis.count, by: columns) {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .fill
            row.distribution = .fillEqually
            row.spacing = 1
            for offset in 0..<columns {
                let index = start + offset
                if index < emojis.count {
                    row.addArrangedSubview(makeEmojiButton(emojis[index]))
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            row.heightAnchor.constraint(equalToConstant: 43).isActive = true
            grid.addArrangedSubview(row)
        }
        scroll.heightAnchor.constraint(equalToConstant: 290).isActive = true
        stack.addArrangedSubview(scroll)
        addSpecialRow([
            ("ABC", .emoji),
            ("🌐", .action),
            ("space", .space),
            ("⌫", .delete),
            (currentReturnTitle(), .returnKey)
        ])
    }

    private func addEmojiCategoryRow() {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .fill
        row.distribution = .fillEqually
        row.spacing = 1
        let recentButton = UIButton(type: .system)
        recentButton.tag = 0
        recentButton.setTitle("🕘", for: .normal)
        recentButton.titleLabel?.font = .systemFont(ofSize: 16)
        recentButton.setTitleColor(KeyboardPalette.text, for: .normal)
        recentButton.backgroundColor = selectedEmojiCategory == 0 ? KeyboardPalette.key : .clear
        recentButton.layer.cornerRadius = 6
        recentButton.accessibilityLabel = "Recent emoji"
        recentButton.addTarget(self, action: #selector(emojiCategoryPressed(_:)), for: .touchUpInside)
        row.addArrangedSubview(recentButton)
        for (index, category) in KeyboardEmojiCatalog.categories.enumerated() {
            let button = UIButton(type: .system)
            button.tag = index + 1
            button.setTitle(category.icon, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 16)
            button.setTitleColor(KeyboardPalette.text, for: .normal)
            button.backgroundColor = index + 1 == selectedEmojiCategory ? KeyboardPalette.key : .clear
            button.layer.cornerRadius = 6
            button.accessibilityLabel = category.name
            button.addTarget(self, action: #selector(emojiCategoryPressed(_:)), for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        row.heightAnchor.constraint(equalToConstant: 36).isActive = true
        stack.addArrangedSubview(row)
    }

    private func makeEmojiButton(_ emoji: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(emoji, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 26)
        button.accessibilityLabel = emoji
        button.addTarget(self, action: #selector(emojiPressed(_:)), for: .touchUpInside)
        return button
    }

    @objc private func emojiCategoryPressed(_ sender: UIButton) {
        selectedEmojiCategory = sender.tag
        rebuildKeys()
    }

    @objc private func emojiPressed(_ sender: UIButton) {
        guard let emoji = sender.title(for: .normal) else { return }
        textDocumentProxy.insertText(emoji)
        recentEmojis.removeAll { $0 == emoji }
        recentEmojis.insert(emoji, at: 0)
        recentEmojis = Array(recentEmojis.prefix(40))
        UserDefaults.standard.set(recentEmojis, forKey: "CrimsonKeys.recentEmojis")
        if selectedEmojiCategory == 0 { rebuildKeys() }
    }

    private enum KeyKind: String { case letter, shift, delete, mode, action, space, returnKey, suggestion, emoji }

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
        if kind == .letter { installGlideTyping(on: button) }
        if kind == .delete {
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDeleteLongPress(_:)))
            longPress.minimumPressDuration = 0.35
            longPress.cancelsTouchesInView = true
            button.addGestureRecognizer(longPress)
        }
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        if kind == .letter || kind == .space || kind == .suggestion { button.setContentHuggingPriority(.defaultLow, for: .horizontal) }
        keyButtons.append(button)
        return button
    }

    private func background(for kind: KeyKind) -> UIColor {
        switch kind {
        case .letter, .space: return KeyboardPalette.key
        case .returnKey: return KeyboardPalette.accessory
        case .suggestion: return KeyboardPalette.background.withAlphaComponent(0.01)
        case .shift, .delete, .mode, .action, .emoji: return UIColor(red: 0.25, green: 0.008, blue: 0.045, alpha: 1)
        }
    }

    private func color(for kind: KeyKind) -> UIColor {
        switch kind {
        case .letter, .space: return KeyboardPalette.text
        case .suggestion: return KeyboardPalette.muted
        case .returnKey, .shift, .delete, .mode, .action, .emoji: return KeyboardPalette.accent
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
        case .emoji: return isEmojiMode ? "Return to keyboard" : "Emoji keyboard"
        case .suggestion, .letter: return title
        }
    }

    @objc private func handleDeleteLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            textDocumentProxy.deleteBackward()
            refreshSuggestions()
            updateSuggestionButtons()
            let timer = Timer(timeInterval: KeyboardInteractionTiming.deleteRepeatInterval, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
            }
            deleteRepeatTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .ended, .cancelled, .failed:
            deleteRepeatTimer?.invalidate()
            deleteRepeatTimer = nil
        default:
            break
        }
    }

    deinit {
        deleteRepeatTimer?.invalidate()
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
            scheduleSuggestionRefresh()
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
            refreshSuggestions()
            rebuildKeys()
        case .space:
            insertWordBoundary(" ")
            scheduleSuggestionRefresh()
        case .returnKey:
            insertWordBoundary("\n")
            scheduleSuggestionRefresh()
        case .action:
            if title == "🌐" { advanceToNextInputMode() }
        case .suggestion:
            if !title.isEmpty { acceptSuggestion(title) }
        case .emoji:
            isEmojiMode.toggle()
            selectedEmojiCategory = 1
            if !isEmojiMode { refreshSuggestions() }
            rebuildKeys()
        case .letter:
            if title.first?.isLetter == true {
                textDocumentProxy.insertText(title)
                consumeOneShotShift()
            } else {
                insertWordBoundary(title)
            }
            scheduleSuggestionRefresh()
        }
    }

    private func installGlideTyping(on button: UIButton) {
        let gesture = KeyboardGlideGestureRecognizer(target: self, action: #selector(handleGlideTyping(_:)))
        gesture.keyAtPoint = { [weak self, weak button] localPoint in
            guard let self, let button else { return nil }
            return self.letterKey(at: button.convert(localPoint, to: self.view))
        }
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        button.addGestureRecognizer(gesture)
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
        scheduleSuggestionRefresh()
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

    private func acceptSuggestion(_ suggestion: String) {
        let prefix = currentWordPrefix()
        if !prefix.isEmpty {
            for _ in prefix { textDocumentProxy.deleteBackward() }
        }
        let output: String
        if isShiftLocked || (!prefix.isEmpty && prefix == prefix.uppercased()) {
            output = suggestion.uppercased()
        } else if isUppercase || prefix.first?.isUppercase == true {
            output = suggestion.prefix(1).uppercased() + String(suggestion.dropFirst())
        } else {
            output = suggestion
        }
        textDocumentProxy.insertText(output + " ")
        consumeOneShotShift()
        scheduleSuggestionRefresh()
    }

    private func scheduleSuggestionRefresh() {
        suggestionRefreshTask?.cancel()
        suggestionRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: KeyboardInteractionTiming.suggestionRefreshDelayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.refreshSuggestions()
            self.updateSuggestionButtons()
        }
    }

    private func refreshSuggestions() {
        let keyboardType = textDocumentProxy.keyboardType
        guard keyboardType == .default || keyboardType == .asciiCapable else {
            suggestions = []
            return
        }
        let context = textDocumentProxy.documentContextBeforeInput ?? ""
        let prefix = currentWordPrefix(in: context)
        let previous = previousWord(in: context, currentPrefix: prefix)
        var next = glideDecoder.suggestions(for: prefix, previousWord: previous, limit: 3)
        suggestions = Array(next.prefix(3))
    }

    private func currentWordPrefix() -> String {
        currentWordPrefix(in: textDocumentProxy.documentContextBeforeInput ?? "")
    }

    private func currentWordPrefix(in context: String) -> String {
        guard let last = context.last, last.isLetter || last == "'" || last == "’" else { return "" }
        return String(context.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
    }

    private func previousWord(in context: String, currentPrefix: String) -> String? {
        let words = context.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).map(String.init)
        let candidates = currentPrefix.isEmpty ? words : Array(words.dropLast())
        return candidates.last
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
    private let recognitionDistance: CGFloat = 22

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
            guard GlideWordDecoder.crossesGlideThreshold(from: startPoint, to: point, threshold: recognitionDistance) else { return }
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
