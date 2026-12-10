using MediaBrowser.Model.Plugins;

namespace Vixeo.Server.Configuration;

/// <summary>
/// Server-wide options for the Vixeo companion plugin. Kept intentionally small:
/// per-user state (preferences, watch data) lives in the plugin data directory,
/// not here, so it never rides along in the exported config XML.
/// </summary>
public class PluginConfiguration : BasePluginConfiguration
{
    /// <summary>
    /// How often (seconds) an idle Sync stream emits a keep-alive comment so
    /// proxies and load balancers don't reap the long-lived SSE connection.
    /// </summary>
    public int SyncKeepAliveSeconds { get; set; } = 20;

    /// <summary>
    /// When true, playback progress ticks are fanned out live over the Sync
    /// stream. Start/stop events are always sent; progress can be chatty, so it
    /// is throttled (see <see cref="ProgressThrottleSeconds"/>).
    /// </summary>
    public bool BroadcastPlaybackProgress { get; set; } = true;

    /// <summary>
    /// Minimum spacing (seconds) between progress events for a single session,
    /// so a scrubbing client can't flood every other device.
    /// </summary>
    public int ProgressThrottleSeconds { get; set; } = 5;

    /// <summary>
    /// Base URL of the Jellyseerr/Overseerr instance (e.g. https://seerr.example.com).
    /// When set (with a key), the client reaches Seerr through the plugin proxy
    /// and never has to hold the key itself.
    /// </summary>
    public string SeerrUrl { get; set; } = string.Empty;

    /// <summary>
    /// Seerr API key. Held server-side only; the plugin injects it on every
    /// proxied request. Prefer an admin key so requests can be attributed to the
    /// calling user (see <see cref="AttributeRequestsToUser"/>).
    /// </summary>
    public string SeerrApiKey { get; set; } = string.Empty;

    /// <summary>
    /// When true, proxied <c>POST /request</c> calls are stamped with the Seerr
    /// user mapped from the calling Jellyfin account, so requests, quotas and
    /// approvals belong to that user rather than the API key owner (SSO).
    /// </summary>
    public bool AttributeRequestsToUser { get; set; } = true;

    /// <summary>
    /// MDBList API key. Held server-side; when set, the plugin serves aggregated
    /// ratings (IMDb / Rotten Tomatoes / Metacritic / …) through a shared cache
    /// so every client benefits from one warmed lookup instead of each hitting
    /// the upstream API.
    /// </summary>
    public string MdbListApiKey { get; set; } = string.Empty;

    /// <summary>
    /// How long (minutes) an aggregated ratings entry stays cached before a
    /// refresh. Ratings move slowly, so this can be generous.
    /// </summary>
    public int RatingsCacheMinutes { get; set; } = 720;

    /// <summary>
    /// Optional client theme document, served verbatim from <c>/Vixeo/Config</c>
    /// (and <c>/Vixeo/Theme</c>). Whatever JSON the client understands — colors,
    /// accent, branding. Empty means "use the built-in theme".
    /// </summary>
    public string ThemeJson { get; set; } = string.Empty;
}
