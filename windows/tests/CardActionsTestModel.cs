using System;
namespace PolaClip
{
    enum ClipKind { Text, Image }
    sealed class ClipItem
    {
        public ClipKind Kind;
        public string Text = "";
        public bool Secret;
    }
}
