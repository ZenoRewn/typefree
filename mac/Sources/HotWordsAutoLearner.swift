import Cocoa
import ApplicationServices
#if canImport(VoicePolishCore)
import VoicePolishCore
#endif

extension Notification.Name {
    static let voicePolishTermCorrectionsDidChange = Notification.Name("VoicePolishTermCorrectionsDidChange")
}

/// 术语纠正自动学习：粘贴文字后监控输入框变化，自动提取用户的修正词加入术语纠正
///
/// 安全策略：
/// - 只对比"投递文字"区间内的改动，忽略输入框中其他内容的变化
/// - 只记录短术语替换，不学整段句子
/// - 新旧词长度比例不能差太大（防止误学删除/大段重写）
/// - 纯标点、纯数字变化忽略
/// - 只学读音相近的替换（MishearingCheck）：读音不像的是在改内容，学成全局替换会把以后正确的字改错
/// - 候选 30 天内没再出现就作废，免得偶然的两次改内容凑成一条规则
final class HotWordsAutoLearner {
    private struct StoredTermCorrection {
        let target: String
        var variants: [String]
        var category: String
        var source: String   // "auto" = 自动学习学到；其余视为手动添加
    }

    private struct PendingLearnedCorrection {
        let target: String
        let variant: String
        var count: Int
        var lastSeen: String   // yyyy-MM-dd
    }

    private struct PersistedCorrections {
        let added: [String]
        let pending: [String]
    }

    static let shared = HotWordsAutoLearner()

    private let config = VoicePolishConfig.shared
    private var monitorTimer: Timer?
    private var preparedElement: AXUIElement?
    private var pendingStartWorkItem: DispatchWorkItem?
    private var tracker: DeliveredEditTracker?
    private var scene: SceneCategory = .other
    private var targetElement: AXUIElement?
    private var initialValue: String?
    private var deliveredRange: Range<String.Index>?  // 投递文字在输入框中的位置
    private var monitorStartTime: Date?
    private var lastEditedAt: Date?

    /// 最后一次改动（没改过则从投递算起）之后继续监控多久
    private let monitorDuration: TimeInterval = 60
    /// 一次投递最多监控多久
    private let maxMonitorDuration: TimeInterval = 180

    /// 同一条修正至少出现两次，才正式生效
    private let requiredLearnCount = 2

    /// 候选多少天没再出现就作废
    private let candidateLifetimeDays = 30

    /// 粘贴后如果读不到输入框，直接跳过本次学习，避免后台重试干扰主体验。
    private let startRetryCount = 1
    private let startRetryDelay: TimeInterval = 0.5

    var debugLog: ((String) -> Void)?
    var onLearned: (([String]) -> Void)?
    var onLearningCandidate: (([String]) -> Void)?

    private init() {}

    // MARK: - 开始监控

    func prepareForDelivery() {
        guard AXIsProcessTrusted() else { return }
        preparedElement = getFocusedTextElement()
    }

    func startMonitoring(deliveredText: String, appName: String?) {
        let preparedElement = self.preparedElement
        stopMonitoring()
        self.preparedElement = preparedElement
        scene = SceneCategory.classify(appName: appName)

        guard AXIsProcessTrusted() else {
            debugLog?("AutoLearn: 无辅助功能权限，跳过监控")
            return
        }

        attemptStartMonitoring(deliveredText: deliveredText, attemptsRemaining: startRetryCount)
    }

    private func attemptStartMonitoring(deliveredText: String, attemptsRemaining: Int) {
        let focusedElement = getFocusedTextElement() ?? preparedElement
        guard let focusedElement else {
            retryStartMonitoring(deliveredText: deliveredText, attemptsRemaining: attemptsRemaining, reason: "未找到焦点输入框")
            return
        }

        guard let currentValue = getElementValue(focusedElement) else {
            retryStartMonitoring(deliveredText: deliveredText, attemptsRemaining: attemptsRemaining, reason: "无法读取输入框内容")
            return
        }

        guard let range = currentValue.range(of: deliveredText, options: .backwards) else {
            retryStartMonitoring(deliveredText: deliveredText, attemptsRemaining: attemptsRemaining, reason: "输入框中未找到投递文字")
            return
        }

        self.tracker = DeliveredEditTracker(delivered: deliveredText)
        self.targetElement = focusedElement
        self.initialValue = currentValue
        self.deliveredRange = range
        self.monitorStartTime = Date()

        debugLog?("AutoLearn: 开始监控，投递字数=\(deliveredText.count)")

        monitorTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkForChanges()
        }
    }

    private func retryStartMonitoring(deliveredText: String, attemptsRemaining: Int, reason: String) {
        guard attemptsRemaining > 1 else {
            return
        }

        debugLog?("AutoLearn: \(reason)，稍后重试")

        let workItem = DispatchWorkItem { [weak self] in
            self?.attemptStartMonitoring(deliveredText: deliveredText, attemptsRemaining: attemptsRemaining - 1)
        }
        pendingStartWorkItem?.cancel()
        pendingStartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + startRetryDelay, execute: workItem)
    }

    func stopMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        pendingStartWorkItem?.cancel()
        pendingStartWorkItem = nil
        preparedElement = nil
        tracker = nil
        targetElement = nil
        initialValue = nil
        deliveredRange = nil
        monitorStartTime = nil
        lastEditedAt = nil
    }

    func finalizePendingLearning(reason: String) {
        finishSession(reason: reason)
    }

    /// 手动纠正：对比原始输出和用户修改后的文字，提取术语纠正并保存
    func learnFromManualCorrection(original: String, corrected: String) -> [String] {
        debugLog?("ManualLearn: comparing originalChars=\(original.count), correctedChars=\(corrected.count)")
        // 用户在纠正框里明确教的，不做「读音相近」把关
        let corrections = CorrectionExtractor.corrections(original: original, edited: corrected, requireSoundAlike: false)
        guard !corrections.isEmpty else {
            debugLog?("ManualLearn: no learnable corrections found")
            return []
        }
        _ = saveCorrections(corrections, requireConfirmation: false)
        let descriptions = corrections.map { "\($0.variant) → \($0.target)" }
        debugLog?("ManualLearn: learned count=\(descriptions.count)")
        onLearned?(descriptions)
        return descriptions
    }

    func confirmPendingCorrections(_ descriptions: [String]) -> [String] {
        let corrections = descriptions.compactMap { description -> LearnedCorrection? in
            let parts = description.components(separatedBy: " → ")
            guard parts.count == 2 else { return nil }
            let variant = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let target = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !variant.isEmpty, !target.isEmpty else { return nil }
            return LearnedCorrection(target: target, variant: variant)
        }
        guard !corrections.isEmpty else { return [] }
        return saveCorrections(corrections, requireConfirmation: false).added
    }

    /// 撤销最近学到的术语纠正（按描述匹配，如 "variant → target"）
    func undoLearnedCorrections(_ descriptions: [String]) {
        var entries = loadStoredCorrections(from: config.loadConfig())
        var didChange = false

        for desc in descriptions {
            // Parse "variant → target"
            let parts = desc.components(separatedBy: " → ")
            guard parts.count == 2 else { continue }
            let variant = parts[0].trimmingCharacters(in: .whitespaces)
            let target = parts[1].trimmingCharacters(in: .whitespaces)

            if let entryIndex = entries.firstIndex(where: { $0.target.caseInsensitiveCompare(target) == .orderedSame }) {
                entries[entryIndex].variants.removeAll { $0.caseInsensitiveCompare(variant) == .orderedSame }
                if entries[entryIndex].variants.isEmpty {
                    entries.remove(at: entryIndex)
                }
                didChange = true
                debugLog?("UndoLearn: removed one correction")
            }
        }

        guard didChange else { return }

        let updatedEntries = entries.map { entry in
            [
                "target": entry.target,
                "variants": entry.variants,
                "category": entry.category,
                "source": entry.source
            ]
        }

        config.save(values: ["term_corrections": updatedEntries])
        NotificationCenter.default.post(name: .voicePolishTermCorrectionsDidChange, object: nil)
        debugLog?("UndoLearn: config updated")
    }

    // MARK: - 检测变化

    private func checkForChanges() {
        guard let element = targetElement,
              let initial = initialValue,
              let range = deliveredRange,
              let started = monitorStartTime,
              tracker != nil else {
            stopMonitoring()
            return
        }

        if Date().timeIntervalSince(lastEditedAt ?? started) > monitorDuration
            || Date().timeIntervalSince(started) > maxMonitorDuration {
            finishSession(reason: "timeout")
            return
        }

        if let focusedElement = getFocusedTextElement(),
           !isSameElement(focusedElement, element) {
            finishSession(reason: "focus_changed")
            return
        }

        guard let currentValue = getElementValue(element) else {
            finishSession(reason: "element_unreadable")
            return
        }

        if currentValue == initial { return }

        // 提取投递区间外的"前缀"和"后缀"作为锚点，在新内容中定位被修改的区间
        let prefixAnchor = String(initial[..<range.lowerBound])
        let suffixAnchor = String(initial[range.upperBound...])
        guard let newRange = locateSegment(in: currentValue, prefixAnchor: prefixAnchor, suffixAnchor: suffixAnchor) else {
            finishSession(reason: "anchor_lost")
            return
        }

        // 发送后输入框会清空，或接着出现下一条内容：那不是修改，用最后一次有效的修改定稿
        guard let observation = tracker?.observe(String(currentValue[newRange])), observation != .gone else {
            finishSession(reason: "sent")
            return
        }
        lastEditedAt = Date()
        initialValue = currentValue
        deliveredRange = newRange
    }

    /// 用前后锚点定位修改后的区间
    private func locateSegment(in text: String, prefixAnchor: String, suffixAnchor: String) -> Range<String.Index>? {
        let startIndex: String.Index
        if prefixAnchor.isEmpty {
            startIndex = text.startIndex
        } else if let r = text.range(of: prefixAnchor, options: .backwards) {
            startIndex = r.upperBound
        } else {
            return nil
        }

        let endIndex: String.Index
        if suffixAnchor.isEmpty {
            endIndex = text.endIndex
        } else if let r = text.range(of: suffixAnchor, range: startIndex..<text.endIndex) {
            endIndex = r.lowerBound
        } else {
            return nil
        }

        guard startIndex <= endIndex else { return nil }
        return startIndex..<endIndex
    }

    private let pendingCorrectionsConfigKey = "term_correction_learning_candidates"

    // MARK: - 辅助方法

    /// 一次投递只定稿一次：等用户改完（发送、切换输入框、超时或开始下一次录音）再学。
    /// 中途停顿不算改完，否则后面的修改会漏掉，同一处修改也可能被数两遍。
    private func finishSession(reason: String) {
        guard let tracker = tracker else { return }
        let scene = self.scene
        stopMonitoring()

        // 原样发出也是一次表态，和修改一起计入排版习惯（只存计数，不存文字）
        var habits = EditHabits.load()
        let before = habits
        habits.record(delivered: tracker.delivered, final: tracker.finalText, scene: scene)
        if habits != before { habits.save() }

        guard tracker.wasEdited else {
            debugLog?("AutoLearn: 定稿(\(reason)): 未修改")
            return
        }
        let corrections = CorrectionExtractor.corrections(original: tracker.delivered, edited: tracker.finalText)
        debugLog?("AutoLearn: 定稿(\(reason)): 有修改，beforeChars=\(tracker.delivered.count), afterChars=\(tracker.finalText.count), 听错修正=\(corrections.count)")
        guard !corrections.isEmpty else { return }
        let persisted = saveCorrections(corrections)

        // 安静学习：第一次修改只记成候选（整理时已会参考），不弹任何东西打扰用户。
        // 第二次重复同样的修改、候选被正式采纳（added）后，才弹出可撤销的小提示；正在开始录音时不弹。
        guard !persisted.added.isEmpty, reason != "next_recording" else { return }
        DispatchQueue.main.async { [weak self] in self?.onLearned?(persisted.added) }
    }

    private func isSameElement(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool {
        CFEqual(lhs, rhs)
    }

    private func loadStoredCorrections(from json: [String: Any]) -> [StoredTermCorrection] {
        guard let rawEntries = json["term_corrections"] as? [[String: Any]] else {
            return []
        }

        return rawEntries.compactMap { item in
            guard let target = (item["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !target.isEmpty else {
                return nil
            }

            let variants = item["variants"] as? [String] ?? []
            let cleanedVariants = variants
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.caseInsensitiveCompare(target) != .orderedSame }

            let category = (item["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return StoredTermCorrection(
                target: target,
                variants: cleanedVariants,
                category: category.isEmpty ? "其他" : category,
                source: item["source"] as? String ?? ""
            )
        }
    }

    private func hasVariantConflict(_ variant: String, target: String, in entries: [StoredTermCorrection]) -> Bool {
        let variantKey = variant.lowercased()
        let targetKey = target.lowercased()
        return entries.contains { entry in
            guard entry.target.lowercased() != targetKey else { return false }
            if entry.target.lowercased() == variantKey {
                return true
            }
            return entry.variants.contains(where: { $0.lowercased() == variantKey })
        }
    }

    private func hasExactCorrection(_ correction: LearnedCorrection, in entries: [StoredTermCorrection]) -> Bool {
        let targetKey = correction.target.lowercased()
        let variantKey = correction.variant.lowercased()
        return entries.contains { entry in
            guard entry.target.lowercased() == targetKey else { return false }
            return entry.variants.contains(where: { $0.lowercased() == variantKey })
        }
    }

    /// 读候选：丢掉过期的和不像听错的（旧版攒下的候选里约八成是改内容）；没有日期的旧候选从今天起算
    private func loadPendingCorrections(from json: [String: Any]) -> [PendingLearnedCorrection] {
        guard let rawEntries = json[pendingCorrectionsConfigKey] as? [[String: Any]] else {
            return []
        }
        let today = Self.dayString(Date())
        let oldest = Self.dayString(Date().addingTimeInterval(-Double(candidateLifetimeDays) * 86400))

        return rawEntries.compactMap { item in
            guard let target = (item["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !target.isEmpty,
                  let variant = (item["variant"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !variant.isEmpty,
                  let count = item["count"] as? Int,
                  count > 0 else {
                return nil
            }
            let lastSeen = item["last_seen"] as? String ?? today
            guard lastSeen >= oldest, MishearingCheck.isLikelyMishearing(old: variant, new: target) else { return nil }
            return PendingLearnedCorrection(target: target, variant: variant, count: count, lastSeen: lastSeen)
        }
    }

    /// 启动时整理一次候选（过期、不像听错的直接清掉），有变化才写回
    func pruneLearningCandidates() {
        let json = config.loadConfig()
        guard let raw = json[pendingCorrectionsConfigKey] as? [[String: Any]] else { return }
        let kept = loadPendingCorrections(from: json)
        let hadUndated = raw.contains { $0["last_seen"] == nil }
        guard kept.count != raw.count || hadUndated else { return }
        config.save(values: [pendingCorrectionsConfigKey: kept.map(Self.candidateDictionary)])
        debugLog?("AutoLearn: 整理纠错候选 \(raw.count) → \(kept.count) 条")
    }

    private static func candidateDictionary(_ entry: PendingLearnedCorrection) -> [String: Any] {
        ["target": entry.target, "variant": entry.variant, "count": entry.count, "last_seen": entry.lastSeen]
    }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func saveCorrections(_ corrections: [LearnedCorrection], requireConfirmation: Bool = true) -> PersistedCorrections {
        var json = config.loadConfig()
        return persistCorrections(corrections, into: &json, requireConfirmation: requireConfirmation)
    }

    private func persistCorrections(_ corrections: [LearnedCorrection], into json: inout [String: Any], requireConfirmation: Bool) -> PersistedCorrections {
        var entries = loadStoredCorrections(from: json)
        var candidates = loadPendingCorrections(from: json)
        var added: [String] = []
        var pending: [String] = []
        var pendingSuggestions: [String] = []
        var skippedConflicts: [String] = []
        var didChange = false

        for correction in corrections {
            guard correction.target.caseInsensitiveCompare(correction.variant) != .orderedSame else { continue }
            if hasExactCorrection(correction, in: entries) {
                if let candidateIndex = candidates.firstIndex(where: {
                    $0.target.caseInsensitiveCompare(correction.target) == .orderedSame &&
                    $0.variant.caseInsensitiveCompare(correction.variant) == .orderedSame
                }) {
                    candidates.remove(at: candidateIndex)
                    didChange = true
                }
                continue
            }
            if hasVariantConflict(correction.variant, target: correction.target, in: entries) {
                skippedConflicts.append("\(correction.variant) -> \(correction.target)")
                continue
            }

            if requireConfirmation {
                let candidateIndex = candidates.firstIndex(where: {
                    $0.target.caseInsensitiveCompare(correction.target) == .orderedSame &&
                    $0.variant.caseInsensitiveCompare(correction.variant) == .orderedSame
                })

                if let candidateIndex {
                    candidates[candidateIndex].count += 1
                    candidates[candidateIndex].lastSeen = Self.dayString(Date())
                } else {
                    candidates.append(PendingLearnedCorrection(target: correction.target, variant: correction.variant,
                                                               count: 1, lastSeen: Self.dayString(Date())))
                }
                didChange = true

                let resolvedIndex = candidateIndex ?? (candidates.count - 1)
                let resolvedCandidate = candidates[resolvedIndex]

                if resolvedCandidate.count < requiredLearnCount {
                    pending.append("\(resolvedCandidate.variant) -> \(resolvedCandidate.target) (\(resolvedCandidate.count)/\(requiredLearnCount))")
                    pendingSuggestions.append("\(resolvedCandidate.variant) -> \(resolvedCandidate.target)")
                    continue
                }
            }

            if let existingIndex = entries.firstIndex(where: { $0.target.caseInsensitiveCompare(correction.target) == .orderedSame }) {
                let existingVariantsLower = Set(entries[existingIndex].variants.map { $0.lowercased() })
                if !existingVariantsLower.contains(correction.variant.lowercased()) {
                    entries[existingIndex].variants.append(correction.variant)
                    added.append("\(correction.variant) -> \(entries[existingIndex].target)")
                    didChange = true
                }
            } else {
                entries.append(StoredTermCorrection(target: correction.target, variants: [correction.variant], category: "其他", source: "auto"))
                added.append("\(correction.variant) -> \(correction.target)")
                didChange = true
            }

            if let promotedCandidateIndex = candidates.firstIndex(where: {
                   $0.target.caseInsensitiveCompare(correction.target) == .orderedSame &&
                   $0.variant.caseInsensitiveCompare(correction.variant) == .orderedSame
               }) {
                candidates.remove(at: promotedCandidateIndex)
                didChange = true
            }
        }

        if !skippedConflicts.isEmpty {
            debugLog?("AutoLearn: 跳过冲突术语纠正: count=\(skippedConflicts.count)")
        }

        if !pending.isEmpty {
            debugLog?("AutoLearn: 已记录术语候选，待再次确认: count=\(pending.count)")
        }

        guard didChange else { return PersistedCorrections(added: [], pending: []) }

        json["term_corrections"] = entries.map { entry in
            [
                "target": entry.target,
                "variants": entry.variants,
                "category": entry.category,
                "source": entry.source
            ]
        }
        json[pendingCorrectionsConfigKey] = candidates.map(Self.candidateDictionary)

        config.save(values: [
            "term_corrections": json["term_corrections"] ?? [],
            pendingCorrectionsConfigKey: json[pendingCorrectionsConfigKey] ?? []
        ])
        NotificationCenter.default.post(name: .voicePolishTermCorrectionsDidChange, object: nil)

        if !added.isEmpty {
            debugLog?("AutoLearn: 已自动添加术语纠正: count=\(added.count)")
        }
        return PersistedCorrections(
            added: added.map { $0.replacingOccurrences(of: " -> ", with: " → ") },
            pending: pendingSuggestions.map { $0.replacingOccurrences(of: " -> ", with: " → ") }
        )
    }

    // MARK: - Accessibility

    private func getFocusedTextElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()

        var focusedApp: AnyObject?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp) == .success else {
            return nil
        }

        var focusedElement: AnyObject?
        guard AXUIElementCopyAttributeValue(focusedApp as! AXUIElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success else {
            return nil
        }

        let element = focusedElement as! AXUIElement

        var role: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if let roleStr = role as? String {
            let textRoles = [kAXTextFieldRole, kAXTextAreaRole, "AXWebArea", "AXComboBox"]
            if textRoles.contains(where: { roleStr == ($0 as String) }) {
                return element
            }
        }

        var value: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
           value is String {
            return element
        }

        return nil
    }

    private func getElementValue(_ element: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }
}
