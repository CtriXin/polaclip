using System;
using System.Collections.Generic;

namespace PolaClip
{
    enum CardActionKind { BatchCopy, ClearSelection, CopyImage, Ocr, SavePng, OpenBrowser, CopyLink, CopyText, StripMarkdown, Pin, SendAll, SendDevice, Remove, Reveal, NotSecret }
    static class CardMenuBuilder
    {
        public static IList<CardActionKind> BuildActions(ClipItem item, bool isLink, int multiSelectCount, bool hasPinboard, int deviceCount)
        {
            var a = new List<CardActionKind>();
            if (multiSelectCount > 0) { a.Add(CardActionKind.BatchCopy); a.Add(CardActionKind.ClearSelection); }
            if (item.Kind == ClipKind.Image) { a.Add(CardActionKind.CopyImage); a.Add(CardActionKind.Ocr); a.Add(CardActionKind.SavePng); }
            else if (isLink) { a.Add(CardActionKind.OpenBrowser); a.Add(CardActionKind.CopyLink); a.Add(CardActionKind.Pin); }
            else { if (item.Secret) a.Add(CardActionKind.Reveal); else { a.Add(CardActionKind.CopyText); a.Add(CardActionKind.StripMarkdown); a.Add(CardActionKind.Pin); } }
            a.Add(CardActionKind.SendAll);
            for (int i = 0; i < deviceCount; i++) a.Add(CardActionKind.SendDevice);
            if (!hasPinboard) a.Add(CardActionKind.Remove);
            return a;
        }
        public static bool IsSafeHttpUrl(string url)
        { Uri u; return Uri.TryCreate(url, UriKind.Absolute, out u) && (u.Scheme == Uri.UriSchemeHttp || u.Scheme == Uri.UriSchemeHttps); }
    }

    static class CardActions
    {
        public static IList<CardActionKind> BuildActions(ClipItem item, bool isLink, int multiSelectCount, bool hasPinboard, int deviceCount)
        { return CardMenuBuilder.BuildActions(item, isLink, multiSelectCount, hasPinboard, deviceCount); }
        public static bool IsHttpLink(string text) { return CardMenuBuilder.IsSafeHttpUrl(text); }
    }

    /// Modifier-aware selection model shared by the drawer and headless tests.
    sealed class CardSelectionState
    {
        readonly List<long> order = new List<long>();
        readonly HashSet<long> selected = new HashSet<long>();
        long anchor;

        public bool Contains(long id) { return selected.Contains(id); }
        public int Count { get { return selected.Count; } }
        public IList<long> SelectedIds { get { return new List<long>(selected); } }

        public void Toggle(IList<long> ids, long id)
        {
            if (ids == null || !ids.Contains(id)) return;
            order.Clear(); order.AddRange(ids);
            if (!selected.Add(id)) selected.Remove(id);
            anchor = id;
        }

        public void SelectAll(IList<long> ids)
        {
            selected.Clear();
            order.Clear();
            if (ids == null) { anchor = 0; return; }
            order.AddRange(ids);
            for (int i = 0; i < order.Count; i++) selected.Add(order[i]);
            anchor = order.Count == 0 ? 0 : order[0];
        }

        public void Click(IList<long> ids, long id, bool ctrl, bool shift)
        {
            if (ids == null) return;
            order.Clear(); order.AddRange(ids);
            int at = order.IndexOf(id);
            if (at < 0) return;
            if (shift && anchor != 0)
            {
                int from = order.IndexOf(anchor);
                if (from < 0) from = at;
                int lo = Math.Min(from, at), hi = Math.Max(from, at);
                selected.Clear();
                for (int i = lo; i <= hi; i++) selected.Add(order[i]);
            }
            else if (ctrl)
            {
                if (!selected.Add(id)) selected.Remove(id);
                anchor = id;
            }
            else
            {
                selected.Clear(); selected.Add(id); anchor = id;
            }
        }

        public void Clear() { selected.Clear(); anchor = 0; }
        public string JoinText(Func<long, string> text)
        {
            var lines = new List<string>();
            foreach (long id in order) if (selected.Contains(id)) lines.Add(text(id) ?? "");
            return string.Join("\n", lines.ToArray());
        }
    }
}
