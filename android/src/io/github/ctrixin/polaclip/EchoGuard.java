package io.github.ctrixin.polaclip;

import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;

/**
 * Echo-only de-duplication (pure Java, JVM-testable). The old guard treated "any hash seen in the last 15 s" as a
 * duplicate, so copying A → B → A on one device never re-sent A and every other device stayed on B.
 *
 * <ul>
 *   <li><b>Outbound</b>: a local clip is skipped only when it is (1) exactly what PolaClip itself last wrote to the
 *       clipboard and the clipboard has not changed since (an echo), or (2) the same content as the immediately
 *       previous push within {@link #REPEAT_MS} (a watcher re-reading an unchanged clipboard). Anything else —
 *       including A after B — is sent.</li>
 *   <li><b>Inbound</b>: a hub frame is dropped only when the same hash already arrived within {@link #INBOUND_MS}
 *       (replay after reconnect / several hub URLs) AND nothing else arrived in between.</li>
 *   <li><b>Skip</b>: hashes that must never be read into history or broadcast (a copied pairing code / PIN) for
 *       {@link #SKIP_MS}, independent of everything above.</li>
 * </ul>
 */
public final class EchoGuard {
    public static final long REPEAT_MS = 15_000L;
    public static final long INBOUND_MS = 15_000L;
    public static final long SKIP_MS = 70_000L;

    private String echoHash = "";          // what WE last put on the clipboard (no expiry: cleared by a change)
    private String lastPushHash = "";
    private long lastPushAt = 0;
    private String lastInboundHash = "";
    private long lastInboundAt = 0;
    private final Map<String, Long> skip = new HashMap<>();

    /** PolaClip wrote {@code hash} to the system clipboard (remote overwrite, card copy, …). */
    public synchronized void wroteClipboard(String hash) {
        if (hash != null && !hash.isEmpty()) echoHash = hash;
    }

    /** {@code hash} must not enter history or be broadcast for {@link #SKIP_MS} (pairing code / PIN copy). */
    public synchronized void skip(String hash, long now) {
        if (hash == null || hash.isEmpty()) return;
        skip.put(hash, now);
        purge(now);
    }

    public synchronized boolean isSkipped(String hash, long now) {
        purge(now);
        return hash != null && skip.containsKey(hash);
    }

    /**
     * The clipboard watcher / a share wants to push {@code hash}. @return true when it should be sent; the decision
     * is recorded (so call it once per attempt). {@code force}: explicit user action — only the skip list applies.
     */
    public synchronized boolean shouldPush(String hash, long now, boolean force) {
        if (hash == null || hash.isEmpty()) return false;
        if (isSkipped(hash, now)) return false;
        if (!force) {
            if (hash.equals(echoHash)) return false;                                   // our own write, unchanged
            if (hash.equals(lastPushHash) && now - lastPushAt <= REPEAT_MS) return false;
        }
        if (!hash.equals(echoHash)) echoHash = "";      // the clipboard moved on: a later copy of the echo is real
        lastPushHash = hash;
        lastPushAt = now;
        return true;
    }

    /** A clip frame from the hub. @return true when it is new (should be shown / added to history). */
    public synchronized boolean acceptInbound(String hash, long now) {
        if (hash == null || hash.isEmpty()) return true;
        if (hash.equals(lastInboundHash) && now - lastInboundAt <= INBOUND_MS) return false;
        lastInboundHash = hash;
        lastInboundAt = now;
        return true;
    }

    /** New pairing / hub instance: forget everything except the skip list. */
    public synchronized void reset() {
        echoHash = "";
        lastPushHash = "";
        lastPushAt = 0;
        lastInboundHash = "";
        lastInboundAt = 0;
    }

    private void purge(long now) {
        Iterator<Map.Entry<String, Long>> it = skip.entrySet().iterator();
        while (it.hasNext()) if (now - it.next().getValue() > SKIP_MS) it.remove();
    }
}
