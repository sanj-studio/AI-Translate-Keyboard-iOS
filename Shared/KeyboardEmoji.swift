import Foundation

/// Curated Unicode emoji that ship with the OS keyboard fonts. Spaces are
/// delimiters, so ZWJ sequences, modifiers and regional pairs stay intact.
enum KeyboardEmoji {
    struct Category: Identifiable {
        let id: String
        let title: String
        let values: [String]

        init(_ id: String, _ title: String, _ values: String) {
            self.id = id
            self.title = title
            self.values = values.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    static let categories = [
        Category("faces", "笑脸与情绪", """
        😀 😃 😄 😁 😆 😅 😂 🤣 🥲 ☺️ 😊 😇 🙂 🙃 😉 😌 😍 🥰 😘 😗 😙 😚 😋 😛 😜 🤪 😝 🤑 🤗 🤭 🫢 🤫 🤔 🫡 🤐 🤨 😐 😑 😶 🫥 😏 😒 🙄 😬 🤥 😮 😯 😲 😳 🥺 🥹 😦 😧 😨 😰 😥 😢 😭 😱 😖 😣 😞 😓 😩 😫 🥱 😤 😠 😡 🤬 😈 👿 💀 💩 🤡 👻 👽 🤖 😺 😸 😹 😻 😼 😽 🙀 😿 😾 😴 🤤 😪 😵‍💫 🥴 🤢 🤮 🤧 😷 🤒 🤕 🥵 🥶 🥸 😎 🤓 🧐 🤩 🥳
        """),
        Category("people", "人物与手势", """
        👋 🤚 🖐️ ✋ 🖖 👌 🤌 🤏 ✌️ 🤞 🤟 🤘 🤙 👈 👉 👆 👇 ☝️ 👍 👍🏻 👍🏼 👍🏽 👍🏾 👍🏿 👎 ✊ 👊 🤛 🤜 👏 🙌 🫶 👐 🤲 🤝 🙏 🙏🏽 ✍️ 💅 🤳 💪 🦾 🦵 🦶 👂 👀 👁️ 👄 🫦 🧠 👶 🧒 👦 👧 🧑 👩 👨 🧓 👵 👴 🙋 🙆 🙅 🤷 🤷‍♀️ 🤷‍♂️ 🤦 🤦‍♀️ 🙇 💁 🧏 👮 🧑‍🍳 👩‍💻 👨‍💻 🧑‍🎨 👩‍⚕️ 👨‍🚀 🧑‍🚒 🥷 👸 🤴 🧕 🤰 🧘 🕺 💃 🧍 🚶 🏃 👫 🫂 👩‍👩‍👦 👨‍👩‍👧‍👦
        """),
        Category("symbols", "爱心与符号", """
        ❤️ 🩷 🧡 💛 💚 💙 🩵 💜 🤎 🖤 🩶 🤍 💔 ❤️‍🔥 ❤️‍🩹 ❣️ 💕 💞 💓 💗 💖 💘 💝 💟 ☮️ ✝️ ☪️ ☯️ 🕉️ ☸️ ✨ 💫 💥 💯 ✅ ☑️ ✔️ ❎ ❌ ⭕ 🚫 ⚠️ ⛔ 🚸 ♻️ 🔞 🆘 🆗 🆕 🆒 🆓 ❓ ❔ ❗ ❕ ‼️ ⁉️ ➕ ➖ ✖️ ➗ ♾️ 🔴 🟠 🟡 🟢 🔵 🟣 ⚫ ⚪ 🟦 🟩 🔶 🔷 🎵 🎶 🔥 💢 💤 💬 💭 🔔 🔕 ⬆️ ➡️ ⬇️ ⬅️ 🔄 ▶️ ⏸️ 1️⃣ 2️⃣ 3️⃣
        """),
        Category("nature", "动物与自然", """
        🐶 🐱 🐭 🐹 🐰 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🙈 🙉 🙊 🐒 🐔 🐧 🐦 🐤 🐣 🐥 🦆 🦉 🦅 🦜 🦩 🦚 🦢 🐺 🐗 🐴 🦄 🐝 🦋 🐛 🐌 🐞 🐜 🦟 🕷️ 🦂 🐢 🐍 🦎 🦖 🦕 🐙 🦑 🦐 🦀 🐠 🐟 🐡 🐬 🐳 🦈 🦭 🐊 🦓 🐘 🦒 🦘 🦥 🦦 🦔 🐿️ 🐈 🐕 🐾 🐉 🌵 🎄 🌲 🌳 🌴 🌱 🌿 ☘️ 🍀 🍃 🍂 🍁 🍄 🐚 💐 🌷 🌹 🥀 🌺 🌸 🌼 🌻 🪷 🌞 🌝 🌙 ⭐ 🌟 ☀️ ⛅ ☁️ 🌧️ ⛈️ ❄️ ⛄ ☃️ 🌪️ 🌈 ☔ 💧 🌊 🌍 🌎 🌏 🪐
        """),
        Category("food", "食物与饮料", """
        🍏 🍎 🍐 🍊 🍋 🍌 🍉 🍇 🍓 🫐 🍈 🍒 🍑 🥭 🍍 🥥 🥝 🍅 🍆 🥑 🥦 🥬 🥒 🌶️ 🫑 🌽 🥕 🧄 🧅 🥔 🍠 🥐 🥯 🍞 🥖 🧀 🥚 🍳 🧈 🥞 🧇 🥓 🥩 🍗 🍖 🌭 🍔 🍟 🍕 🥪 🥙 🌮 🌯 🥗 🥘 🍝 🍜 🍲 🍛 🍣 🍱 🥟 🦪 🍤 🍙 🍚 🍢 🍥 🍡 🥠 🍦 🍧 🍨 🍩 🍪 🎂 🍰 🧁 🥧 🍫 🍬 🍭 🍮 🍯 🍼 🥛 ☕️ 🍵 🧃 🧋 🥤 🍶 🍺 🍻 🥂 🍷 🥃 🍸 🍹 🧉 🧊 🫖 🍽️ 🍴 🥄 🥢
        """),
        Category("activities", "运动与娱乐", """
        ⚽️ 🏀 🏈 ⚾️ 🥎 🎾 🏐 🏉 🥏 🎱 🪀 🏓 🏸 🥊 🥋 🏒 🏑 🥍 🏏 🥅 ⛳ 🏹 🎣 🤿 🥽 🛹 🛼 🛷 ⛸️ 🎿 🏂 🏋️ 🤸 🤾 🏌️ 🏇 🧗 🚴 🏊 🤽 🏄 🚣 🏆 🥇 🥈 🥉 🎖️ 🏅 🎫 🎟️ 🎪 🤹 🎭 🎨 🎬 🎤 🎧 🎼 🎹 🥁 🎷 🎺 🎸 🎻 🎲 ♟️ 🎯 🎳 🎮 🕹️ 🧩 🎉 🎊 🎈 🪅 🪄
        """),
        Category("travel", "交通与旅行", """
        🚗 🚕 🚙 🚌 🚎 🏎️ 🚓 🚑 🚒 🚐 🚚 🚛 🚜 🛻 🏍️ 🛵 🚲 🛴 🚨 🚔 🚍 🚘 🚖 🚡 🚠 🚟 🚃 🚋 🚞 🚝 🚄 🚅 🚈 🚂 🚆 🚇 🚊 🚉 ✈️ 🛫 🛬 🛩️ 💺 🚁 🚀 🛸 🛶 ⛵ 🚤 🛥️ 🛳️ ⛴️ 🚢 ⚓ 🛟 ⛽ 🚧 🚦 🚥 🛣️ 🛤️ 🗺️ 🧭 🗿 🗽 🗼 🏰 🏯 🏟️ 🎡 🎢 🎠 ⛲ ⛱️ 🏖️ 🏝️ 🏜️ 🌋 ⛰️ 🏔️ 🏕️ ⛺ 🏠 🏡 🏢 🏥 🏦 🏨 🏪 🏫 🏬 🏛️ ⛪ 🕌 🛕 🕍 🕋 🌁 🌃 🏙️ 🌅 🌆 🌇 🌉
        """),
        Category("objects", "物品与工具", """
        ⌚ 📱 📲 💻 ⌨️ 🖥️ 🖨️ 🖱️ 💽 💾 💿 📷 📸 📹 🎥 📺 📻 🎙️ ⏱️ ⏰ 🕰️ ⌛ ⏳ 📡 🔋 🔌 💡 🔦 🕯️ 🧯 🛢️ 💸 💵 💴 💶 💷 💰 💳 💎 ⚖️ 🧰 🔧 🔨 🛠️ 🪛 🔩 ⚙️ 🧲 🪜 🪚 🧱 🧪 🧫 🧬 🔬 🔭 💊 💉 🩹 🩺 🧴 🧹 🧺 🧻 🪣 🧼 🧽 🛁 🚿 🚽 🪥 🛏️ 🛋️ 🪑 🚪 🔑 🗝️ 🔒 🔓 🪪 🎁 🛍️ 🎒 🧳 👓 🕶️ 👑 🧢 🧣 🧤 🧥 👕 👖 👗 👟 👠 💍 💄 ☂️ 📚 📖 📌 📍 🖇️ 📎 ✂️ 🗂️ 📅 📆 📋 📁 📦 ✉️ 💌 📮 📬 📝 ✏️ 🖊️
        """),
        Category("flags", "旗帜及其他", """
        🏁 🚩 🎌 🏴 🏳️ 🏳️‍🌈 🏳️‍⚧️ 🏴‍☠️ 🇨🇳 🇹🇭 🇺🇸 🇬🇧 🇦🇺 🇨🇦 🇳🇿 🇯🇵 🇰🇷 🇻🇳 🇮🇩 🇲🇾 🇸🇬 🇵🇭 🇮🇳 🇰🇭 🇱🇦 🇲🇲 🇧🇩 🇳🇵 🇵🇰 🇱🇰 🇫🇷 🇩🇪 🇮🇹 🇪🇸 🇵🇹 🇳🇱 🇧🇪 🇨🇭 🇦🇹 🇸🇪 🇳🇴 🇩🇰 🇫🇮 🇮🇪 🇵🇱 🇨🇿 🇬🇷 🇺🇦 🇷🇴 🇪🇺 🇹🇷 🇧🇷 🇲🇽 🇦🇷 🇨🇱 🇵🇪 🇨🇴 🇪🇬 🇿🇦 🇲🇦 🇦🇪 🇸🇦 🇶🇦 🇰🇪
        """)
    ]
    static let known = Set(categories.flatMap(\.values))
}

struct EmojiHistory {
    struct Use: Codable {
        var count: Int
        var lastSelected: Date
    }

    struct Snapshot: Codable {
        var version = 1
        var entries: [String: Use] = [:]

        var recent: [String] {
            guard version == 1 else { return [] }
            return entries.filter { KeyboardEmoji.known.contains($0.key) }.sorted {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                if $0.value.lastSelected != $1.value.lastSelected { return $0.value.lastSelected > $1.value.lastSelected }
                return $0.key < $1.key
            }.map(\.key)
        }
    }

    private let storage: KeyboardUsageFile<Snapshot>
    static let limit = 32

    init(directory: URL) {
        storage = .init(url: directory.appendingPathComponent("emoji-recents.json"), maxBytes: 8192)
    }

    func recent() -> [String] { (try? storage.load())?.recent ?? [] }

    func record(_ emoji: String, at now: Date) -> [String]? {
        guard KeyboardEmoji.known.contains(emoji) else { return nil }
        return (try? storage.change(default: Snapshot()) { value in
            guard value.version == 1 else { return false }
            let prior = value.entries[emoji]?.count ?? 0
            value.entries[emoji] = .init(count: min(prior, 999) + 1, lastSelected: now)
            if value.entries.count > Self.limit, let oldest = value.entries.filter({ $0.key != emoji }).min(by: {
                $0.value.lastSelected < $1.value.lastSelected
            }) {
                value.entries.removeValue(forKey: oldest.key)
            }
            return true
        })?.recent
    }
}
