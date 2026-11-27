using System;
using System.Text;

namespace PolaClip
{
    static class TempSessionTests
    {
        static int failures;

        static void Check(bool ok, string name)
        {
            Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
            if (!ok) failures++;
        }

        public static int Run()
        {
            failures = 0;
            byte[] shared = V3.Random(32);
            byte[] room = V3.Random(32);
            string sid = V3.RandomHex32();
            string member = V3.RandomHex32().Substring(0, 16);
            string[] grant = TempSessionCrypto.SealRoomKey(room, shared, sid, member);
            Check(V3.Equal(room, TempSessionCrypto.OpenRoomKey(grant[0], grant[1], shared, sid, member)),
                "temp room key wrap round trip");
            try
            {
                TempSessionCrypto.OpenRoomKey(grant[0], grant[1], shared, sid, "other");
                Check(false, "temp room key wrong AAD rejects");
            }
            catch (Exception) { Check(true, "temp room key wrong AAD rejects"); }

            byte[] inner = Encoding.UTF8.GetBytes("{\"text\":\"hello\"}");
            string[] clip = TempSessionCrypto.SealClip(inner, room, sid, member, "text");
            Check(V3.Equal(inner, TempSessionCrypto.OpenClip(clip[0], clip[1], room, sid, member, "text")),
                "temp clip round trip");
            Check(TempSessionCrypto.FormatCode("ABC123") == "ABC-123", "temp code formatting");
            string relay, parsedSid;
            byte[] parsedKey;
            string link = TempSessionCrypto.BuildInvite("https://relay.example.com/", sid, room);
            Check(TempSessionCrypto.TryParseInvite(link, out relay, out parsedSid, out parsedKey) &&
                  relay == "https://relay.example.com" && parsedSid == sid && V3.Equal(parsedKey, room),
                "temp invite parse/build");
            return failures;
        }
    }
}
