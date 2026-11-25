using System;
using System.Collections.Generic;
using System.Threading;

namespace PolaClip
{
    /// The per-subscriber outbox of the embedded hub. Broadcasting only enqueues (never touches a socket), a
    /// dedicated writer thread drains it, so one stalled phone can never block the others (no head-of-line
    /// blocking). When a subscriber falls too far behind the queue overflows and that subscriber is dropped.
    sealed class FrameQueue
    {
        readonly object gate = new object();
        readonly Queue<byte[]> frames = new Queue<byte[]>();
        readonly int maxFrames;
        readonly long maxBytes;
        long bytes;
        bool closed;

        public FrameQueue(int maxFrames, long maxBytes)
        {
            this.maxFrames = maxFrames;
            this.maxBytes = maxBytes;
        }

        public bool IsClosed { get { lock (gate) { return closed; } } }

        public int Count { get { lock (gate) { return frames.Count; } } }

        /// False when the queue is closed or overflowed (it is then closed: the subscriber must be dropped).
        public bool Enqueue(byte[] frame)
        {
            lock (gate)
            {
                if (closed) return false;
                bool over = frames.Count >= maxFrames || (frames.Count > 0 && bytes + frame.Length > maxBytes);
                if (over)
                {
                    closed = true;
                    frames.Clear();
                    bytes = 0;
                    Monitor.PulseAll(gate);
                    return false;
                }
                frames.Enqueue(frame);
                bytes += frame.Length;
                Monitor.Pulse(gate);
                return true;
            }
        }

        /// Blocks until a frame is available; null once the queue is closed and drained.
        public byte[] Dequeue()
        {
            lock (gate)
            {
                while (frames.Count == 0)
                {
                    if (closed) return null;
                    Monitor.Wait(gate);
                }
                byte[] f = frames.Dequeue();
                bytes -= f.Length;
                return f;
            }
        }

        /// Stops accepting frames but lets the writer drain what is already queued (used to flush a final `revoked` frame).
        public void CloseAfterDrain()
        {
            lock (gate)
            {
                closed = true;
                Monitor.PulseAll(gate);
            }
        }

        public void Close()
        {
            lock (gate)
            {
                closed = true;
                frames.Clear();
                bytes = 0;
                Monitor.PulseAll(gate);
            }
        }
    }
}
