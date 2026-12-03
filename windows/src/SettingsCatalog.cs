using System;
using System.Collections.Generic;
using System.Linq;

namespace PolaClip
{
    /// One searchable Settings entry, optionally carrying a Tesla-style "What's New" blue-dot badge.
    sealed class SettingsSearchEntry
    {
        public string Id;
        public int TabIndex;
        public string TabName;
        public string Title;
        public string Subtitle;
        public string Keywords;
        public string ToggleKey;
        public bool IsAdvanced;
        public string BadgeId;
        public string BadgeLabel;
        public string ChangeNote;
    }

    /// Declarative catalog powering Windows Settings search (with direct 1-click toggles),
    /// Basic vs Advanced progressive disclosure, and per-item persistent blue-dot guidance.
    /// Pure C# 5 / UI-free so it is directly unit-tested.
    static class SettingsCatalog
    {
        public const string BadgeOnboardShortcut = "onboard.shortcut";
        public const string BadgeOnboardEdgeTrigger = "onboard.edge_trigger";
        public const string BadgeOnboardCaptureGuard = "onboard.capture_guard";
        public const string BadgeOnboardSyncSecrets = "onboard.sync_secrets";
        public const string BadgeSyncScreenshotsDefault = "b9.sync_screenshots_default";
        public const string BadgeLanLightningStatus = "b9.lan_lightning_status";

        public static readonly SettingsSearchEntry[] Entries = new[]
        {
            // Tab 0: 通用
            new SettingsSearchEntry
            {
                Id = "general.accentTheme", TabIndex = 0, TabName = "通用",
                Title = "主题色", Subtitle = "选择六套动态主题色并立即应用到暗盒与控件。",
                Keywords = "主题色 徕卡橙 光学钴蓝 胶片森绿 暗房琥珀 酒红 石墨 高对比度",
                ToggleKey = "appearance.accentTheme"
            },
            new SettingsSearchEntry
            {
                Id = "general.photoPaperStyle", TabIndex = 0, TabName = "通用",
                Title = "相纸画框风格", Subtitle = "自由切换徕卡画廊白、暗房胶片黑、复古拍立得与柔彩相纸，文字卡同步联动。",
                Keywords = "相纸 画框 徕卡画廊白 暗房胶片黑 复古拍立得 柔彩相纸 胶片 微条码 卡片",
                ToggleKey = null
            },
            new SettingsSearchEntry
            {
                Id = "general.highContrast", TabIndex = 0, TabName = "通用",
                Title = "高对比度增强", Subtitle = "增强主题色与文字的可读性。",
                Keywords = "高对比度 对比度 contrast", ToggleKey = "appearance.highContrast"
            },
            new SettingsSearchEntry
            {
                Id = "general.stickyAutoBurn", TabIndex = 0, TabName = "通用",
                Title = "便利贴复制后即焚", Subtitle = "多项便利贴逐行焚毁，最后一项复制后关闭。",
                Keywords = "置顶 桌面 便利贴 焚毁 即焚", ToggleKey = StickySettings.AutoBurnKey
            },
            new SettingsSearchEntry
            {
                Id = "general.stripMarkdown", TabIndex = 0, TabName = "通用",
                Title = "点击卡片默认去 Markdown 标记复制",
                Subtitle = "右键任意文字卡片仍可随时切换原文或去 Markdown 复制",
                Keywords = "markdown md 纯文本 去除标记 格式 复制",
                ToggleKey = "stripMarkdown"
            },
            new SettingsSearchEntry
            {
                Id = "general.nonClobber", TabIndex = 0, TabName = "通用",
                Title = "远端内容仅进暗盒，不覆盖本机剪贴板",
                Subtitle = "默认开启：避免远端内容意外打断本机正在粘贴的内容",
                Keywords = "远端 覆盖 剪贴板 暗盒 nonclobber remote clipboard",
                ToggleKey = "nonClobber",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "general.otpAutoCopy", TabIndex = 0, TabName = "通用",
                Title = "验证码自动写入剪贴板并 60 秒后焚毁",
                Subtitle = "附带隐私排除标记，不写入 Win+V 历史与云剪贴板",
                Keywords = "验证码 otp 自动复制 焚毁 剪贴板",
                ToggleKey = "otpAutoCopy",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "general.sound", TabIndex = 0, TabName = "通用",
                Title = "胶片音效（显影轻响 / 滑出声）",
                Subtitle = "在完全静音模式下会自动关闭",
                Keywords = "声音 音效 提示音 静音 sound audio",
                ToggleKey = "sound"
            },
            new SettingsSearchEntry
            {
                Id = "general.opensAtLogin", TabIndex = 0, TabName = "通用",
                Title = "开机自动启动 PolaClip",
                Subtitle = "仅当前用户生效，无需管理员权限",
                Keywords = "开机 自启 启动 登录 launch startup",
                ToggleKey = "opensAtLogin"
            },
            new SettingsSearchEntry
            {
                Id = "general.shortcut", TabIndex = 0, TabName = "通用",
                Title = "全局快捷键（Ctrl + Alt + P）",
                Subtitle = "随时呼出或收起暗盒，Esc 立即收起",
                Keywords = "快捷键 热键 键盘 shortcut hotkey",
                ToggleKey = null,
                BadgeId = BadgeOnboardShortcut,
                BadgeLabel = "必看",
                ChangeNote = "随时按 Ctrl + Alt + P 一键呼出或收起暗盒，Esc 立即收起。"
            },

            // Tab 1: 触发区域
            new SettingsSearchEntry
            {
                Id = "trigger.edge", TabIndex = 1, TabName = "触发区域",
                Title = "屏幕边缘触发区域与顶边微光条",
                Subtitle = "调整顶边 / 侧边触发区位置、长度与悬停延迟",
                Keywords = "边缘 触发 顶边 侧边 悬停 呼出 微光 edge trigger hover",
                ToggleKey = null,
                BadgeId = BadgeOnboardEdgeTrigger,
                BadgeLabel = "必看",
                ChangeNote = "鼠标轻触屏幕顶边或侧边自动滑出暗盒，可在「触发区域」直接调整位置。"
            },

            // Tab 2: 跨设备同步
            new SettingsSearchEntry
            {
                Id = "sync.enabled", TabIndex = 2, TabName = "跨设备同步",
                Title = "开启跨设备同步",
                Subtitle = "端到端加密（E2EE）+ 局域网高速直连总开关",
                Keywords = "跨设备 同步 总开关 e2ee sync",
                ToggleKey = "syncEnabled"
            },
            new SettingsSearchEntry
            {
                Id = "sync.outbound", TabIndex = 2, TabName = "跨设备同步",
                Title = "将本机复制和常驻条目同步到其他设备",
                Subtitle = "关闭后本机仍可接收其他设备内容，不主动外发",
                Keywords = "外发 发送 推送 同步 outbound push",
                ToggleKey = "outboundSync"
            },
            new SettingsSearchEntry
            {
                Id = "sync.screenshots", TabIndex = 2, TabName = "跨设备同步",
                Title = "自动同步本机截图与图片",
                Subtitle = "电脑端默认开启：Win+Shift+S 等截图与图片自动加密同步，可随时关闭",
                Keywords = "截图 图片 自动同步 screenshot image sync 默认",
                ToggleKey = "syncScreenshots",
                BadgeId = BadgeSyncScreenshotsDefault,
                BadgeLabel = "新",
                ChangeNote = "电脑端现已默认开启截图与图片自动同步，如不需要可随时直接关闭。"
            },
            new SettingsSearchEntry
            {
                Id = "sync.pinSecrets", TabIndex = 2, TabName = "跨设备同步",
                Title = "同步「密钥」常驻分组条目",
                Subtitle = "默认关闭：仅向同样开启此设置的设备发送",
                Keywords = "密钥 常驻 分组 同步 secret pin vault",
                ToggleKey = "pinSyncSecrets",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "sync.deviceStatus", TabIndex = 2, TabName = "跨设备同步",
                Title = "设备在线状态与四态图标（⚡ 闪电标）",
                Subtitle = "局域网高速直连显示绿色闪电 ⚡，E2EE 为绿点，异常为黄点，离线为灰点",
                Keywords = "闪电 局域网 状态 图标 绿点 黄点 离线 设备 lan lightning status",
                ToggleKey = null,
                BadgeId = BadgeLanLightningStatus,
                BadgeLabel = "新",
                ChangeNote = "同局域网设备现以绿色闪电 ⚡ 标识，版本过低或连接异常以黄点提示。"
            },

            // Tab 3 / 4: 隐私与提示 / 收藏分组
            new SettingsSearchEntry
            {
                Id = "privacy.excludeCapture", TabIndex = 4, TabName = "隐私与提示",
                Title = "防投屏 / 防录屏隐藏窗口",
                Subtitle = "会议共享屏幕或录屏时隐藏暗盒与设置页（远控如 UU/ToDesk 请保持关闭）",
                Keywords = "防投屏 录屏 隐身 共享屏幕 远控 screen capture sharing",
                ToggleKey = "excludeFromCapture",
                BadgeId = BadgeOnboardCaptureGuard,
                BadgeLabel = "必看",
                ChangeNote = "会议共享屏幕时保护隐私；若使用 UU 远程 / ToDesk 等远控请保持关闭。"
            },
            new SettingsSearchEntry
            {
                Id = "privacy.syncSecrets", TabIndex = 4, TabName = "隐私与提示",
                Title = "允许跨设备同步密钥 / Token 内容",
                Subtitle = "默认关闭：识别为密码/API Key 的剪贴条目仅留在本机暗盒并全遮罩",
                Keywords = "密钥 token 密码 跨设备 同步 隐私 secret",
                ToggleKey = "syncSecrets",
                BadgeId = BadgeOnboardSyncSecrets,
                BadgeLabel = "必看",
                ChangeNote = "识别为密码/密钥的内容默认仅留在本机且避光保护，按需开启跨设备同步。"
            },
            new SettingsSearchEntry
            {
                Id = "privacy.otpPlaintext", TabIndex = 4, TabName = "隐私与提示",
                Title = "提示胶囊中显示明文验证码",
                Subtitle = "默认关闭：避免旁人看到屏幕上的验证码数字",
                Keywords = "验证码 otp 胶囊 明文 隐私 toast",
                ToggleKey = "showPlaintextOtp",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "privacy.glowLocalText", TabIndex = 4, TabName = "隐私与提示",
                Title = "本机复制文字时轻闪",
                Subtitle = "默认关闭，保持日常写作打字零打扰",
                Keywords = "微光 轻闪 呼吸 文字 提示 glow flash text",
                ToggleKey = "glowLocalText",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "privacy.glowLocalImage", TabIndex = 4, TabName = "隐私与提示",
                Title = "本机截图 / 复制图片时轻闪",
                Subtitle = "默认开启：屏幕顶边轻柔呼吸暖朱红细光带",
                Keywords = "微光 轻闪 呼吸 截图 图片 提示 glow flash image",
                ToggleKey = "glowLocalImage",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "privacy.glowRemote", TabIndex = 4, TabName = "隐私与提示",
                Title = "远端同步到达时轻闪",
                Subtitle = "默认开启：不弹出暗盒、不打断焦点",
                Keywords = "微光 轻闪 呼吸 远端 到达 提示 glow flash remote",
                ToggleKey = "glowRemoteArrival",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "privacy.excludedApps", TabIndex = 4, TabName = "隐私与提示",
                Title = "不记录这些 App（排除进程列表）",
                Subtitle = "从密码管理器或指定 Windows 程序复制的内容自动跳过，不入盒不同步",
                Keywords = "排除 忽略 app 进程 密码管理器 1password keepass bitwarden exclude",
                ToggleKey = null
            },
            new SettingsSearchEntry
            {
                Id = "privacy.loadFavicons", TabIndex = 4, TabName = "隐私与提示",
                Title = "链接卡片显示网站图标",
                Subtitle = "自动拉取链接对应的站点 Favicon（默认关闭）",
                Keywords = "网站 图标 favicon 链接 link",
                ToggleKey = "loadFavicons",
                IsAdvanced = true
            },
            new SettingsSearchEntry
            {
                Id = "about.autoDownloadUpdates", TabIndex = 0, TabName = "关于与更新",
                Title = "有新版本时自动静默下载（断点续传）",
                Subtitle = "后台断点续传预下载并校验 SHA-256，就绪后仅在顶栏提示「重启更新」",
                Keywords = "自动更新 静默下载 断点续传 升级 检查更新 range update",
                ToggleKey = "autoDownloadUpdates"
            }
        };

        public static HashSet<string> ParseSeen(string raw)
        {
            var set = new HashSet<string>(StringComparer.Ordinal);
            if (string.IsNullOrWhiteSpace(raw)) return set;
            foreach (string part in raw.Split(new[] { ',', ';', ' ', '\t', '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
                set.Add(part.Trim());
            return set;
        }

        public static string SerializeSeen(HashSet<string> seen)
        {
            if (seen == null || seen.Count == 0) return "";
            var sorted = seen.OrderBy(s => s, StringComparer.Ordinal).ToArray();
            return string.Join(",", sorted);
        }

        public static List<SettingsSearchEntry> UnreadEntries(string seenRaw, int? tabIndex)
        {
            var seen = ParseSeen(seenRaw);
            var list = new List<SettingsSearchEntry>();
            foreach (var e in Entries)
            {
                if (string.IsNullOrEmpty(e.BadgeId)) continue;
                if (seen.Contains(e.BadgeId)) continue;
                if (tabIndex.HasValue && e.TabIndex != tabIndex.Value) continue;
                list.Add(e);
            }
            return list;
        }

        public static bool HasUnread(string seenRaw, int? tabIndex)
        {
            return UnreadEntries(seenRaw, tabIndex).Count > 0;
        }

        public static bool IsUnread(string badgeId, string seenRaw)
        {
            if (string.IsNullOrEmpty(badgeId)) return false;
            return !ParseSeen(seenRaw).Contains(badgeId);
        }

        public static string MarkSeen(string seenRaw, string badgeId)
        {
            if (string.IsNullOrEmpty(badgeId)) return seenRaw ?? "";
            var seen = ParseSeen(seenRaw);
            seen.Add(badgeId);
            return SerializeSeen(seen);
        }

        public static string MarkTabSeen(string seenRaw, int tabIndex)
        {
            var seen = ParseSeen(seenRaw);
            foreach (var e in Entries)
                if (!string.IsNullOrEmpty(e.BadgeId) && e.TabIndex == tabIndex) seen.Add(e.BadgeId);
            return SerializeSeen(seen);
        }

        public static string MarkAllSeen(string seenRaw)
        {
            var seen = ParseSeen(seenRaw);
            foreach (var e in Entries)
                if (!string.IsNullOrEmpty(e.BadgeId)) seen.Add(e.BadgeId);
            return SerializeSeen(seen);
        }

        public static List<SettingsSearchEntry> Search(string rawQuery)
        {
            var result = new List<SettingsSearchEntry>();
            if (string.IsNullOrWhiteSpace(rawQuery)) return result;
            string[] tokens = rawQuery.Trim().ToLowerInvariant()
                .Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            if (tokens.Length == 0) return result;
            foreach (var e in Entries)
            {
                string hay = ((e.Title ?? "") + " " + (e.Subtitle ?? "") + " " + (e.Keywords ?? "") + " " + (e.TabName ?? "") + " " + (e.ChangeNote ?? "")).ToLowerInvariant();
                bool ok = true;
                foreach (string t in tokens)
                {
                    if (!hay.Contains(t)) { ok = false; break; }
                }
                if (ok) result.Add(e);
            }
            return result;
        }
    }
}
