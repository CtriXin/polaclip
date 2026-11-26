import SwiftUI

struct PinSyncBanner: View {
    @ObservedObject var sync: PinboardSync

    var body: some View {
        if let pending = sync.pending.first {
            VStack(alignment: .leading, spacing: 8) {
                Text("“\(pending.name)”的同步将移除 \(pending.deletionCount ?? pending.records.count) 条常驻条目，是否在本机也移除？")
                HStack {
                    Button("保留") { sync.resolve(keep: true) }
                    Button("删除", role: .destructive) { sync.resolve(keep: false) }
                }
            }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
        }
        if let error = sync.error {
            HStack {
                Text(error)
                Button("重试") { sync.retryPurge() }
            }
            .padding(12)
            .background(.regularMaterial)
        }
    }
}

struct PinSyncSettings: View {
    @ObservedObject var sync: PinboardSync
    @ObservedObject var access: PinboardAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { sync.syncSecrets }, set: { enabled in
                if !enabled { sync.setSecrets(false); return }
                Task {
                    if await access.authorize(reason: "在此设备上开启常驻库密钥同步", fresh: true) == .authorized {
                        sync.setSecrets(true)
                    }
                }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同步常驻库密钥")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PolaTheme.ink)
                    Text("被移出同步组时将清除本机常驻库密钥。")
                        .font(.caption2)
                        .foregroundStyle(PolaTheme.ochre)
                }
            }
            .tint(PolaTheme.coral)

            if !sync.oversized.isEmpty {
                Text("\(sync.oversized.count) 条记录过大，未同步。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PolaTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PolaTheme.hairline, lineWidth: 1))
    }
}
