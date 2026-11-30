import Foundation

struct KeyboardEmojiCategory {
    let name: String
    let icon: String
    let emojis: [String]
}

enum KeyboardEmojiCatalog {
    static let recentCategory = "Recent"
    static let categories: [KeyboardEmojiCategory] = loadCategories()
    static let defaultRecents = words("😂 ❤️ 😍 🙏 😊 😭 🥰 👍 ✨ 🎉 😎 🤔 😅 🔥 💯 🥹 🫶 ❤️‍🔥")

    static func words(_ value: String) -> [String] {
        value.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func loadCategories() -> [KeyboardEmojiCategory] {
        guard let url = Bundle.main.url(forResource: "emoji_by_group", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return fallbackCategories
        }
        let icons = [
            "Smileys & Emotion": "😀",
            "People & Body": "👋",
            "Animals & Nature": "🐻",
            "Food & Drink": "🍔",
            "Travel & Places": "🚗",
            "Activities": "⚽",
            "Objects": "💡",
            "Symbols": "❤️",
            "Flags": "🏳️"
        ]
        return groups.compactMap { group in
            guard let name = group["name"] as? String,
                  let entries = group["emojis"] as? [[String: Any]] else { return nil }
            let emojis = entries.compactMap { $0["emoji"] as? String }
            guard !emojis.isEmpty else { return nil }
            return KeyboardEmojiCategory(name: name, icon: icons[name] ?? "😀", emojis: emojis)
        }
    }

    private static let fallbackCategories: [KeyboardEmojiCategory] = [
        KeyboardEmojiCategory(name: "Smileys & Emotion", icon: "😀", emojis: words("😀 😃 😄 😁 😆 😅 😂 🤣 🥲 😊 😇 🙂 😉 😍 🥰 😘 😋 🤔 😐 😏 😒 🙄 😬 😔 😪 😴 😷 🤒 🤕 🤢 🤮 🥵 🥶 😵 🤯 🥳 😎 🤓 😕 🙁 ☹️ 😮 😲 😳 🥺 😢 😭 😱 😣 😞 😩 🥱 😤 😡 😈 👿 💀 💩 🤡 👻 👽 🤖 🎃 🫶 ❤️ 🧡 💛 💚 💙 💜 🤎 🖤 🤍 💔 ❤️‍🔥 ❤️‍🩹 💯 💢 💥 💫 💦 💨 💤 💬 💭")),
        KeyboardEmojiCategory(name: "People & Body", icon: "👋", emojis: words("👋 ✋ 🖖 👌 🤌 ✌️ 🤞 🤟 🤘 🤙 👈 👉 👆 👇 ☝️ 👍 👎 ✊ 👊 👏 🙌 🙏 💪 🦵 🦶 👂 👃 🧠 👀 👁️ 👅 👄 👶 🧒 👦 👧 🧑 👨 👩 🧓 👴 👵 🙅 🙆 💁 🙋 🤦 🤷 🫂 👮 🕵️ 👷 🥷 🧙 🧚 🧛 🧜 🧝 🧟 🚶 🏃 💃 🕺 🧘 🛀")),
        KeyboardEmojiCategory(name: "Animals & Nature", icon: "🐻", emojis: words("🐵 🐒 🐶 🐕 🐺 🦊 🐱 🐈 🦁 🐯 🐴 🦄 🦓 🦌 🐮 🐷 🐽 🐑 🐐 🐪 🦒 🐘 🦣 🐭 🐹 🐰 🐇 🐿️ 🦔 🐻 🐨 🐼 🦥 🦦 🦘 🐔 🐣 🐤 🐥 🐦 🐧 🕊️ 🦅 🦆 🦢 🦉 🦩 🦚 🦜 🐸 🐊 🐢 🦎 🐍 🐲 🐉 🦕 🦖 🐳 🐋 🐬 🦭 🐟 🐠 🐡 🦈 🐙 🐚 🦀 🦞 🦐 🦑 🦋 🐛 🐜 🐝 🐞 🕷️ 🌸 💐 🌷 🌹 🌺 🌻 🌱 🪴 🌲 🌳 🌴 🌵 🌾 🌿 🍀 🍁 🍂 🍄")),
        KeyboardEmojiCategory(name: "Food & Drink", icon: "🍔", emojis: words("🍇 🍈 🍉 🍊 🍋 🍌 🍍 🥭 🍎 🍏 🍐 🍑 🍒 🍓 🫐 🥝 🍅 🫒 🥥 🥑 🍆 🥔 🥕 🌽 🌶️ 🫑 🥒 🥬 🥦 🧄 🧅 🥜 🌰 🍞 🥐 🥖 🥨 🥯 🥞 🧇 🧀 🍖 🍗 🥩 🥓 🍔 🍟 🍕 🌭 🥪 🌮 🌯 🥙 🧆 🥚 🍳 🍲 🥣 🥗 🍿 🍱 🍚 🍛 🍜 🍝 🍣 🍤 🥟 🍦 🍧 🍨 🍩 🍪 🎂 🍰 🧁 🥧 🍫 🍬 🍭 🍯 🍼 🥛 ☕ 🍵 🍷 🍸 🍹 🍺 🥂 🥃 🥤 🧋 🧊")),
        KeyboardEmojiCategory(name: "Travel & Places", icon: "🚗", emojis: words("🌍 🌎 🌏 🗺️ 🏔️ ⛰️ 🌋 🏕️ 🏖️ 🏜️ 🏝️ 🏞️ 🏟️ 🏛️ 🏗️ 🏘️ 🏚️ 🏠 🏡 🏢 🏥 🏦 🏨 🏫 🏭 🏯 🏰 ⛪ 🕌 🛕 🕍 🗼 🗽 🌃 🏙️ 🌄 🌅 🌆 🌉 🚂 🚄 🚆 🚇 🚌 🚑 🚒 🚓 🚕 🚗 🚙 🚚 🚛 🏎️ 🏍️ 🛵 🚲 🛴 🚏 ⛽ 🚦 🚧 ⚓ ⛵ 🛶 🚤 🚢 ✈️ 🛫 🛬 🚁 🚀 🛸")),
        KeyboardEmojiCategory(name: "Activities", icon: "⚽", emojis: words("🎃 🎄 🎆 🎇 ✨ 🎈 🎉 🎊 🎁 🏆 🏅 🥇 🥈 🥉 ⚽ ⚾ 🥎 🏀 🏐 🏈 🏉 🎾 🎳 🏏 🏒 🏓 🏸 🥊 🥋 ⛳ 🎣 🎽 🎿 🛷 🎯 🎱 🔮 🎮 🕹️ 🎰 🎲 🧩 🧸 🪩 🃏 🎭 🖼️ 🎨 🧵 🧶")),
        KeyboardEmojiCategory(name: "Objects", icon: "💡", emojis: words("👓 🕶️ 🥽 👕 👖 🧣 🧤 🧥 🧦 👗 👘 👛 👜 🎒 👞 👟 🥾 👠 👢 👑 🎩 🎓 🧢 💄 💍 💎 🔇 🔈 🔉 🔊 🔔 🎵 🎶 🎤 🎧 📱 ☎️ 📞 🔋 🔌 💻 🖥️ 🖨️ ⌨️ 🖱️ 💾 💿 📷 📺 🔍 🔦 📔 📕 📖 📚 📰 📅 📆 📎 ✂️ 💰 💵 💶 💷 💸 💳 ✉️ 📦 🔒 🔓 🔑 🔨 🪓 ⚒️ 🛠️ 🗡️ ⚔️ 🛡️ 🔧 🔩 ⚙️ 🧰 🧲 🧪 🔬 💉 💊 🩹 🩺 🛏️ 🛋️ 🪑 🚿 🛁 🧼 🧹 🧺 🧻 🧯")),
        KeyboardEmojiCategory(name: "Symbols", icon: "❤️", emojis: words("❤️ 🧡 💛 💚 💙 💜 🖤 🤍 🤎 💔 ❤️‍🔥 ❤️‍🩹 ❣️ 💕 💞 💓 💗 💖 💘 💝 💟 ☮️ ✝️ ☪️ 🕉️ ☸️ ✡️ 🔯 ☯️ ⛎ ♈ ♉ ♊ ♋ ♌ ♍ ♎ ♏ ♐ ♑ ♒ ♓ ⚛️ ☢️ ☣️ ❌ ⭕ 🛑 ⛔ 🚫 💯 ❗ ❓ ‼️ ⁉️ ⚠️ ♻️ ✅ 🆗 🆒 🆕 🔟")),
        KeyboardEmojiCategory(name: "Flags", icon: "🏳️", emojis: words("🏁 🚩 🏴 🏳️ 🏳️‍🌈 🏳️‍⚧️ 🏴‍☠️ 🇺🇸 🇨🇦 🇬🇧 🇮🇪 🇫🇷 🇩🇪 🇮🇹 🇪🇸 🇵🇹 🇳🇱 🇧🇪 🇨🇭 🇸🇪 🇳🇴 🇩🇰 🇫🇮 🇵🇱 🇺🇦 🇷🇺 🇬🇷 🇹🇷 🇮🇱 🇮🇳 🇨🇳 🇯🇵 🇰🇷 🇦🇺 🇳🇿 🇧🇷 🇲🇽 🇦🇷 🇿🇦 🇺🇳"))
    ]
}
