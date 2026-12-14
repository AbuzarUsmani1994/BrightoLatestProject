using System;
using System.Collections.Concurrent;

namespace FOS.Shared
{
    // In-memory login throttling, shared by the SaleOfficer (mobile) and User (backend
    // admin) login paths, kept separate by "scope" so a SaleOfficer username and a User
    // username never share a counter. Deliberately in-memory, not DB-backed: it only
    // needs to blunt online brute-force guessing against the live login endpoint, not
    // survive an app pool recycle - a restart resetting the counters is an acceptable
    // trade-off for not needing a schema change.
    public static class LoginAttemptLimiter
    {
        private const int MaxAttempts = 5;
        private static readonly TimeSpan Window = TimeSpan.FromMinutes(15);

        private class AttemptState
        {
            public int Count;
            public DateTime WindowStart;
        }

        private static readonly ConcurrentDictionary<string, AttemptState> Attempts =
            new ConcurrentDictionary<string, AttemptState>(StringComparer.OrdinalIgnoreCase);

        public static bool IsBlocked(string scope, string userName)
        {
            if (string.IsNullOrEmpty(userName)) return false;

            AttemptState state;
            if (!Attempts.TryGetValue(Key(scope, userName), out state)) return false;

            lock (state)
            {
                if (DateTime.UtcNow - state.WindowStart > Window) return false;
                return state.Count >= MaxAttempts;
            }
        }

        public static void RecordFailure(string scope, string userName)
        {
            if (string.IsNullOrEmpty(userName)) return;

            var state = Attempts.GetOrAdd(Key(scope, userName), _ => new AttemptState { Count = 0, WindowStart = DateTime.UtcNow });
            lock (state)
            {
                if (DateTime.UtcNow - state.WindowStart > Window)
                {
                    state.Count = 0;
                    state.WindowStart = DateTime.UtcNow;
                }
                state.Count++;
            }
        }

        public static void RecordSuccess(string scope, string userName)
        {
            if (string.IsNullOrEmpty(userName)) return;
            AttemptState removed;
            Attempts.TryRemove(Key(scope, userName), out removed);
        }

        private static string Key(string scope, string userName)
        {
            return scope + ":" + userName.Trim().ToLowerInvariant();
        }
    }
}
