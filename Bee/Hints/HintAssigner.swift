import Foundation

/// 角标分配器（纯逻辑，不依赖系统 API）。
///
/// 规则（见 docs/FEATURES.md §3）：
/// - 定位键 = 26 个字母去掉动作键 `p w q f m h`，共 20 个。
/// - 角标按窗口分配，窗口存活期间不变：只给还没有角标的窗口分配，已有的不动。
/// - 助记：优先用应用名各单词首字母（中文转拼音），再用名字里的其他字母，最后按手感顺序取空闲键。
/// - M1 只分配单字母；超过 20 个窗口时，多出的窗口暂时没有角标（M2 引入双字母）。
nonisolated struct HintAssigner {
    typealias ID = UInt32

    static let actionKeys: Set<Character> = ["p", "w", "q", "f", "m", "h"]
    /// 定位键，按「好按程度」排序：主行优先。
    static let keys: [Character] = Array("asdjklgeriountcvxzyb")
    private static let keySet = Set(keys)

    private(set) var hintByID: [ID: Character] = [:]
    private var idByHint: [Character: ID] = [:]

    func hint(for id: ID) -> Character? { hintByID[id] }
    func id(for hint: Character) -> ID? { idByHint[hint] }

    /// 释放已不存在窗口的角标。只在面板打开时（会话开始）调用；会话中不回收。
    mutating func prune(keeping live: Set<ID>) {
        for (id, hint) in hintByID where !live.contains(id) {
            hintByID[id] = nil
            idByHint[hint] = nil
        }
    }

    /// 按传入顺序（优先级）给还没有角标的窗口分配角标。
    mutating func assign(_ items: [(id: ID, name: String)]) {
        for item in items where hintByID[item.id] == nil {
            guard let key = Self.candidates(for: item.name).first(where: { idByHint[$0] == nil }) else { continue }
            hintByID[item.id] = key
            idByHint[key] = item.id
        }
    }

    /// 某个应用名的候选角标，按优先级排列，覆盖全部 20 个定位键。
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
}
