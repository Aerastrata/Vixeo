using System.Collections.Concurrent;
using System.Text.Json;
using MediaBrowser.Controller.Library;
using MediaBrowser.Controller.Session;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace Vixeo.Server.Sync;

/// <summary>
/// Bridges Jellyfin's native playback reporting into the Vixeo Sync stream.
/// Rather than reimplement scrobbling, it subscribes to <see cref="ISessionManager"/>'s
/// authoritative start/progress/stop events and fans a compact payload out to the
/// user's other devices. Progress is throttled per session to keep scrubbing
/// clients from flooding the fan-out.
/// </summary>
public sealed class WatchEventBroadcaster : IHostedService
{
    private readonly ISessionManager _sessions;
    private readonly ISyncHub _hub;
    private readonly ILogger<WatchEventBroadcaster> _logger;
    private readonly ConcurrentDictionary<string, DateTime> _lastProgress = new();

    public WatchEventBroadcaster(
        ISessionManager sessions,
        ISyncHub hub,
        ILogger<WatchEventBroadcaster> logger)
    {
        _sessions = sessions;
        _hub = hub;
        _logger = logger;
    }

    public Task StartAsync(CancellationToken cancellationToken)
    {
        _sessions.PlaybackStart += OnPlaybackStart;
        _sessions.PlaybackProgress += OnPlaybackProgress;
        _sessions.PlaybackStopped += OnPlaybackStopped;
        _logger.LogInformation("Vixeo: watch broadcaster attached to session events");
        return Task.CompletedTask;
    }

    public Task StopAsync(CancellationToken cancellationToken)
    {
        _sessions.PlaybackStart -= OnPlaybackStart;
        _sessions.PlaybackProgress -= OnPlaybackProgress;
        _sessions.PlaybackStopped -= OnPlaybackStopped;
        return Task.CompletedTask;
    }

    private void OnPlaybackStart(object? sender, PlaybackProgressEventArgs e)
        => Emit(SyncEvent.PlaybackStart, e);

    private void OnPlaybackStopped(object? sender, PlaybackStopEventArgs e)
    {
        if (e.Session?.Id is { } sessionId)
        {
            _lastProgress.TryRemove(sessionId, out _);
        }

        Emit(SyncEvent.PlaybackStop, e);
    }

    private void OnPlaybackProgress(object? sender, PlaybackProgressEventArgs e)
    {
        var config = Plugin.Instance?.Configuration;
        if (config is { BroadcastPlaybackProgress: false })
        {
            return;
        }

        // Throttle per session so a scrubbing client emits at most one tick per window.
        var throttle = TimeSpan.FromSeconds(Math.Max(1, config?.ProgressThrottleSeconds ?? 5));
        var sessionKey = e.Session?.Id ?? e.Item?.Id.ToString("N") ?? "unknown";
        var now = DateTime.UtcNow;
        if (_lastProgress.TryGetValue(sessionKey, out var last) && now - last < throttle)
        {
            return;
        }

        _lastProgress[sessionKey] = now;
        Emit(SyncEvent.PlaybackProgress, e);
    }

    private void Emit(string type, PlaybackProgressEventArgs e)
    {
        if (e.Item is null || e.Users is null || e.Users.Count == 0)
        {
            return;
        }

        var payload = new WatchEventPayload
        {
            ItemId = e.Item.Id,
            SessionId = e.Session?.Id,
            DeviceId = e.Session?.DeviceId,
            DeviceName = e.Session?.DeviceName,
            PositionTicks = e.PlaybackPositionTicks,
            RuntimeTicks = e.Item.RunTimeTicks,
            IsPaused = e.IsPaused,
            At = DateTime.UtcNow,
        };

        var json = JsonSerializer.Serialize(payload);
        var evt = new SyncEvent(type, json);

        // A title can be shared by multiple accounts on the box; notify each.
        foreach (var user in e.Users)
        {
            if (_hub.HasSubscribers(user.Id))
            {
                _hub.Publish(user.Id, evt);
            }
        }
    }
}
