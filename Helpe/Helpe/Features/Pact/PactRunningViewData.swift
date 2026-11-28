//
//  PactRunningViewData.swift
//  Helpe/Features/Pact
//
//  立约进行中的展示模型。
//
//  ⚠️ 与你最初给的字段有一处**刻意的偏差**（countdownText → remainingSeconds），理由：
//  你同时要求「ViewData 只放已格式化的字符串」和「倒计时用 1Hz TimelineView」——
//  这两条放在一起必然出现**双份真相**：VM 每秒推一次字符串（它自己的时钟），
//  View 里又有一个 TimelineView 在走，两者一旦不同步就会出现"文字跳秒、环不动"。
//  所以这里只存 **Int 锚点**（remainingSeconds / plannedSeconds），
//  倒计时与环形进度都由 View 内的**单个** TimelineView 从锚点算出来。
//  `countdownText` / `progress` 仍以**计算属性**提供（VM 需要可直接读），但不再是存储字段。
//
//  VM 的职责：状态变化时（立约开始、加时成功、前台刷新、到期结算）更新 remainingSeconds 锚点。
//  View 的职责：锚点不变时自己走秒，不回头打扰 VM。
//

import Foundation

struct PactRunningViewData: Equatable {

    /// 立约目的（已脱敏/已截断，例：「看朋友动态」）
    var purposeText: String
    /// 剩余秒数（锚点）。VM 在每次状态变化时刷新
    var remainingSeconds: Int
    /// 计划总秒数（用于环形进度）
    var plannedSeconds: Int
    /// 剩余时间的文字化摘要，例：「剩 12 分钟」（放在环下方，勿与环内倒计时重复表达精度）
    var remainingMinutesText: String
    /// 是否可加时（余额够、且未临近系统调度窗边界）
    var canExtend: Bool
    /// 是否进入最后 2 分钟（架构 §5.3 的 warningTime）
    var willExpireSoon: Bool
    /// 加时按钮的分钟数（默认 5，由设置决定）
    var extendMinutes: Int
    /// 「提前结束」请求进行中（防重复点击）
    var isEnding: Bool
    /// 状态说明（如调度降级「最迟 15 分钟内回收」）；nil 不显示
    var statusNoteText: String?

    init(
        purposeText: String,
        remainingSeconds: Int,
        plannedSeconds: Int,
        remainingMinutesText: String,
        canExtend: Bool = true,
        willExpireSoon: Bool = false,
        extendMinutes: Int = 5,
        isEnding: Bool = false,
        statusNoteText: String? = nil
    ) {
        self.purposeText = purposeText
        self.remainingSeconds = remainingSeconds
        self.plannedSeconds = plannedSeconds
        self.remainingMinutesText = remainingMinutesText
        self.canExtend = canExtend
        self.willExpireSoon = willExpireSoon
        self.extendMinutes = extendMinutes
        self.isEnding = isEnding
        self.statusNoteText = statusNoteText
    }

    // MARK: 派生值（不存储，避免双份真相）

    /// 剩余比例 0...1（环用）
    var progress: Double {
        guard plannedSeconds > 0 else { return 0 }
        let raw = Double(remainingSeconds) / Double(plannedSeconds)
        return min(max(raw, 0), 1)
    }

    /// 首帧用的倒计时文本（`MM:SS`）。之后由 View 内 TimelineView 逐秒覆盖
    var countdownText: String {
        let safe = max(0, remainingSeconds)
        let minutes = safe / 60
        let seconds = safe % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// 无障碍播报（「9 分 12 秒」）
    var remainingAccessibilityText: String {
        let safe = max(0, remainingSeconds)
        return "\(safe / 60) 分 \(safe % 60) 秒"
    }
}
