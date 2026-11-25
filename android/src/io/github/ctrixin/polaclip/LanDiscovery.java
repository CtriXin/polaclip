package io.github.ctrixin.polaclip;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Browses {@code _polaclip._tcp.} with the platform {@link NsdManager} (no extra library, no Play Services) so a
 * phone on the same Wi-Fi sees nearby PolaClip v3 hosts (§9.6 TXT {@code v=3}, {@code rt}, and while the owner's
 * pairing window is open {@code pair=1} + {@code n}). v1 / v2 hosts are not shown. Names are display-only: security
 * comes entirely from the §7 commit / reveal + 6-digit SAS typed on the host.
 */
final class LanDiscovery {
    static final String SERVICE_TYPE = "_polaclip._tcp.";

    /** One resolved v3 host. */
    static final class Host {
        final String serviceName, name, rt;
        final int port;
        final List<String> ipv4;
        final boolean pairOpen;

        Host(String serviceName, String name, String rt, int port, List<String> ipv4, boolean pairOpen) {
            this.serviceName = serviceName; this.name = name; this.rt = rt; this.port = port; this.ipv4 = ipv4; this.pairOpen = pairOpen;
        }

        /** {@code http://<private IPv4>:<port>} (only §9.2-allowed LAN addresses), or null while unresolved. */
        String baseUrl() {
            if (port <= 0) return null;
            for (String ip : ipv4) if (V3Crypto.lanHostOk(ip)) return "http://" + ip + ":" + port;
            return null;
        }
    }

    interface Listener { void onHostsChanged(List<Host> hosts, boolean browsing); }

    private final Context app;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Map<String, Host> found = new LinkedHashMap<>();
    private final Deque<NsdServiceInfo> queue = new ArrayDeque<>();
    private NsdManager nsd;
    private NsdManager.DiscoveryListener discovery;
    private boolean resolving = false;
    private boolean browsing = false;

    LanDiscovery(Context ctx, Listener l) {
        this.app = ctx.getApplicationContext();
        this.listener = l;
    }

    void start() {
        if (discovery != null) return;
        try {
            nsd = (NsdManager) app.getSystemService(Context.NSD_SERVICE);
            if (nsd == null) return;
            discovery = new NsdManager.DiscoveryListener() {
                @Override public void onDiscoveryStarted(String serviceType) { main.post(() -> { browsing = true; publish(); }); }
                @Override public void onStartDiscoveryFailed(String serviceType, int errorCode) {
                    main.post(() -> { browsing = false; discovery = null; publish(); });
                }
                @Override public void onStopDiscoveryFailed(String serviceType, int errorCode) {}
                @Override public void onDiscoveryStopped(String serviceType) { main.post(() -> { browsing = false; publish(); }); }
                @Override public void onServiceFound(NsdServiceInfo info) {
                    if (info == null || info.getServiceType() == null || !info.getServiceType().contains("_polaclip._tcp")) return;
                    main.post(() -> { queue.add(info); resolveNext(); });
                }
                @Override public void onServiceLost(NsdServiceInfo info) {
                    if (info == null) return;
                    main.post(() -> { found.remove(info.getServiceName()); publish(); });
                }
            };
            nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery);
        } catch (Exception e) {
            discovery = null;
            browsing = false;
            publish();
        }
    }

    void stop() {
        NsdManager.DiscoveryListener d = discovery;
        discovery = null;
        queue.clear();
        resolving = false;
        browsing = false;
        if (nsd != null && d != null) {
            try { nsd.stopServiceDiscovery(d); } catch (Exception ignored) {}
        }
    }

    // NsdManager (before API 34's service-info callbacks) can resolve one service at a time.
    private void resolveNext() {
        if (resolving || queue.isEmpty() || nsd == null) return;
        final NsdServiceInfo next = queue.poll();
        resolving = true;
        try {
            nsd.resolveService(next, new NsdManager.ResolveListener() {
                @Override public void onResolveFailed(NsdServiceInfo info, int errorCode) {
                    main.post(() -> {
                        resolving = false;
                        if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE) {
                            queue.add(next);
                            main.postDelayed(LanDiscovery.this::resolveNext, 600);
                        } else {
                            resolveNext();
                        }
                    });
                }
                @Override public void onServiceResolved(NsdServiceInfo info) {
                    final Host host = toHost(info);
                    main.post(() -> {
                        resolving = false;
                        if (host != null) {
                            found.put(host.serviceName, host);
                            publish();
                        }
                        resolveNext();
                    });
                }
            });
        } catch (Exception e) {
            resolving = false;
        }
    }

    @SuppressWarnings("deprecation")
    private static Host toHost(NsdServiceInfo info) {
        if (info == null) return null;
        List<String> ipv4 = new ArrayList<>();
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                for (InetAddress a : info.getHostAddresses()) if (a instanceof Inet4Address) ipv4.add(a.getHostAddress());
            }
            InetAddress a = info.getHost();
            if (a instanceof Inet4Address && !ipv4.contains(a.getHostAddress())) ipv4.add(a.getHostAddress());
        } catch (Throwable ignored) {}
        if (!"3".equals(txt(info, "v"))) return null;          // v1 / v2 hosts are not shown (§15)
        String n = txt(info, "n");
        return new Host(info.getServiceName(), n.isEmpty() ? info.getServiceName() : n, txt(info, "rt"), info.getPort(), ipv4,
                "1".equals(txt(info, "pair")));
    }

    private static String txt(NsdServiceInfo info, String key) {
        try {
            Map<String, byte[]> attrs = info.getAttributes();
            byte[] v = attrs == null ? null : attrs.get(key);
            return v == null ? "" : new String(v, StandardCharsets.UTF_8);
        } catch (Throwable t) {
            return "";
        }
    }

    private void publish() {
        if (listener != null) listener.onHostsChanged(new ArrayList<>(found.values()), browsing);
    }
}
