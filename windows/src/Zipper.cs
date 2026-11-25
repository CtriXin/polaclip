using System;

namespace PolaClip
{
    public enum ZipperState { Idle, Armed, Pulling, Triggered, Cancelled }

    /// Tunables for the edge zipper. Distances are device pixels, times milliseconds.
    public sealed class ZipperConfig
    {
        public double ArmDwellMs = 120;          // dwell in the hit zone before the pull is armed
        public double ArmMaxSpeed = 80;          // px/s horizontal speed allowed while arming
        public double PullStartPx = 12;          // downward travel that starts the visible zipper
        public double TriggerPx = 56;            // downward travel that completes it (user slider)
        public double TriggerHoldMs = 180;       // time since the pull started
        public double ReversePx = 20;            // upward travel that cancels
        public double LateralExitPx = 24;        // horizontal drift out of the zone that cancels
        public double FlingSpeed = 900;          // px/s instantaneous speed that cancels (a fling is not a pull)
        public double DampLinearFraction = 0.70; // first 70% of the progress bar is linear, the rest resists
    }

    /// The five-state top-to-bottom zipper (Idle -> Armed -> Pulling -> Triggered, or Cancelled).
    /// Pure logic with an injected clock so it can be exercised without a window or a mouse.
    /// Feed it Update() on every pointer sample (about 60 Hz).
    public sealed class ZipperGesture
    {
        public readonly ZipperConfig Config;
        public ZipperState State { get; private set; }
        /// 0..1, how far the zipper bar is pulled (with the damped tail). Valid while Pulling.
        public double Progress { get; private set; }
        /// Raised on every state change.
        public event Action<ZipperState> StateChanged;

        double enterX, enterY, enterAt;
        double pullStartY, pullStartAt, maxY;
        double lastX, lastY, lastAt;
        bool inZoneBefore;
        bool wasDown;
        // After a cancel the user has to leave the zone (or release) before a new attempt can arm,
        // otherwise one fling would instantly re-arm itself under the cursor.
        bool needsExit;

        public ZipperGesture(ZipperConfig config)
        {
            Config = config ?? new ZipperConfig();
            State = ZipperState.Idle;
        }

        /// <param name="nowMs">monotonic clock</param>
        /// <param name="x">pointer x, device pixels</param>
        /// <param name="y">pointer y, device pixels</param>
        /// <param name="inZone">whether the pointer is inside the trigger zone</param>
        /// <param name="buttonDown">any mouse button is down (a drag/resize in progress cancels)</param>
        public void Update(double nowMs, double x, double y, bool inZone, bool buttonDown)
        {
            double dt = Math.Max(1, nowMs - lastAt) / 1000.0;
            double vx = lastAt > 0 ? Math.Abs(x - lastX) / dt : 0;
            double vy = lastAt > 0 ? Math.Abs(y - lastY) / dt : 0;
            bool downEdge = buttonDown && !wasDown;
            bool first = lastAt == 0;
            lastX = x; lastY = y; lastAt = nowMs; wasDown = buttonDown;

            if (State == ZipperState.Triggered) return;   // consumer calls Reset() once it has handled it

            if (State == ZipperState.Cancelled)
            {
                // Silent reset. A new attempt needs a fresh visit to the zone.
                needsExit = inZone;
                SetState(ZipperState.Idle);
                inZoneBefore = inZone;
                return;
            }

            if (State == ZipperState.Idle)
            {
                if (buttonDown) { inZoneBefore = inZone; return; }       // mouse-down drags never arm
                if (!inZone) { needsExit = false; inZoneBefore = false; return; }
                if (needsExit) { inZoneBefore = true; return; }
                if (!inZoneBefore || first)
                {
                    enterX = x; enterY = y; enterAt = nowMs;
                    inZoneBefore = true;
                    return;
                }
                if (nowMs - enterAt >= Config.ArmDwellMs)
                {
                    if (vx < Config.ArmMaxSpeed)
                    {
                        pullStartY = y; maxY = y; pullStartAt = nowMs;
                        Progress = 0;
                        SetState(ZipperState.Armed);
                    }
                    else
                    {
                        // still moving sideways: restart the dwell here
                        enterX = x; enterY = y; enterAt = nowMs;
                    }
                }
                return;
            }

            // ---- Armed / Pulling ----
            if (downEdge || buttonDown) { Cancel(); return; }                     // dragging / resizing a window
            if (!inZone || Math.Abs(x - enterX) > Config.LateralExitPx) { Cancel(); return; } // left the zone sideways / out
            if (vy > Config.FlingSpeed || vx > Config.FlingSpeed) { Cancel(); return; }          // a fling is not a pull
            if (y > maxY) maxY = y;
            if (maxY - y > Config.ReversePx) { Cancel(); return; }               // moved back up

            double down = y - pullStartY;
            if (State == ZipperState.Armed)
            {
                if (down > Config.PullStartPx)
                {
                    pullStartAt = nowMs;      // the 180 ms hold counts from the moment the zipper becomes visible
                    SetState(ZipperState.Pulling);
                }
                else return;
            }

            Progress = Damped(down / Math.Max(1, Config.TriggerPx));
            if (down >= Config.TriggerPx && nowMs - pullStartAt >= Config.TriggerHoldMs)
            {
                Progress = 1;
                SetState(ZipperState.Triggered);
            }
        }

        /// Magnetic damping: the first 70% moves 1:1, the last 30% needs progressively more travel.
        public double Damped(double raw)
        {
            if (raw <= 0) return 0;
            double f = Config.DampLinearFraction;
            if (raw <= f) return raw;
            double extra = raw - f;                  // 0.. beyond
            double room = 1 - f;
            // asymptotic approach so the bar never reaches 100% before Triggered is declared
            return f + room * (1 - Math.Exp(-extra / room * 1.4)) * 0.97;
        }

        public void Cancel()
        {
            if (State == ZipperState.Idle) return;
            Progress = 0;
            needsExit = true;
            SetState(ZipperState.Cancelled);
        }

        /// Back to Idle (after the consumer handled Triggered). The pointer must leave and re-enter the zone to start over.
        public void Reset()
        {
            Progress = 0;
            needsExit = true;
            inZoneBefore = true;
            if (State != ZipperState.Idle) SetState(ZipperState.Idle);
        }

        void SetState(ZipperState s)
        {
            if (State == s) return;
            State = s;
            var h = StateChanged;
            if (h != null) h(s);
        }
    }
}
