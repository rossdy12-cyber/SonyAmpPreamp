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
            textDocumentProxy.insertText(" ")
        case .returnKey:
            textDocumentProxy.insertText("\n")
        case .action:
            if title == "🌐" { advanceToNextInputMode() }
        case .suggestion:
            break
        case .letter:
            textDocumentProxy.insertText(title)
            if isUppercase && !isShiftLocked && !isNumbers {
                isUppercase = false
                rebuildKeys()
            }
        }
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
