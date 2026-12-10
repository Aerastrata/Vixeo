using System.Collections.Concurrent;

namespace Vixeo.Server.Sync;

/// <summary>
/// In-memory fan-out hub. Holds, per user, the set of currently open streams.
/// All operations are lock-light: the outer map and each per-user set are
/// concurrent, and publishing just walks the set writing to bounded channels.
/// </summary>
public sealed class SyncHub : ISyncHub
{
    private readonly ConcurrentDictionary<Guid, ConcurrentDictionary<SyncSubscription, byte>> _users = new();

    public SyncSubscription Subscribe(Guid userId)
    {
        var sub = new SyncSubscription();
        var set = _users.GetOrAdd(userId, static _ => new ConcurrentDictionary<SyncSubscription, byte>());
        set[sub] = 0;
        return sub;
    }

    public void Unsubscribe(Guid userId, SyncSubscription subscription)
    {
        if (_users.TryGetValue(userId, out var set))
        {
            set.TryRemove(subscription, out _);
            if (set.IsEmpty)
            {
                // Best-effort cleanup; a racing Subscribe just re-adds the entry.
                _users.TryRemove(userId, out _);
            }
        }

        subscription.Complete();
    }

    public void Publish(Guid userId, SyncEvent evt)
    {
        if (_users.TryGetValue(userId, out var set))
        {
            foreach (var sub in set.Keys)
            {
                sub.TryPublish(evt);
            }
        }
    }

    public bool HasSubscribers(Guid userId) =>
        _users.TryGetValue(userId, out var set) && !set.IsEmpty;
}
