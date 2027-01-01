import Foundation

/// 角标分配器（纯逻辑，不依赖系统 API）。
///
/// 规则（见 docs/FEATURES.md §3）：
/// - 定位键 = 26 个字母去掉动作键 `p w q f m h`，共 20 个。
/// - 角标按窗口分配，窗口存活期间不变：只给还没有角标的窗口分配，已有的不动。
/// - 先用单字母；窗口多时取出部分字母作「前缀」，前缀 + 任一定位键组成双字母角标。
///   一个字母要么是单字母角标，要么是前缀，不能两者兼任，所以输入时无需超时判断。
/// - 前缀数量带滞后：超过 18 个窗口才启用，降到 15 个及以下才取消，避免在临界值附近反复重排。
/// - 助记：优先用应用名各单词首字母（中文转拼音），再用名字里的其他字母，最后按手感顺序取空闲键。
nonisolated struct HintAssigner {
    typealias ID = UInt32

    static let actionKeys: Set<Character> = ["p", "w", "q", "f", "m", "h"]
    /// 定位键，按「好按程度」排序：主行优先。
    static let keys: [Character] = Array("asdjklgeriountcvxzyb")
    private static let keySet = Set(keys)

    static let enablePrefixesAbove = 18
    static let disablePrefixesAtOrBelow = 15
    /// 计算前缀数量时额外预留的空位，给面板打开期间新出现的窗口。
    static let reserve = 2

    /// 是否用应用名首字母助记；关闭后按固定的手感顺序分配。
    var useMnemonic = false

    /// 当前作为前缀的字母（按启用顺序）。
    private(set) var prefixes: [Character] = []
    private(set) var hintByID: [ID: String] = [:]
    private var idByHint: [String: ID] = [:]

    func hint(for id: ID) -> String? { hintByID[id] }
    func id(for hint: String) -> ID? { idByHint[hint] }
    func isPrefix(_ c: Character) -> Bool { prefixes.contains(c) }

    /// 会话（面板打开）开始时调用：释放已关闭窗口的角标、按窗口数调整前缀、给新窗口分配。
    /// `items` 按最近使用排序（越靠前越常用）。
    mutating func beginSession(_ items: [(id: ID, name: String)]) {
        prune(keeping: Set(items.map(\.id)))
        adjustPrefixes(windowCount: items.count, recency: items.map(\.id))
        assignNew(items)
    }

    /// 会话中调用：只给还没有角标的窗口分配，不改动已有角标和前缀，也不回收任何角标。
    mutating func assignNew(_ items: [(id: ID, name: String)]) {
        for item in items where hintByID[item.id] == nil {
            let candidates = useMnemonic ? Self.candidates(for: item.name) : Self.keys
            if let single = candidates.first(where: { !isPrefix($0) && idByHint[String($0)] == nil }) {
                set(String(single), for: item.id)
                continue
            }
            // 双字母：前缀和第二个字母都按助记顺序挑（candidates 覆盖全部定位键）。
            search: for first in candidates where isPrefix(first) {
                for second in candidates {
                    let hint = String([first, second])
                    if idByHint[hint] == nil {
                        set(hint, for: item.id)
                        break search
                    }
                }
            }
        }
    }

    /// n 个窗口需要几个前缀：s 个单字母 + k 个前缀 × 20 ≥ n + 预留，取最小的 k。
    static func prefixCount(forWindowCount n: Int) -> Int {
        guard n > enablePrefixesAbove else { return 0 }
        let needed = n + reserve
        for k in 1...keys.count where (keys.count - k) + k * keys.count >= needed {
            return k
        }
        return keys.count
    }

    /// 某个应用名的候选字母，按优先级排列，覆盖全部 20 个定位键。
    static func candidates(for name: String) -> [Character] {
        let latin = (name.applyingTransform(.toLatin, reverse: false) ?? name)
            .applyingTransform(.stripDiacritics, reverse: false) ?? name
        let words = latin.lowercased().split { !$0.isLetter }

        var result: [Character] = []
        var seen = Set<Character>()
        func add(_ c: Character) {
            if keySet.contains(c), seen.insert(c).inserted { result.append(c) }
        }
        words.compactMap(\.first).forEach(add)   // 各单词首字母：「微信」→ wei xin → w(动作键,跳过) x
        words.joined().forEach(add)              // 名字里的其他字母
        keys.forEach(add)                        // 兜底：任意空闲键
        return result
    }

    // MARK: - 内部

    private mutating func set(_ hint: String, for id: ID) {
        hintByID[id] = hint
        idByHint[hint] = id
    }

    private mutating func remove(_ id: ID) {
        if let hint = hintByID.removeValue(forKey: id) { idByHint[hint] = nil }
    }

    private mutating func prune(keeping live: Set<ID>) {
        for id in hintByID.keys where !live.contains(id) { remove(id) }
    }

    private mutating func adjustPrefixes(windowCount n: Int, recency: [ID]) {
        var target = Self.prefixCount(forWindowCount: n)
        if target < prefixes.count, n > Self.disablePrefixesAtOrBelow {
            target = prefixes.count   // 滞后：窗口数没降够，保留现有前缀
        }

        // 减少前缀：用到它的双字母角标作废，稍后重新分配。
        while prefixes.count > target {
            let prefix = prefixes.removeLast()
            for (id, hint) in hintByID where hint.count == 2 && hint.first == prefix { remove(id) }
        }

        // 增加前缀：优先用空闲字母（从手感最差的开始）；没有空闲的，就收回最久没用的窗口的单字母。
        while prefixes.count < target {
            if let free = Self.keys.reversed().first(where: { !isPrefix($0) && idByHint[String($0)] == nil }) {
                prefixes.append(free)
                continue
            }
            guard let holder = recency.reversed().first(where: { hintByID[$0]?.count == 1 }),
                  let letter = hintByID[holder]?.first
            else { break }
            remove(holder)
            prefixes.append(letter)
        }
    }
}
