using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using PolaClip;

/// Runtime regression checks for the second Fable review round.
static class FableRound2Tests
{
    static int failures;
    const string Password = "八个字符密码测试";

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) failures++;
    }

    public static int Run()
    {
        failures = 0;
        TestWindowsHostSasConfirmCompletesPairing();
        TestWindowsOwnerRejectsUnverifiedRelayForwardToHub();
        TestWindowsOwnerIgnoresUnauthenticatedDevicesLeft();
        TestWindowsHubAnonymousBodyCapLockedMapsAndAtomicNonce();
        TestWindowsOutboundOffSuppressesPinSyncDigestDeltaWant();
        TestWindowsLocalKOffBlocksSecretPinSend();
        TestWindowsNotSecretUsesKeyedHmacAndClearsLegacy();
        TestWindowsPcVaultMinPassphraseMaxIterMaxFileSize();
        TestWindowsClearAndRetentionRemoveBackupsAndLegacyAndAtomicImport();
        TestWindowsAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI();
        TestWindowsReplicaResetPreventsTombstonesAndRevOverwriteOnRecoverAndUnlock();
        TestWindowsPinSyncV2SkipsIncompatiblePeerVersion();
        TestWindowsPinSyncWantTracksPeerHashAndExpiry();
        TestWindowsPinSyncPeerKRequiresCurrentEpochAndRoster();
        TestWindowsImmediateDigestOnResumeAndPcVaultImport();
        TestWindowsUnaddressedRevokedPreservesMemberGroup();
        TestWindowsSecretDetectorCapsRawInputAt4096();
        TestWindowsSecureStoreAtomicallyReplacesPersistedState();
        return failures;
    }

    public static void TestWindowsHostSasConfirmCompletesPairing()
    {
        const string test = "TestWindowsHostSasConfirmCompletesPairing";
        string dir = V3TestKit.TempDir("fable-sas");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        try
        {
            bool started = owner.CreateGroup("", null) == CreateResult.Ok && owner.TestHubPort > 0;
            Check(started, test + ": owner starts a live LAN hub");
            if (!started) return;

            owner.TestSetLanListenUrl("http://127.0.0.1:" + owner.TestHubPort);
            CheckPairingDecision(owner, "Allow phone", "android", true, test);
            CheckPairingDecision(owner, "Deny phone", "ios", false, test);
        }
        finally
        {
            owner.ClosePairingWindow();
            owner.Stop();
            V3TestKit.Cleanup(dir);
        }
    }

    static void CheckPairingDecision(CrossSync owner, string name, string platform, bool allow, string test)
    {
        int rosterCount = owner.Group.Roster.Count;
        if (!owner.OpenPairingWindow())
        {
            Check(false, test + ": opens pairing window for " + name);
            return;
        }
        using (var joiner = new V3Joiner(name, platform, "lan", null))
        {
            var transport = new V3Joiner.Transport { PairBase = owner.LanListenUrl + "/api/pair" };
            string sas;
            var begun = joiner.Begin(transport, out sas);
            bool matched = begun == V3Joiner.Outcome.Ok && V3.NormalizeSas(sas) == sas && owner.EnterSas(sas);
            var pending = owner.PendingSasConfirm;
            Check(matched && pending != null && pending.Name == name && pending.Platform == platform && pending.Sas == sas,
                test + ": live SAS opens matching pending confirmation for " + name);
            if (!matched || pending == null) return;

            int beforeDecision = owner.TestPairBox.Read(w =>
            {
                byte[] response;
                return w.WaitAnswer(pending.SessionId, DateTime.UtcNow, out response);
            });
            Check(beforeDecision == 0 && owner.Group.Roster.Count == rosterCount,
                test + ": grant stays pending and roster is unchanged for " + name);

            var decision = new System.Threading.Tasks.TaskCompletionSource<bool>();
            owner.ConfirmSas(allow, ok => decision.TrySetResult(ok));
            Check(owner.PendingSasConfirm == null && decision.Task.Wait(5000) && decision.Task.Result == allow,
                test + ": confirmation clears pending and reports " + allow);
            var deadline = DateTime.UtcNow.AddSeconds(5);
            V3.Grant grant;
            var outcome = joiner.Wait(() => DateTime.UtcNow >= deadline, out grant);
            if (allow)
                Check(outcome == V3Joiner.Outcome.Granted && grant != null &&
                      V3.Equal(grant.GroupSecret, owner.Group.GroupSecret) && owner.Group.Entry(grant.DeviceId) != null,
                    test + ": allowed joiner receives the matching group secret");
            else
                Check(outcome == V3Joiner.Outcome.Denied && grant == null && owner.Group.Roster.Count == rosterCount,
                    test + ": denied joiner receives no grant and is not enrolled");
        }
    }

    static V3MemberRecord AddMember(V3GroupState group, string name)
    {
        var member = new V3MemberRecord
        {
            DeviceId = V3.RandomHex32(), DeviceSecret = V3.Random(32), Name = name, Platform = "android"
        };
        group.Members.Add(member);
        group.Roster.Add(new V3.RosterEntry { DeviceId = member.DeviceId, Name = name, Platform = member.Platform, Role = "member" });
        group.RosterRev++;
        return member;
    }

    static V3.Envelope SealClip(V3GroupState group, string sender, ulong seq, string target = "",
        uint? epoch = null, string innerKind = "text", string body = "fable relay clip")
    {
        var envelope = new V3.Envelope
        {
            RoomId = group.RoomId, KeyEpoch = epoch ?? group.Epoch, SenderDeviceId = sender,
            InstanceId = V3.B64u(V3.Random(8)), Seq = seq, Ts = V3Clock.UnixNow(), TargetDeviceId = target,
            Ephemeral = innerKind == "pin" || innerKind == "leave",
            TtlSeconds = innerKind == "pin" || innerKind == "leave" ? 60 : 0
        };
        envelope.Seal(group.GroupKeys().Content, V3.Random(12), V3.BuildInner(innerKind, null, V3.Utf8(body), 0));
        return envelope;
    }

    public static void TestWindowsOwnerRejectsUnverifiedRelayForwardToHub()
    {
        const string test = "TestWindowsOwnerRejectsUnverifiedRelayForwardToHub";
        string dir = V3TestKit.TempDir("fable-forward");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        owner.OutboundSyncEnabled = false;
        try
        {
            if (owner.CreateGroup("", null) != CreateResult.Ok || owner.TestHub == null || !owner.TestHub.IsRunning)
            {
                Check(false, test + ": owner starts a live LAN hub");
                return;
            }
            var group = owner.Group;
            string sender = AddMember(group, "Sender").DeviceId;
            string target = AddMember(group, "Target").DeviceId;
            owner.TestSetGroup(group);

            int published = 0;
            owner.TestHub.OpTrace = operation => { if (operation == "publish") Interlocked.Increment(ref published); };

            var tampered = SealClip(group, sender, 1);
            byte[] ciphertext = V3.B64uDecode(tampered.Ciphertext);
            ciphertext[ciphertext.Length - 1] ^= 1;
            tampered.Ciphertext = V3.B64u(ciphertext);
            owner.Receive(tampered.Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 0, test + ": invalid GCM tag is dropped");

            owner.Receive(SealClip(group, sender, 2, epoch: group.Epoch + 1).Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 0, test + ": wrong epoch is dropped");

            owner.Receive(SealClip(group, V3.RandomHex32(), 3).Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 0, test + ": unknown sender is dropped");

            owner.Receive(SealClip(group, sender, 4, innerKind: "pin", body: "{malformed").Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 0, test + ": authenticated pin envelope with malformed JSON is dropped");

            string digest = PinSyncCore.DigestMessage(new PinSyncCore.State(), false);
            owner.Receive(SealClip(group, sender, 5, innerKind: "pin", body: digest).Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 1, test + ": verified broadcast pin reaches the hub");

            owner.Receive(SealClip(group, sender, 6, target, innerKind: "pin", body: digest).Marshal(), SyncTransportMode.CloudRelay);
            Check(published == 2, test + ": verified targeted pin reaches the hub");
        }
        finally
        {
            owner.Stop();
            V3TestKit.Cleanup(dir);
        }
    }

    public static void TestWindowsOwnerIgnoresUnauthenticatedDevicesLeft()
    {
        const string test = "TestWindowsOwnerIgnoresUnauthenticatedDevicesLeft";
        string dir = V3TestKit.TempDir("fable-devices");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        try
        {
            if (owner.CreateGroup("", null) != CreateResult.Ok)
            {
                Check(false, test + ": owner creates a group");
                return;
            }
            var group = owner.Group;
            string member = AddMember(group, "Member").DeviceId;
            owner.TestSetGroup(group);
            var online = new V3SseEvent { Type = "devices", Data = "{\"devices\":[{\"online\":true,\"device_id\":\"" + member + "\"}]}" };
            var left = new V3SseEvent { Type = "devices", Data = "{\"left\":\"" + member + "\",\"devices\":[]}" };

            Check(owner.TestHandleStreamEvent(online, null, true) && owner.OnlineDevices.Any(d => d.Id == member),
                test + ": relay presence marks the roster member online");
            Check(owner.TestHandleStreamEvent(left, null, true) && owner.OnlineDevices.All(d => d.Id != member),
                test + ": relay departure updates presence");
            bool rotatedOrEvicted = V3TestKit.WaitUntil(() =>
            {
                var current = owner.Group;
                return current.Epoch != 1 || current.Entry(member) == null;
            }, 750);
            Check(!rotatedOrEvicted, test + ": epoch stays 1 and the member remains in the roster");
        }
        finally
        {
            owner.Stop();
            V3TestKit.Cleanup(dir);
        }
    }

    static string AnonymousRequest(string method, string path, int port, int length)
    {
        return method + " " + path + " HTTP/1.1\r\nHost: 127.0.0.1:" + port +
            "\r\nContent-Type: application/json\r\nContent-Length: " + length + "\r\nConnection: close\r\n\r\n";
    }

    public static void TestWindowsHubAnonymousBodyCapLockedMapsAndAtomicNonce()
    {
        const string test = "TestWindowsHubAnonymousBodyCapLockedMapsAndAtomicNonce";
        var group = new V3GroupState { RoomId = V3.RandomHex32(), GroupSecret = V3.Random(32), DeviceId = V3.RandomHex32() };
        var member = AddMember(group, "Member");
        var revoked = AddMember(group, "Revoked");
        byte[] memberKey = V3.DeriveDeviceKeys(group.RoomId, member.DeviceId, member.DeviceSecret).LanAuth;
        byte[] revokedKey = V3.DeriveDeviceKeys(group.RoomId, revoked.DeviceId, revoked.DeviceSecret).LanAuth;
        var context = new LocalWindowsHub.Context
        {
            RoomId = group.RoomId, SelfDeviceId = group.DeviceId, OwnerDeviceId = group.DeviceId,
            Epoch = group.Epoch, RosterRev = group.RosterRev, GroupMac = group.GroupKeys().GroupMac
        };
        context.LanKeys[member.DeviceId] = memberKey;
        context.Revoked.Add(revoked.DeviceId);
        var hub = new LocalWindowsHub(LocalWindowsHub.Mode.OwnerHub, 0, context, null);
        bool started = hub.Start();
        Check(started, test + ": starts the loopback hub");
        if (!started) return;
        try
        {
            int port = hub.BoundPort;
            var health = V3TestKit.Raw(port, AnonymousRequest("GET", "/api/health", port, 16), new byte[16], 3000);
            Check(V3TestKit.Status(health) == 413, test + ": health rejects a 16-byte body with 413");

            var commit = V3TestKit.Raw(port, AnonymousRequest("POST", "/api/pair/commit", port, 9000), null, 3000);
            Check(V3TestKit.Status(commit) == 413, test + ": pair commit rejects declared 9000 bytes before reading the body");

            byte[] body = SealClip(group, member.DeviceId, 1).Marshal();
            string signed = V3TestKit.Signed("POST", "/api/clip", "", body, member.DeviceId, memberKey, null, false, port, V3Clock.UnixNow(), null);
            var statuses = new int[8];
            using (var ready = new CountdownEvent(statuses.Length))
            using (var start = new ManualResetEvent(false))
            {
                var workers = new Thread[statuses.Length];
                for (int i = 0; i < workers.Length; i++)
                {
                    int slot = i;
                    workers[i] = new Thread(() =>
                    {
                        ready.Signal();
                        start.WaitOne();
                        try { statuses[slot] = V3TestKit.Status(V3TestKit.Raw(port, signed, body, 3000)); }
                        catch (IOException) { }
                        catch (System.Net.Sockets.SocketException) { }
                    }) { IsBackground = true };
                    workers[i].Start();
                }
                bool allReady = ready.Wait(3000);
                start.Set();
                bool allFinished = true;
                foreach (var worker in workers) allFinished &= worker.Join(5000);
                Check(allReady && allFinished && statuses.Count(s => s == 200) == 1 && statuses.Count(s => s == 401) == 7,
                    test + ": eight identical signed requests return one 200 and seven 401 (" + string.Join(", ", statuses) + ")");
            }

            string revokedRequest = V3TestKit.Signed("GET", "/api/devices", "", null, revoked.DeviceId, revokedKey, null, false, port, V3Clock.UnixNow(), null);
            string revokedResponse = V3TestKit.Raw(port, revokedRequest, null, 3000);
            Check(V3TestKit.Status(revokedResponse) == 403 && V3.StrOf(V3.ParseObject(V3TestKit.Body(revokedResponse)), "error") == "revoked",
                test + ": revoked device receives 403 revoked");
        }
        finally { hub.Stop(); }
    }

    static PinSyncCore.Item PinItem(string text, bool secret = false)
    {
        return new PinSyncCore.Item
        {
            Id = Guid.NewGuid().ToString("D"), By = V3.RandomHex32(), Rev = 1000,
            Gid = secret ? PinSyncCore.GroupSecret : PinSyncCore.GroupCommon, Text = text, Secret = secret
        };
    }

    static byte[] WantItem(string id)
    {
        return V3.Utf8(PinSyncCore.DeltaMessage(null, null, null, new List<string> { id }, false));
    }

    public static void TestWindowsOutboundOffSuppressesPinSyncDigestDeltaWant()
    {
        const string test = "TestWindowsOutboundOffSuppressesPinSyncDigestDeltaWant";
        string peer = V3.RandomHex32();
        var sent = new List<byte[]>();
        var engine = new PinSyncEngine { OutboundEnabled = () => false };
        engine.SendRaw = (body, target, lanOnly) => { sent.Add(body); return new PinSendOutcome(); };

        var local = PinItem("local pin");
        var store = new PinSyncCore.State();
        store.I.Add(local);
        engine.PullFromStore(store);
        engine.ScheduleDigest(0);
        engine.Tick();

        var peerState = new PinSyncCore.State();
        peerState.I.Add(PinItem("different peer pin"));
        engine.HandleMessage(peer, "peer-instance", V3.Utf8(PinSyncCore.DigestMessage(peerState, false)));
        engine.HandleMessage(peer, "peer-instance", V3.Utf8(PinSyncCore.IndexMessage(peerState, PinSyncCore.ScopeCommon)));
        engine.HandleMessage(peer, "peer-instance", WantItem(local.Id));
        // Allow the local-edit debounce and the longest jittered index reply to become due.
        Thread.Sleep(3100);
        engine.Tick();
        Check(sent.Count == 0 && engine.State.FindItem(local.Id) != null,
            test + ": digest, local edit, peer digest/index, and explicit want produce zero sends while off");

        engine.OutboundEnabled = () => true;
        engine.HandleMessage(peer, "peer-instance", WantItem(local.Id));
        engine.Tick();
        Check(sent.Count == 1 && sent.Select(PinSyncCore.ParseBody).Any(m =>
            m != null && m.T == "delta" && m.I.Any(i => i.Id == local.Id && i.Text == local.Text)),
            test + ": enabling outbound allows the same want to receive the local pin");
    }

    public static void TestWindowsLocalKOffBlocksSecretPinSend()
    {
        const string test = "TestWindowsLocalKOffBlocksSecretPinSend";
        string peer = V3.RandomHex32();
        var sent = new List<byte[]>();
        var engine = new PinSyncEngine
        {
            OutboundEnabled = () => true, KEnabled = () => false,
            OnlinePeerIds = () => new HashSet<string> { peer }
        };
        engine.SendRaw = (body, target, lanOnly) => { sent.Add(body); return new PinSendOutcome(); };

        var secret = PinItem("original secret", true);
        var state = new PinSyncCore.State { Fk = 500 };
        state.I.Add(secret);
        engine.LoadReplica(state);
        var peerState = new PinSyncCore.State();
        byte[] peerDigest = V3.Utf8(PinSyncCore.DigestMessage(peerState, true));
        engine.HandleMessage(peer, "peer-instance", peerDigest);
        engine.HandleMessage(peer, "peer-instance", WantItem(secret.Id));
        var edit = state.Clone();
        edit.I[0].Text = "edited secret";
        engine.PullFromStore(edit);
        engine.ScheduleDigest(0);
        Thread.Sleep(3100);
        engine.Tick();
        Check(engine.State.Fk == 500 && engine.State.FindItem(secret.Id).Text == "edited secret" &&
              sent.Count > 0 && sent.All(body =>
              {
                  var message = PinSyncCore.ParseBody(body);
                  return message != null && !message.HasK && message.Scope != PinSyncCore.ScopeSecret &&
                         !V3.Has(V3.ParseObject(body), "fk") && message.I.All(i => !i.Secret);
              }),
            test + ": local k-off suppresses secret edits, explicit wants, and fk even for a k-enabled peer");

        sent.Clear();
        engine.KEnabled = () => true;
        engine.HandleMessage(peer, "peer-instance", WantItem(secret.Id));
        engine.Tick();
        Check(sent.Select(PinSyncCore.ParseBody).Any(m => m != null && m.I.Any(i => i.Secret && i.Id == secret.Id && i.Text == "edited secret")),
            test + ": enabling local k allows the same peer to request the edited secret");
    }

    public static void TestWindowsNotSecretUsesKeyedHmacAndClearsLegacy()
    {
        const string test = "TestWindowsNotSecretUsesKeyedHmacAndClearsLegacy";
        string dir = V3TestKit.TempDir("fable-settings");
        try
        {
            SecretOverrides.SetTestKey(Encoding.UTF8.GetBytes("01234567890123456789012345678901"));
            string a = SecretOverrides.Hash("password");
            SecretOverrides.SetTestKey(Encoding.UTF8.GetBytes("12345678901234567890123456789012"));
            string b = SecretOverrides.Hash("password");
            Check(a != null && b != null && a != b && a != Convert.ToBase64String(V3.Sha256(V3.Utf8("password"))),
                test + ": keyed HMAC differs from legacy SHA-256");
            Check(!SecretOverrides.Effective(true, false, SecretOverrides.Add("", "password"), "password"),
                test + ": matching text is unmasked");

            string path = Path.Combine(dir, "settings.ini");
            var settings = new SettingsFileStore(path);
            settings.SetString("NotSecretHashes", "legacy");
            settings.ClearLegacySecretHashes();
            Check(new SettingsFileStore(path).GetString("NotSecretHashes") == null, test + ": legacy setting is cleared on disk");
        }
        finally
        {
            SecretOverrides.SetTestKey(null);
            V3TestKit.Cleanup(dir);
        }
    }

    public static void TestWindowsPcVaultMinPassphraseMaxIterMaxFileSize()
    {
        const string test = "TestWindowsPcVaultMinPassphraseMaxIterMaxFileSize";
        Check(!PinSyncCore.ValidVaultPassphrase("短") && PinSyncCore.ValidVaultPassphrase(Password),
            test + ": Unicode passphrase minimum is enforced");
        string iterations = (PinSyncCore.VaultMaxIter + 1).ToString(CultureInfo.InvariantCulture);
        string invalid = "{\"format\":\"pcvault\",\"v\":1,\"kdf\":\"PBKDF2-SHA256\",\"iterations\":" + iterations +
            ",\"salt\":\"AAAAAAAAAAAAAAAAAAAAAA\",\"nonce\":\"AAAAAAAAAAAAAAAA\",\"payload\":\"AAAAAAAAAAAAAAAAAAAAAAAA\"}";
        try
        {
            PinSyncCore.OpenVault(V3.Utf8(invalid), PinSyncCore.VaultPassword(Password));
            Check(false, test + ": excessive iterations rejected");
        }
        catch (PinSyncCore.PinSyncException ex)
        {
            Check(ex.Kind == PinSyncCore.VaultFormatError, test + ": excessive iterations rejected as format error");
        }

        string dir = V3TestKit.TempDir("fable-vault-size");
        try
        {
            string oversized = Path.Combine(dir, "oversized.pcvault");
            using (var file = File.Create(oversized)) file.SetLength(64L * 1024 * 1024 + 1);
            var store = new PinboardStore(new PinboardVaultV2(Path.Combine(dir, "pinboard2.dat"), Path.Combine(dir, "pinboard.dat")));
            string error;
            Check(!store.ImportEncryptedFile(oversized, Password, out error) && error == "备份文件超过 64 MiB 限制",
                test + ": import rejects files over 64 MiB");
        }
        finally { V3TestKit.Cleanup(dir); }
    }

    public static void TestWindowsClearAndRetentionRemoveBackupsAndLegacyAndAtomicImport()
    {
        const string test = "TestWindowsClearAndRetentionRemoveBackupsAndLegacyAndAtomicImport";
        string dir = V3TestKit.TempDir("fable-vault-import");
        try
        {
            string main = Path.Combine(dir, "pinboard2.dat"), legacy = Path.Combine(dir, "pinboard.dat");
            var store = new PinboardStore(new PinboardVaultV2(main, legacy));
            store.Pin("keep this note", "Note", "常用", "test", false);
            store.Pin("keep this secret", "Secret", "密钥", "test", true);
            string before = PinSyncCore.StateFingerprint(store.SyncSnapshot());
            byte[] persisted = File.ReadAllBytes(main);
            Check(store.AllItems.Count == 2, test + ": store starts with two live items");

            var incoming = new PinSyncCore.State();
            incoming.I.Add(PinItem("replacement"));
            string valid = PinboardVaultV2.PcVaultSeal(Encoding.UTF8.GetString(PinSyncCore.VaultPlaintext(incoming, 1, false)), Password);
            string error;
            Check(!store.ImportEncrypted(valid, "wrong passphrase", out error) && error != null &&
                  before == PinSyncCore.StateFingerprint(store.SyncSnapshot()) && persisted.SequenceEqual(File.ReadAllBytes(main)),
                test + ": bad passphrase leaves live items and the persisted vault byte-identical");

            for (int i = 0; i < 400; i++) incoming.I.Add(PinItem("overflow " + i));
            string overflow = PinboardVaultV2.PcVaultSeal(Encoding.UTF8.GetString(PinSyncCore.VaultPlaintext(incoming, 1, false)), Password);
            Check(!store.ImportEncrypted(overflow, Password, out error) && error == "备份中的分组或条目数量超出上限" &&
                  before == PinSyncCore.StateFingerprint(store.SyncSnapshot()) && persisted.SequenceEqual(File.ReadAllBytes(main)),
                test + ": 401-item import leaves live items and the persisted vault byte-identical");

            File.WriteAllBytes(legacy, new byte[] { 1 });
            var backups = Enumerable.Range(1, 3).Select(i => main + ".bak" + i).ToArray();
            foreach (var backup in backups) File.WriteAllBytes(backup, new byte[] { 1 });
            Check(PinboardRetention.ShouldClear(PinboardRetention.ClearOnLaunch, "1", "1") && store.WipeContents() &&
                  store.AllItems.Count == 0 && !File.Exists(legacy) && backups.All(path => !File.Exists(path)),
                test + ": clear-on-launch wipe removes live items, legacy vault and all three backups");
            var reopened = new PinboardStore(new PinboardVaultV2(main, legacy));
            Check(!reopened.IsLocked && reopened.AllItems.Count == 0, test + ": empty vault survives reload");
        }
        finally { V3TestKit.Cleanup(dir); }
    }
    static void TestWindowsAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI()
    {
        const string test = "TestWindowsAuthenticatedLeaveEnvelopeRotatesEpochAndDevicesLeftMarksUI";
        string dir = V3TestKit.TempDir("round3-leave");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        try
        {
            if (owner.CreateGroup("", null) != CreateResult.Ok) { Check(false, test + ": owner setup"); return; }
            var group = owner.Group;
            var member = AddMember(group, "Leaving member");
            owner.TestSetGroup(group);
            var left = new V3SseEvent { Type = "devices", Data = "{\"left\":" + V3.JsonString(member.DeviceId) + ",\"devices\":[]}" };
            owner.TestHandleStreamEvent(left, null, true);
            Check(owner.RelayReportedLeft.Contains(member.DeviceId) && owner.Group.Epoch == group.Epoch &&
                owner.Group.Entry(member.DeviceId) != null, test + ": relay hint marks the Settings model without removing the member");
            var online = new V3SseEvent { Type = "devices", Data = "{\"devices\":[{\"online\":true,\"device_id\":" + V3.JsonString(member.DeviceId) + "}]}" };
            owner.TestHandleStreamEvent(online, null, true);
            Check(!owner.RelayReportedLeft.Contains(member.DeviceId), test + ": online update clears the marker");
            owner.TestHandleStreamEvent(left, null, true);
            owner.TestReceive(SealClip(group, member.DeviceId, 1).Marshal(), SyncTransportMode.CloudRelay);
            Check(!owner.RelayReportedLeft.Contains(member.DeviceId), test + ": authenticated traffic clears the marker");
            owner.TestHandleStreamEvent(left, null, true);

            int clips = 0;
            owner.OnRemote = clip => clips++;
            Func<string, string> payload = proof => "{\"v\":3,\"device_id\":" + V3.JsonString(member.DeviceId) +
                ",\"epoch\":" + V3.Dec(group.Epoch) + ",\"proof\":" + V3.JsonString(proof) + "}";
            var forged = SealClip(group, member.DeviceId, 2, group.DeviceId, null, "leave", payload(V3.B64u(new byte[32])));
            owner.TestReceive(forged.Marshal(), SyncTransportMode.CloudRelay);
            Check(owner.Group.Epoch == group.Epoch && owner.Group.Entry(member.DeviceId) != null &&
                owner.RelayReportedLeft.Contains(member.DeviceId) && clips == 0, test + ": forged proof is rejected before clipboard handling");

            var wrap = V3.DeriveDeviceKeys(group.RoomId, member.DeviceId, member.DeviceSecret).Wrap;
            string validProof = V3.B64u(V3.Hmac(wrap, V3.Utf8("POLA3-LEAVE\n" + group.RoomId + "\n" + member.DeviceId + "\n" + V3.Dec(group.Epoch))));
            var valid = SealClip(group, member.DeviceId, 3, group.DeviceId, null, "leave", payload(validProof));
            owner.TestReceive(valid.Marshal(), SyncTransportMode.CloudRelay);
            owner.TestReceive(valid.Marshal(), SyncTransportMode.CloudRelay);
            Check(owner.Group.Epoch == group.Epoch + 1 && owner.Group.Entry(member.DeviceId) == null &&
                !owner.RelayReportedLeft.Contains(member.DeviceId) && clips == 0, test + ": valid proof rotates once and never produces a clip");
        }
        finally { owner.Stop(); V3TestKit.Cleanup(dir); }
    }

    static void TestWindowsReplicaResetPreventsTombstonesAndRevOverwriteOnRecoverAndUnlock()
    {
        const string test = "TestWindowsReplicaResetPreventsTombstonesAndRevOverwriteOnRecoverAndUnlock";
        string dir = V3TestKit.TempDir("round3-replica");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        string main = Path.Combine(dir, "pinboard2.dat"), legacy = Path.Combine(dir, "pinboard.dat");
        try
        {
            if (owner.CreateGroup("", null) != CreateResult.Ok) { Check(false, test + ": owner setup"); return; }
            var group = owner.Group;
            var peer = AddMember(group, "Peer");
            owner.TestSetGroup(group);
            var original = PinItem("older backup edit");
            var previous = original.Clone();
            previous.Rev++;
            previous.Text = "local edit after backup";
            var added = PinItem("local item added after backup");
            var before = new PinSyncCore.State { I = new List<PinSyncCore.Item> { previous, added } };
            var saved = new PinboardStore(new PinboardVaultV2(main, legacy));
            string error;
            saved.ReplaceWithReplica(new PinSyncCore.State { I = new List<PinSyncCore.Item> { original } }, true, out error);
            byte[] backup = File.ReadAllBytes(main);
            var engine = owner.TestPinSync;
            var sent = new System.Collections.Concurrent.ConcurrentQueue<PinSyncCore.Msg>();
            engine.SendRaw = (body, target, lanOnly) => { sent.Enqueue(PinSyncCore.ParseBody(body)); return new PinSendOutcome(); };
            foreach (bool unlock in new[] { false, true })
            {
                string unlockMain = Path.Combine(dir, "locked-vault.dat");
                if (unlock) File.WriteAllBytes(unlockMain, new byte[] { 1 });
                else
                {
                    saved.ReplaceWithReplica(before, true, out error);
                    File.WriteAllBytes(main + ".bak1", backup);
                }
                var store = unlock ? new PinboardStore(new PinboardVaultV2(unlockMain, legacy)) : saved;
                Check(store.IsLocked == unlock, test + (unlock ? ": starts locked" : ": starts with newer local replica"));
                owner.LoadPinReplica(before.Clone());
                owner.BindPinReplicaEvents(store);
                store.Changed += () => { if (!store.IsLocked) owner.PinStoreChanged(store.SyncSnapshot()); };
                owner.OnPinState = state => { string ignored; store.ReplaceWithReplica(state, false, out ignored); };
                if (unlock) File.WriteAllBytes(unlockMain, backup);
                bool recovered = unlock ? store.RetryLoad() : store.RecoverFromBackup() == ".bak1";
                string phase = unlock ? "unlock" : "recover";
                var loaded = engine.State.FindItem(original.Id);
                Check(recovered && loaded != null && loaded.Rev == original.Rev && loaded.Text == original.Text &&
                    engine.State.FindItem(added.Id) == null, test + ": " + phase + " preserves backup revisions without synthetic deletions" +
                    " (restored=" + recovered + ", rev=" + (loaded == null ? "-" : V3.Dec(loaded.Rev)) + ")");

                engine.HandleMessage(peer.DeviceId, "replica", WantItem(added.Id));
                Thread.Sleep(1200);
                engine.Tick();
                Check(sent.All(m => m.G.All(g => !g.Del) && m.I.All(it => !it.Del)),
                    test + ": " + phase + " emits zero outgoing tombstones");

                var remote = original.Clone();
                remote.Rev += 5;
                remote.By = peer.DeviceId;
                remote.Text = "peer edit with higher rev";
                engine.HandleMessage(peer.DeviceId, "replica", V3.Utf8(PinSyncCore.DeltaMessage(null,
                    new List<PinSyncCore.Item> { remote }, null, null, false)));
                var won = store.SyncSnapshot().FindItem(remote.Id);
                Check(won != null && won.Rev == remote.Rev && won.Text == remote.Text, test + ": " + phase + " accepts the higher peer revision");
            }
        }
        finally { owner.Stop(); V3TestKit.Cleanup(dir); }
    }

    static void TestWindowsPinSyncV2SkipsIncompatiblePeerVersion()
    {
        const string test = "TestWindowsPinSyncV2SkipsIncompatiblePeerVersion";
        var sent = new List<PinSyncCore.Msg>();
        var engine = new PinSyncEngine { KEnabled = () => true };
        engine.SendRaw = (body, target, lanOnly) => { sent.Add(PinSyncCore.ParseBody(body)); return new PinSendOutcome(); };
        string peer = V3.RandomHex32();
        var secret = PinItem("local secret", true);
        engine.LoadReplica(new PinSyncCore.State { I = new List<PinSyncCore.Item> { secret } });
        var peerRecord = PinItem("peer pin");
        var peerState = new PinSyncCore.State { I = new List<PinSyncCore.Item> { peerRecord } };
        string[] oldBodies =
        {
            PinSyncCore.DigestMessage(peerState, true), PinSyncCore.IndexMessage(peerState, "c"),
            PinSyncCore.DeltaMessage(null, peerState.I, null, null, false)
        };
        foreach (var body in oldBodies) engine.HandleMessage(peer, "pin-v1", V3.Utf8(body.Replace("\"v\":2", "\"v\":1")));
        engine.HandleMessage(peer, "pin-v2", WantItem(secret.Id));
        engine.Tick();
        Check(sent.Count == 0 && engine.State.FindItem(peerRecord.Id) == null,
            test + ": v1 digest/index/delta cannot affect peer_k, create a want or merge a record");
        engine.HandleMessage(peer, "pin-v2", V3.Utf8(PinSyncCore.DigestMessage(peerState, true)));
        engine.HandleMessage(peer, "pin-v2", WantItem(secret.Id));
        engine.Tick();
        Check(sent.Any(m => m.I.Any(it => it.Id == secret.Id && it.Secret)),
            test + ": equivalent v2 negotiation enables the authenticated peer's secret request");
    }

    static void TestWindowsPinSyncWantTracksPeerHashAndExpiry()
    {
        const string test = "TestWindowsPinSyncWantTracksPeerHashAndExpiry";
        long now = 1000;
        string a = V3.RandomHex32(), b = V3.RandomHex32();
        var engine = new PinSyncEngine { NowMs = () => now };
        var wants = new List<string>();
        engine.SendRaw = (body, target, lanOnly) =>
        {
            if (PinSyncCore.ParseBody(body).WantI.Count != 0) wants.Add(target);
            return new PinSendOutcome();
        };
        var advertised = PinItem("advertised");
        var indexed = new PinSyncCore.State { I = new List<PinSyncCore.Item> { advertised } };
        Action<string> index = peer =>
        {
            engine.HandleMessage(peer, "index", V3.Utf8(PinSyncCore.IndexMessage(indexed, "c")));
            engine.Tick();
        };
        index(a);
        index(b);
        Check(wants.SequenceEqual(new[] { a }), test + ": only the first peer gets an inflight want");
        engine.PeersDisconnected(new[] { a });
        index(b);
        now += 30000;
        index(a);
        Check(wants.SequenceEqual(new[] { a, b, a }), test + ": disconnect and TTL release the ID to a different peer");

        var invalid = advertised.Clone();
        invalid.Text = "";
        engine.HandleMessage(a, "delta", V3.Utf8(PinSyncCore.DeltaMessage(null, new List<PinSyncCore.Item> { invalid }, null, null, false)));
        index(a);
        index(b);
        Check(wants.SequenceEqual(new[] { a, b, a, b }), test + ": invalid reply suppresses the advertised hash for its sender only");

        engine.PeersDisconnected(new[] { b });
        advertised.Text = "different advertisement";
        index(a);
        Check(wants.Count == 5 && wants.Last() == a, test + ": a changed hash can be requested immediately");
        engine.HandleMessage(a, "delta", V3.Utf8(PinSyncCore.DeltaMessage(null, new List<PinSyncCore.Item> { invalid }, null, null, false)));
        index(a);
        now += 600000;
        index(a);
        Check(wants.Count == 6 && wants.Last() == a, test + ": mismatch suppression expires after 10 minutes");
    }

    static void TestWindowsPinSyncPeerKRequiresCurrentEpochAndRoster()
    {
        const string test = "TestWindowsPinSyncPeerKRequiresCurrentEpochAndRoster";
        string peer = V3.RandomHex32();
        bool active = true;
        uint epoch = 1;
        var engine = new PinSyncEngine { KEnabled = () => true, CurrentEpoch = () => epoch, IsActivePeer = id => active && id == peer };
        int secrets = 0;
        engine.SendRaw = (body, target, lanOnly) =>
        {
            if (PinSyncCore.ParseBody(body).I.Any(i => i.Secret)) secrets++;
            return new PinSendOutcome();
        };
        var secret = PinItem("secret for current peers", true);
        engine.LoadReplica(new PinSyncCore.State { I = new List<PinSyncCore.Item> { secret } });
        byte[] digest = V3.Utf8(PinSyncCore.DigestMessage(new PinSyncCore.State(), true));
        Action want = () => engine.HandleMessage(peer, "peer", WantItem(secret.Id));
        engine.HandleMessage(peer, "peer", digest);
        want();
        engine.Tick();
        epoch++;
        engine.OnEpochChange();
        engine.HandleMessage(peer, "old-epoch", digest, epoch - 1);
        want();
        engine.Tick();
        Check(secrets == 1, test + ": rekey rejects stale negotiation and requires a fresh digest");
        engine.HandleMessage(peer, "peer", digest);
        want();
        active = false;
        engine.Tick();
        active = true;
        want();
        engine.Tick();
        Check(secrets == 1, test + ": roster removal blocks queued secrets and prunes eligibility");
    }

    static void TestWindowsImmediateDigestOnResumeAndPcVaultImport()
    {
        const string test = "TestWindowsImmediateDigestOnResumeAndPcVaultImport";
        string dir = V3TestKit.TempDir("round3-digest");
        var owner = V3TestKit.Engine(dir, "Owner PC");
        try
        {
            var store = new PinboardStore(new PinboardVaultV2(Path.Combine(dir, "pinboard2.dat"), Path.Combine(dir, "pinboard.dat")));
            owner.BindPinReplicaEvents(store);
            var sent = new System.Collections.Concurrent.ConcurrentQueue<PinSyncCore.Msg>();
            owner.TestPinSync.SendRaw = (body, target, lanOnly) => { sent.Enqueue(PinSyncCore.ParseBody(body)); return new PinSendOutcome(); };
            owner.OutboundSyncEnabled = false;
            owner.TestPinSync.Tick();
            owner.OutboundSyncEnabled = true;
            owner.TestPinSync.Tick();
            Check(sent.Count(m => m.T == "digest") == 1, test + ": re-enabling outbound schedules a digest for the next tick");

            var state = new PinSyncCore.State { I = new List<PinSyncCore.Item> { PinItem("imported pin") } };
            string envelope = PinboardVaultV2.PcVaultSeal(Encoding.UTF8.GetString(PinSyncCore.VaultPlaintext(state, 1, false)), Password);
            string error;
            bool imported = store.ImportEncrypted(envelope, Password, out error);
            owner.TestPinSync.Tick();
            int count; string hash;
            PinSyncCore.Digest(state, "c", out count, out hash);
            Check(imported && sent.Count(m => m.T == "digest") == 2 && sent.Last().Hc == hash,
                test + ": successful import schedules a digest using the imported replica");
        }
        finally { owner.Stop(); V3TestKit.Cleanup(dir); }
    }

    static void TestWindowsUnaddressedRevokedPreservesMemberGroup()
    {
        const string test = "TestWindowsUnaddressedRevokedPreservesMemberGroup";
        string dir = V3TestKit.TempDir("round3-revoked");
        var member = V3TestKit.Engine(dir, "Member");
        var group = new V3GroupState { RoomId = V3.RandomHex32(), DeviceId = V3.RandomHex32(),
            OwnerDeviceId = V3.RandomHex32(), GroupSecret = V3.Random(32), DeviceSecret = V3.Random(32), Epoch = 1 };
        try
        {
            member.TestSetGroup(group);
            var untargeted = new V3SseEvent { Type = "revoked", Data = "{\"reason\":\"kicked\"}" };
            Check(member.TestHandleStreamEvent(untargeted, null, true) && member.IsPaired, test + ": missing device_id cannot wipe group keys");
            var targeted = new V3SseEvent { Type = "revoked", Data = "{\"reason\":\"kicked\",\"device_id\":" + V3.JsonString(group.DeviceId) + "}" };
            Check(!member.TestHandleStreamEvent(targeted, null, true) && !member.IsPaired, test + ": a revocation addressed to this member wipes keys");
        }
        finally { member.Stop(); V3TestKit.Cleanup(dir); }
    }

    static void TestWindowsSecretDetectorCapsRawInputAt4096()
    {
        const string test = "TestWindowsSecretDetectorCapsRawInputAt4096";
        string sample = "password=Fake1234!";
        string exact = sample.PadRight(4096);
        Check(SecretDetector.LooksSecret(exact) && !SecretDetector.LooksSecret(exact + " ") &&
            !SecretDetector.LooksSecret(sample + new string('a', 4096)),
            test + ": recognizes input at the limit and refuses longer input including whitespace");
    }

    static void TestWindowsSecureStoreAtomicallyReplacesPersistedState()
    {
        const string test = "TestWindowsSecureStoreAtomicallyReplacesPersistedState";
        string dir = V3TestKit.TempDir("round3-secure-store");
        var owner = V3TestKit.Engine(dir, "Owner");
        try
        {
            if (owner.CreateGroup("", null) != CreateResult.Ok) { Check(false, test + ": owner setup"); return; }
            var initial = owner.Group;
            var replaced = initial.Clone();
            replaced.Epoch++;
            replaced.GroupSecret = V3.Random(32);
            bool saved = V3SecureStore.Save(initial, dir) && V3SecureStore.Save(replaced, dir);
            var reopened = V3SecureStore.Load(dir);
            Check(saved && reopened != null && reopened.Epoch == replaced.Epoch &&
                V3.Equal(reopened.GroupSecret, replaced.GroupSecret) && Directory.GetFiles(dir, "*.tmp").Length == 0,
                test + ": create and replacement are readable and leave no temporary file");
        }
        finally { owner.Stop(); V3TestKit.Cleanup(dir); }
    }

}
