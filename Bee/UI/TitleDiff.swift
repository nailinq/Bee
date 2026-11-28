/// 同一应用多个窗口的标题去重（纯逻辑）：找出所有标题共同的开头和结尾，
/// 界面上把共同部分弱化、突出不同的部分。
///
/// 例：「main.swift — Bee」「README.md — Bee」→ 共同结尾「 — Bee」，不同部分「main.swift」「README.md」。
/// 切分点只落在分隔符（空格、—、-、| 等）之后 / 之前，避免把一个词拦腰截断。
nonisolated enum TitleDiff {
    struct Parts: Equatable {
        var prefix = ""
        var distinct: String
        var suffix = ""
    }

    private static let separators: Set<Character> = [" ", "—", "–", "-", "|", "·", ":", "/", "•", "_"]

    /// 返回与输入一一对应的切分结果。少于 2 个、或全部相同的标题不切分。
    static func split(_ titles: [String]) -> [Parts] {
        let unsplit = titles.map { Parts(distinct: $0) }
        guard titles.count >= 2, Set(titles).count > 1 else { return unsplit }

        let chars = titles.map(Array.init)
        let minLength = chars.map(\.count).min() ?? 0
        let first = chars[0]

        // 共同开头：逐字比较，再退到最近的分隔符之后。
        var prefix = 0
        while prefix < minLength, chars.allSatisfy({ $0[prefix] == first[prefix] }) { prefix += 1 }
        while prefix > 0, !separators.contains(first[prefix - 1]) { prefix -= 1 }

        // 共同结尾：同理，退到分隔符开始处；不与开头重叠。
        var suffix = 0
        while suffix < minLength - prefix,
              chars.allSatisfy({ $0[$0.count - 1 - suffix] == first[first.count - 1 - suffix] }) {
            suffix += 1
        }
        while suffix > 0, !separators.contains(first[first.count - suffix]) { suffix -= 1 }

        guard prefix > 0 || suffix > 0 else { return unsplit }
        return chars.map { c in
            let middle = String(c[prefix..<(c.count - suffix)])
            // 某个标题去掉共同部分后只剩分隔符或空白：这个标题不切分，原样显示。
            guard middle.contains(where: { !separators.contains($0) }) else { return Parts(distinct: String(c)) }
            return Parts(prefix: String(c[..<prefix]), distinct: middle, suffix: String(c[(c.count - suffix)...]))
        }
    }
}
