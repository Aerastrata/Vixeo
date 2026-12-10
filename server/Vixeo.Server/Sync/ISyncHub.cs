using System.Threading.Channels;

namespace Vixeo.Server.Sync;

/// <summary>
/// One live subscriber (a single open Sync stream for one device). Reading the
/// channel yields events destined for that device's user.
/// </summary>
public sealed class SyncSubscription
{
    private readonly Channel<SyncEvent> _channel =
        Channel.CreateBounded<SyncEvent>(new BoundedChannelOptions(256)
        {
            // A slow reader shouldn't stall the publisher or grow unbounded;
            // drop the oldest queued event instead. Live state is self-healing —
            // the next tick supersedes a dropped one.
            FullMode = BoundedChannelFullMode.DropOldest,
            SingleReader = true,
            SingleWriter = false,
        });

    public ChannelReader<SyncEvent> Reader => _channel.Reader;

    internal bool TryPublish(in SyncEvent evt) => _channel.Writer.TryWrite(evt);

    internal void Complete() => _channel.Writer.TryComplete();
}

/// <summary>
/// Routes <see cref="SyncEvent"/>s to every open stream belonging to a user.
/// This is the single fan-out point: the preferences controller and the watch
/// broadcaster both publish here, and every Sync stream reads from it.
/// </summary>
public interface ISyncHub
{
    /// <summary>Opens a stream for a user. Dispose via <see cref="Unsubscribe"/>.</summary>
    SyncSubscription Subscribe(Guid userId);

    /// <summary>Closes and removes a previously opened stream.</summary>
    void Unsubscribe(Guid userId, SyncSubscription subscription);

    /// <summary>Fans an event out to all of a user's open streams.</summary>
    void Publish(Guid userId, SyncEvent evt);

    /// <summary>True if the user has at least one open stream (lets publishers skip work).</summary>
    bool HasSubscribers(Guid userId);
}
