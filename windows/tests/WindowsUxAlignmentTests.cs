using System;
using System.Collections.Generic;
using System.Linq;
using PolaClip;

static class WindowsUxAlignmentTests
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (!ok) failures++; }
    public static int Run()
    {
        failures = 0;
        TestWindowsHoverPreviewGeometryClampsTopSideAndMultiMonitor();
        TestWindowsOcrHelpersAndFallbackBehavior();
        TestWindowsCardContextMenuActionsCoverImageLinkTextSecretAndMultiSelect();
        TestWindowsMultiSelectRangeAndToggleBehavior();
        TestWindowsBuild29SelectionAndAccentContracts();
        TestWindowsPrivacySettingsConditionalVisibility();
        TestWindowsSettingsCatalogSearchAndBadges();
        TestWindowsSmartJoinParser();
        TestSecretLineParser();
        TestStickyBurnAndSettings();
        TestPhotoPaperStyleAndUrlSecretExemption();
        return failures;
    }

    static void TestWindowsBuild29SelectionAndAccentContracts()
    {
        var s = new CardSelectionState();
        var ids = new long[] { 10, 20, 30 };
        s.Toggle(ids, 20); Check(s.Count == 1 && s.Contains(20), "single circle toggle selects one card");
        s.Toggle(ids, 20); Check(s.Count == 0, "single circle toggle clears one card");
        s.SelectAll(ids); Check(s.Count == 3 && s.Contains(10) && s.Contains(30), "select all selects current shelf");
        Check(Feedback.AccentHex(AccentTheme.LeicaOrange) != Feedback.AccentHex(AccentTheme.CobaltBlue), "accent palettes are distinct");
        Check(Feedback.ShutterGradientHexes(AccentTheme.CobaltBlue).Length == 3, "accent theme provides 3-stop shutter gradient");
        Check(Feedback.ParseShutterSound("polaroid") == ShutterSoundStyle.Polaroid, "shutter sound style parses");
        Check(Feedback.ParseCopySound("stamp") == CopySoundStyle.Stamp, "copy sound style parses");
        Check(Feedback.ParseScreenshotAnimation("ghostLens") == ScreenshotAnimationStyle.GhostLens, "screenshot animation style parses");
        Check(Feedback.ScreenshotAnimationTitle(ScreenshotAnimationStyle.GhostLens).IndexOf("幽灵", StringComparison.Ordinal) < 0, "no ghost wording in user-facing animation title");
        Check(StablePinnedIdForTest("same") == StablePinnedIdForTest("same"), "pinned IDs are deterministic");
        Check(StablePinnedIdForTest("same") < 0, "pinned IDs are negative and separate from history IDs");
        Check(SettingsCatalog.Search("主题色").Any(x => x.Id == "general.accentTheme"), "accent theme is searchable");
    }

    static long StablePinnedIdForTest(string value)
    {
        unchecked
        {
            ulong hash = 14695981039346656037UL;
            for (int i = 0; i < value.Length; i++) { hash ^= value[i]; hash *= 1099511628211UL; }
            return -((long)(hash & 0x7FFFFFFFFFFFFFFFUL) + 1L);
        }
    }
    static void TestSecretLineParser()
    {
        var columns = SecretLineParser.Parse("one\ttwo   three\rfour\r\nfive\nsix");
        Check(columns.Select(x => x.CopyValue).SequenceEqual(new[] { "one", "two", "three", "four", "five", "six" }), "sticky parser splits tabs, columns and line endings");
        var url = SecretLineParser.Parse("Portal https://example.org/path");
        Check(url.Count == 2 && url[1].CopyValue == "https://example.org/path", "sticky parser peels embedded URLs");
        Check(SecretLineParser.Parse("[details](https://example.org)").Count == 1, "sticky parser retains markdown links");
        var tuple = SecretLineParser.Parse("tester Sample9!");
        Check(tuple.Count == 2 && tuple[0].CopyValue == "tester", "sticky parser splits a credential tuple");
        string prose = "说明：请保留  原来的间隔。";
        Check(SecretLineParser.Parse(prose).Single().CopyValue == prose, "sticky parser preserves Chinese prose");
        var fields = SecretLineParser.Parse("User: tester\n账号：测试\nMode=demo\nLink: https://example.org");
        Check(fields.Select(x => x.Label).SequenceEqual(new[] { "User", "账号", "Mode", "Link" }) &&
            fields.Select(x => x.CopyValue).SequenceEqual(new[] { "tester", "测试", "demo", "https://example.org" }), "sticky parser extracts field labels and values");
    }

    static void TestStickyBurnAndSettings()
    {
        var state = new StickyBurnState(2);
        Check(state.OnCopied(false, false) == StickyBurnOutcome.None && state.Remaining == 2, "sticky copy keeps both lines with auto burn off");
        Check(state.OnCopied(true, false) == StickyBurnOutcome.Line && state.Remaining == 1, "sticky first copy burns only its line");
        Check(state.OnCopied(true, false) == StickyBurnOutcome.Whole && state.Remaining == 0, "sticky last copy burns whole note");
        Check(new StickyBurnState(3).OnCopied(true, true) == StickyBurnOutcome.Whole, "sticky copy all burns whole note");
        Check(new StickyBurnState(1).OnCopied(true, false) == StickyBurnOutcome.Whole, "sticky single copy burns whole note");
        string path = System.IO.Path.GetTempFileName();
        try
        {
            Check(!StickySettings.GetAutoBurn(new SettingsFileStore(path)), "sticky auto burn defaults off");
            StickySettings.SetAutoBurn(new SettingsFileStore(path), true);
            Check(StickySettings.GetAutoBurn(new SettingsFileStore(path)), "sticky auto burn reloads enabled from disk");
            StickySettings.SetAutoBurn(new SettingsFileStore(path), false);
            Check(!StickySettings.GetAutoBurn(new SettingsFileStore(path)), "sticky auto burn reloads disabled from disk");
            Check(SettingsCatalog.Search("便利贴 即焚").Any(x => x.ToggleKey == StickySettings.AutoBurnKey), "sticky auto burn is searchable");
        }
        finally { System.IO.File.Delete(path); }
    }

    public static void TestWindowsHoverPreviewGeometryClampsTopSideAndMultiMonitor()
    {
        var left = new RectD(0, 0, 1920, 1080);
        var right = new RectD(1920, 0, 1920, 1080);
        var screens = new[] { left, right };
        Check(HoverPreviewGeometry.VisibleFrame(new PointD(2200, 200), left, screens).Equals(right), "preview selects hovered monitor");
        var top = HoverPreviewGeometry.TopFrame(new SizeD(500, 300), 2100, 900, right);
        Check(top.Left >= right.Left && top.Right <= right.Right && top.Top >= right.Top && top.Bottom <= right.Bottom, "top preview clamps inside monitor");
        var wideRight = HoverPreviewGeometry.TopFrame(new SizeD(460, 360), 1860, 260, left);
        Check(wideRight.Right <= left.Right - HoverPreviewGeometry.Inset && wideRight.Left >= left.Left + HoverPreviewGeometry.Inset && wideRight.Top == 270, "wide preview near right edge shifts left cleanly");
        var side = HoverPreviewGeometry.SideFrame(new SizeD(500, 300), new RectD(1900, 300, 100, 500), false, 20, right);
        Check(side.Left >= right.Left && side.Right <= right.Right && side.Top >= right.Top && side.Bottom <= right.Bottom, "side preview clamps vertical overflow");
        var tiny = HoverPreviewGeometry.Clamp(new RectD(-100, -100, 500, 500), new RectD(0, 0, 200, 100));
        Check(tiny.Width == 176 && tiny.Height == 76 && tiny.Left == 12 && tiny.Top == 12, "clamp handles oversized frame");
    }
    public static void TestWindowsOcrHelpersAndFallbackBehavior()
    {
        Check(WindowsOcr.SelectPreferredLanguageTag(new[] { "en-US", "zh-Hant-TW", "zh-Hans-CN" }) == "zh-Hans-CN", "OCR prefers Simplified Chinese");
        Check(WindowsOcr.SelectPreferredLanguageTag(new[] { "en-GB", "zh-TW" }) == "zh-TW", "OCR prefers Traditional Chinese");
        Check(WindowsOcr.JoinLines(new[] { "  A ", "", " B" }) == "A\nB", "OCR joins and trims lines");
        bool rejected = false;
        try { WindowsOcr.Recognize(new byte[0]); } catch (InvalidOperationException) { rejected = true; }
        Check(rejected, "OCR rejects empty PNG");
    }
    public static void TestWindowsCardContextMenuActionsCoverImageLinkTextSecretAndMultiSelect()
    {
        var image = new ClipItem { Kind = ClipKind.Image };
        var link = new ClipItem { Kind = ClipKind.Text, Text = "https://example.com" };
        var file = new ClipItem { Kind = ClipKind.Text, Text = "file://x" };
        var text = new ClipItem { Kind = ClipKind.Text, Text = "hello" };
        var secret = new ClipItem { Kind = ClipKind.Text, Text = "password=abc", Secret = true };
        Check(CardMenuBuilder.BuildActions(image, false, 0, false, 1).Contains(CardActionKind.Ocr), "image menu has OCR");
        Check(CardMenuBuilder.BuildActions(link, true, 0, false, 1).Contains(CardActionKind.OpenBrowser), "http link menu opens browser");
        Check(!CardMenuBuilder.BuildActions(file, false, 0, false, 1).Contains(CardActionKind.OpenBrowser), "file URL is text menu");
        Check(CardMenuBuilder.BuildActions(text, false, 0, false, 1).Contains(CardActionKind.CopyText), "text menu copies text");
        Check(CardMenuBuilder.BuildActions(secret, false, 0, false, 1).Contains(CardActionKind.Reveal), "secret menu reveals");
        Check(CardMenuBuilder.BuildActions(text, false, 2, false, 1)[0] == CardActionKind.BatchCopy, "multi-select menu starts with batch copy");
    }
    public static void TestWindowsMultiSelectRangeAndToggleBehavior()
    {
        var s = new CardSelectionState(); var ids = new long[] { 1, 2, 3, 4 };
        s.Click(ids, 2, false, false); s.Click(ids, 2, true, false);
        Check(s.Count == 0, "ctrl click toggles selected card");
        s.Click(ids, 1, false, false); s.Click(ids, 4, false, true);
        Check(s.Count == 4 && s.Contains(2) && s.Contains(3), "shift click selects contiguous range");
        Check(s.JoinText(id => "v" + id) == "v1\nv2\nv3\nv4", "batch text join preserves card order");
        s.Click(ids, 3, false, false); Check(s.Count == 1 && s.Contains(3), "plain click clears previous selection");
    }
    public static void TestWindowsPrivacySettingsConditionalVisibility()
    {
        Check(!PrivacySettingsRules.ShowGlow(SyncFeedbackMode.Silent), "silent hides glow");
        Check(PrivacySettingsRules.ShowGlow(SyncFeedbackMode.BreathOnly), "breath shows glow");
        Check(PrivacySettingsRules.ShowPlaintextOtp(SyncFeedbackMode.Capsule), "capsule shows plaintext OTP");
        Check(PrivacySettingsRules.ClampTab(-2) == 0 && PrivacySettingsRules.ClampTab(0) == 0 && PrivacySettingsRules.ClampTab(4) == 4 && PrivacySettingsRules.ClampTab(9) == 4, "five tabs clamp to 0..4");
    }
    public static void TestWindowsSettingsCatalogSearchAndBadges()
    {
        var screenshotHits = SettingsCatalog.Search("截图 同步");
        Check(screenshotHits.Any(e => e.Id == "sync.screenshots"), "settings search finds screenshot sync");
        var advancedHits = SettingsCatalog.Search("明文 验证码");
        Check(advancedHits.Any(e => e.Id == "privacy.otpPlaintext" && e.IsAdvanced), "settings search finds advanced items even in basic mode");
        var initial = SettingsCatalog.UnreadEntries("", null);
        Check(initial.Count == 6, "settings badges start with 6 curated unread items");
        // Simulate user acknowledging items 1 and 2, leaving items 3..6 unread
        string seen1 = SettingsCatalog.MarkSeen("", SettingsCatalog.BadgeOnboardShortcut);
        string seen12 = SettingsCatalog.MarkSeen(seen1, SettingsCatalog.BadgeSyncScreenshotsDefault);
        var remaining = SettingsCatalog.UnreadEntries(seen12, null);
        Check(remaining.Count == 4, "acknowledging 2 items keeps remaining 4 unread");
        Check(!SettingsCatalog.IsUnread(SettingsCatalog.BadgeOnboardShortcut, seen12) &&
            !SettingsCatalog.IsUnread(SettingsCatalog.BadgeSyncScreenshotsDefault, seen12), "acknowledged items stay seen");
        Check(SettingsCatalog.IsUnread(SettingsCatalog.BadgeLanLightningStatus, seen12) &&
            SettingsCatalog.IsUnread(SettingsCatalog.BadgeOnboardCaptureGuard, seen12) &&
            SettingsCatalog.IsUnread(SettingsCatalog.BadgeOnboardSyncSecrets, seen12) &&
            SettingsCatalog.IsUnread(SettingsCatalog.BadgeOnboardEdgeTrigger, seen12), "unacknowledged items stay unread");
        string seenTab2 = SettingsCatalog.MarkTabSeen(seen12, 2);
        Check(SettingsCatalog.UnreadEntries(seenTab2, 2).Count == 0 &&
            SettingsCatalog.UnreadEntries(seenTab2, 4).Count == 2, "mark tab seen only clears that tab");
        Check(SettingsCatalog.Entries.Any(e => e.Id == "sync.screenshots" &&
            e.BadgeId == SettingsCatalog.BadgeSyncScreenshotsDefault && e.BadgeLabel == "新"), "screenshot default has new badge");
        Check(SettingsCatalog.Entries.Any(e => e.Id == "privacy.excludeCapture" &&
            e.BadgeId == SettingsCatalog.BadgeOnboardCaptureGuard && e.BadgeLabel == "必看"), "capture guard has onboard badge");
    }
    public static void TestWindowsSmartJoinParser()
    {
        const string defRelay = "https://polaclip.evilsngx.ccwu.cc";
        var bare = CrossSync.ParseSmartJoin("7k3m-9x2q", defRelay);
        Check(bare.Kind == SmartJoinKind.ShortCode && bare.RelayBase == defRelay && bare.Code == "7K3M9X2Q", "bare 8-char code resolves against default relay");
        var selfHost = CrossSync.ParseSmartJoin("relay.example.com#7K3M-9X2Q", defRelay);
        Check(selfHost.Kind == SmartJoinKind.ShortCode && selfHost.RelayBase == "https://relay.example.com" && selfHost.Code == "7K3M9X2Q", "host#code resolves against self-hosted relay");
        var selfHttp = CrossSync.ParseSmartJoin("http://10.0.0.5:8080#ab23 cd45", defRelay);
        Check(selfHttp.Kind == SmartJoinKind.ShortCode && selfHttp.RelayBase == "http://10.0.0.5:8080" && selfHttp.Code == "AB23CD45", "http host#code preserves scheme and port");
        var ts = CrossSync.ParseSmartJoin("100.64.1.25", defRelay);
        Check(ts.Kind == SmartJoinKind.LanHost && ts.LanBase == "http://100.64.1.25:8766" && ts.DisplayName == "100.64.1.25", "Tailscale IP auto-appends default LAN port");
        var lanName = CrossSync.ParseSmartJoin("macmini-m4", defRelay);
        Check(lanName.Kind == SmartJoinKind.LanHost && lanName.LanBase == "http://macmini-m4:8766" && lanName.DisplayName == "macmini-m4", "LAN hostname auto-appends default port");
        var lanUrl = CrossSync.ParseSmartJoin("http://192.168.1.20:8766", defRelay);
        Check(lanUrl.Kind == SmartJoinKind.LanHost && lanUrl.LanBase == "http://192.168.1.20:8766", "explicit http LAN URL parsed");
        string v3 = "polaclip://v3/pair?via=relay&relay=https%3A%2F%2Frelay.example.com&room=0123456789abcdef0123456789abcdef&sid=AAAAAAAAAAAAAAAAAAAAAA&it=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&exp=2000000000&n=Mac";
        var uriT = CrossSync.ParseSmartJoin(v3, defRelay);
        Check(uriT.Kind == SmartJoinKind.V3Uri && uriT.Uri == v3, "full v3 URI parsed");
        var leg = CrossSync.ParseSmartJoin("polaclip://pair?host=1.2.3.4", defRelay);
        Check(leg.Kind == SmartJoinKind.Legacy, "legacy URI flagged");
        var empty = CrossSync.ParseSmartJoin("   ", defRelay);
        Check(empty.Kind == SmartJoinKind.Invalid, "blank input rejected");
    }

    static void TestPhotoPaperStyleAndUrlSecretExemption()
    {
        Check(Feedback.ParsePhotoPaperStyle(null) == PhotoPaperStyle.LeicaWhite, "photo paper style defaults to LeicaWhite");
        Check(Feedback.ParsePhotoPaperStyle("unknown") == PhotoPaperStyle.LeicaWhite, "unknown photo paper style falls back to LeicaWhite");
        foreach (PhotoPaperStyle s in Enum.GetValues(typeof(PhotoPaperStyle)))
        {
            string key = Feedback.PhotoPaperStyleKey(s);
            Check(Feedback.ParsePhotoPaperStyle(key) == s, "photo paper style round-trips: " + key);
            Check(!string.IsNullOrEmpty(Feedback.PhotoPaperStyleTitle(s)) && !string.IsNullOrEmpty(Feedback.PhotoPaperStyleSubtitle(s)),
                "photo paper style has title and subtitle: " + key);
        }
        Check(Feedback.PhotoPaperStyleKey(PhotoPaperStyle.LeicaWhite) == "leicaWhite" &&
              Feedback.PhotoPaperStyleKey(PhotoPaperStyle.DarkroomFilm) == "darkroomFilm" &&
              Feedback.PhotoPaperStyleKey(PhotoPaperStyle.VintagePolaroid) == "vintagePolaroid" &&
              Feedback.PhotoPaperStyleKey(PhotoPaperStyle.PastelDream) == "pastelDream",
              "photo paper style keys match macOS rawValues");
        Check(SettingsCatalog.Search("相纸").Any(e => e.Id == "general.photoPaperStyle"), "photo paper style is searchable in settings catalog");

        // URL secret exemption (matches macOS ClipStore.classify)
        Check(SecretDetector.IsHttpUrl("https://example.com/auth?token=abc123456789"), "IsHttpUrl accepts https URL with query token");
        Check(!SecretDetector.LooksSecret("https://example.com/auth?token=abc123456789"), "URL with token= query param is NOT misclassified as secret");
        Check(!SecretDetector.LooksSecret("https://api.example.com/v1?api_key=sk-1234567890abcdef123456"), "URL with sk- query param is NOT misclassified as secret");
        Check(!SecretDetector.LooksSecret("http://localhost:8080/login?password=MyPass123!"), "http URL with password= query param is NOT misclassified as secret");
        Check(SecretDetector.LooksSecret("token=abc123456789"), "non-URL token= assignment is still detected as secret");
        Check(SecretDetector.LooksSecret("sk-1234567890abcdef123456"), "bare sk- token is still detected as secret");

        // Windows anti-occlusion corner strategy
        Check(WindowsTriggerStrategy.IsLeftCorner(ScreenCorner.TopLeft) && WindowsTriggerStrategy.IsLeftCorner(ScreenCorner.BottomLeft), "left corners map to left edge drawer");
        Check(WindowsTriggerStrategy.IsRightCorner(ScreenCorner.TopRight) && WindowsTriggerStrategy.IsRightCorner(ScreenCorner.BottomRight), "right corners map to right edge drawer");
        Check(WindowsTriggerStrategy.HasCloseButtonConflict(ScreenCorner.TopRight) && !WindowsTriggerStrategy.HasCloseButtonConflict(ScreenCorner.BottomLeft), "top-right flags Windows close-button conflict");
        Check((WindowsTriggerStrategy.RecommendedCorners & ScreenCorner.TopRight) == 0 && (WindowsTriggerStrategy.RecommendedCorners & ScreenCorner.BottomLeft) != 0, "recommended Windows corners avoid top-right close button");
    }
}
static class CardMenuContract
{
    public static bool SafeHttp(string value)
    { Uri u; return Uri.TryCreate(value, UriKind.Absolute, out u) && (u.Scheme == Uri.UriSchemeHttp || u.Scheme == Uri.UriSchemeHttps); }
}
