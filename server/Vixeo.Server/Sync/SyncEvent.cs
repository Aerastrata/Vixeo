using System.Text.Json.Serialization;

namespace Vixeo.Server.Sync;

/// <summary>
/// A single message pushed down a user's live Sync stream. <see cref="Type"/>
/// becomes the SSE <c>event:</c> field so clients can switch on it without
/// parsing the payload, and <see cref="Json"/> is the already-serialized body.
/// </summary>
public readonly record struct SyncEvent(string Type, string Json)
{
    /// <summary>Preferences changed on another device — carries the new version.</summary>
    public const string PreferencesChanged = "preferences";

    /// <summary>Playback started on one of the user's sessions.</summary>
    public const string PlaybackStart = "playback.start";

    /// <summary>Playback progress tick (throttled).</summary>
    public const string PlaybackProgress = "playback.progress";

    /// <summary>Playback stopped.</summary>
    public const string PlaybackStop = "playback.stop";
}

/// <summary>Compact watch-state payload fanned out on playback events.</summary>
public class WatchEventPayload
{
    [JsonPropertyName("itemId")]
    public Guid ItemId { get; set; }

    [JsonPropertyName("sessionId")]
    public string? SessionId { get; set; }

    [JsonPropertyName("deviceId")]
    public string? DeviceId { get; set; }

    [JsonPropertyName("deviceName")]
    public string? DeviceName { get; set; }

    [JsonPropertyName("positionTicks")]
    public long? PositionTicks { get; set; }

    [JsonPropertyName("runtimeTicks")]
    public long? RuntimeTicks { get; set; }

    [JsonPropertyName("isPaused")]
    public bool IsPaused { get; set; }

    [JsonPropertyName("at")]
    public DateTime At { get; set; }
}

/// <summary>Payload for a preferences-changed notification.</summary>
public class PreferencesChangedPayload
{
    [JsonPropertyName("version")]
    public long Version { get; set; }

    [JsonPropertyName("updatedByDevice")]
    public string? UpdatedByDevice { get; set; }

    [JsonPropertyName("updatedAt")]
    public DateTime UpdatedAt { get; set; }
}
