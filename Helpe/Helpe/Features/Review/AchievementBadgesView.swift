//
//  AchievementBadgesView.swift
//  Helpe/Features/Review
//
//  徽章横排（纯展示）。
//
//  规格（文档 §5.7）：
//  · 徽章圆 72pt；已获得 = accentSubtle 底 + accent 图标 + 一等文字；
//    未获得 = 透明底 + 1pt border 描边 + 三级文字（**不做灰度/降透明**，那会让"未解锁"看起来像"坏了"）。
//  · 横向 `ScrollView`，左侧 16pt 内边距与页面边距对齐，卡片之间 12pt。
//  · 徽章没有点击行为 —— 它只负责"被看见"，不接受"点进去看详情"，
//    避免把复盘页做成成就系统（产品基调是「不制造游戏化压力」）。
//

import SwiftUI

struct AchievementBadgesView: View {

    let badges: [BadgeItem]

    private let badgeDiameter: CGFloat = 72

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: HelpeSpacing.s3) {
                ForEach(badges) { badge in
                    badgeCell(badge)
                }
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .padding(.vertical, HelpeSpacing.s1)
        }
        .accessibilityElement(children: .contain)
    }

    private func badgeCell(_ badge: BadgeItem) -> some View {
        VStack(spacing: HelpeSpacing.s2) {
            ZStack {
                Circle()
                    .fill(badge.isEarned ? HelpeColor.accentSubtle : Color.clear)

                Circle()
                    .strokeBorder(
                        badge.isEarned ? Color.clear : HelpeColor.border,
                        lineWidth: 1
                    )

                Image(systemName: badge.iconName)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(badge.isEarned ? HelpeColor.accent : HelpeColor.textTertiary)
            }
            .frame(width: badgeDiameter, height: badgeDiameter)

            VStack(spacing: 1) {
                Text(badge.title)
                    .font(HelpeFont.caption)
                    .foregroundColor(badge.isEarned ? HelpeColor.textPrimary : HelpeColor.textTertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                if let caption = badge.caption {
                    Text(caption)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: badgeDiameter + HelpeSpacing.s3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: badge))
    }

    private func accessibilityText(for badge: BadgeItem) -> String {
        let state = badge.isEarned ? "已获得" : "未获得"
        if let caption = badge.caption {
            return "徽章 \(badge.title)，\(state)，\(caption)"
        }
        return "徽章 \(badge.title)，\(state)"
    }
}

// MARK: - Preview

struct AchievementBadgesView_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            OverlineText(text: "徽章")
                .padding(.horizontal, HelpeSpacing.pageHorizontal)
            AchievementBadgesView(badges: [
                BadgeItem(id: "b1", title: "清醒一周", caption: "连续 7 天", iconName: "moon.stars.fill", isEarned: true),
                BadgeItem(id: "b2", title: "拒绝十次", caption: "10 次", iconName: "hand.raised.fill", isEarned: true),
                BadgeItem(id: "b3", title: "额度盈余", caption: "3 天", iconName: "leaf.fill", isEarned: false),
                BadgeItem(id: "b4", title: "早起的人", caption: "7 点前", iconName: "sunrise.fill", isEarned: false)
            ])
        }
        .padding(.vertical, HelpeSpacing.s4)
        .background(HelpeColor.background)
        .previewLayout(.sizeThatFits)
        .previewDisplayName("徽章横排")
    }
}
