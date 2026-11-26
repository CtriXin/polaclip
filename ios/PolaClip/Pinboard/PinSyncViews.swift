import SwiftUI

struct PinSyncBanner: View {
    @ObservedObject var sync: PinboardSync

    var body: some View {
        if let pending = sync.pending.first {
            VStack(alignment: .leading, spacing: 8) {
                Text("“\(pending.name)”删除了 \(pending.records.count) 条常驻条目，是否在本机也删除？")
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
        VStack(alignment: .leading, spacing: 6) {
            Toggle("同步常驻库密钥", isOn: Binding(get: { sync.syncSecrets }, set: { enabled in
                if !enabled { sync.setSecrets(false); return }
                Task {
                    if await access.authorize(reason: "在此设备上开启常驻库密钥同步", fresh: true) == .authorized {
                        sync.setSecrets(true)
                    }
                }
            }))
            Text("仅发送给同组中也开启此选项的设备。开启后，若本机被移出同步组，将清除本机常驻库中的密钥。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !sync.oversized.isEmpty {
                Text("\(sync.oversized.count) 条记录过大，未同步。").font(.caption)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
