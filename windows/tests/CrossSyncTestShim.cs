using System;
using System.Collections.Generic;
using System.IO;

namespace PolaClip
{
    /// The platform-independent test runner intentionally omits Support.cs
    /// (it contains WPF-only clipboard helpers). TempSession only needs the
    /// stable device name, so provide the same singleton contract here.
    sealed partial class CrossSync
    {
        sealed class MemoryStore : IKeyValueStore
        {
            readonly Dictionary<string, string> values = new Dictionary<string, string>();
            public string GetString(string key)
            {
                string value;
                return values.TryGetValue(key, out value) ? value : null;
            }
            public void SetString(string key, string value)
            {
                values[key] = value;
            }
        }

        public static CrossSync Instance
        {
            get { return Holder.Value; }
        }

        static class Holder
        {
            public static readonly CrossSync Value = new CrossSync(
                new MemoryStore(),
                Path.Combine(Path.GetTempPath(), "polaclip-test-instance"),
                0,
                false);
        }
    }
}
