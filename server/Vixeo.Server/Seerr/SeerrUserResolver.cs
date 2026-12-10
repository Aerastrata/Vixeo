using System.Collections.Concurrent;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;
using MediaBrowser.Common.Net;
using Microsoft.Extensions.Logging;

namespace Vixeo.Server.Seerr;

/// <summary>
/// Maps a Jellyfin user to their Seerr user id. Jellyseerr records the Jellyfin
/// id it imported each account from (<c>jellyfinUserId</c>); we page the Seerr
/// user list once, build a lookup, and cache it so request attribution (SSO)
/// costs nothing on the hot path. The cache refreshes lazily on a miss or after
/// a short TTL so newly linked accounts are picked up without a restart.
/// </summary>
public sealed class SeerrUserResolver
{
    private static readonly TimeSpan _ttl = TimeSpan.FromMinutes(10);
    private static readonly JsonSerializerOptions _json = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    private readonly IHttpClientFactory _httpClientFactory;
    private readonly ILogger<SeerrUserResolver> _logger;
    private readonly SemaphoreSlim _refreshGate = new(1, 1);

    private ConcurrentDictionary<string, int> _byJellyfinId = new();
    private DateTime _loadedAt = DateTime.MinValue;

    public SeerrUserResolver(IHttpClientFactory httpClientFactory, ILogger<SeerrUserResolver> logger)
    {
        _httpClientFactory = httpClientFactory;
        _logger = logger;
    }

    /// <summary>
    /// Resolves the Seerr user id for a Jellyfin user, or null if the account
    /// isn't linked in Seerr (or Seerr isn't configured).
    /// </summary>
    public async Task<int?> ResolveAsync(Guid jellyfinUserId, CancellationToken cancellationToken)
    {
        var key = Normalize(jellyfinUserId.ToString("N"));

        if (DateTime.UtcNow - _loadedAt < _ttl && _byJellyfinId.TryGetValue(key, out var cached))
        {
            return cached;
        }

        await RefreshAsync(cancellationToken).ConfigureAwait(false);
        return _byJellyfinId.TryGetValue(key, out var id) ? id : null;
    }

    private async Task RefreshAsync(CancellationToken cancellationToken)
    {
        // Coalesce concurrent refreshes; if another just finished, reuse it.
        await _refreshGate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (DateTime.UtcNow - _loadedAt < _ttl && !_byJellyfinId.IsEmpty)
            {
                return;
            }

            var cfg = Plugin.Instance?.Configuration;
            if (cfg is null || string.IsNullOrWhiteSpace(cfg.SeerrUrl) || string.IsNullOrWhiteSpace(cfg.SeerrApiKey))
            {
                return;
            }

            var map = new ConcurrentDictionary<string, int>();
            var client = _httpClientFactory.CreateClient(NamedClient.Default);
            var baseUrl = cfg.SeerrUrl.TrimEnd('/');

            const int pageSize = 100;
            for (var skip = 0; ; skip += pageSize)
            {
                using var req = new HttpRequestMessage(
                    HttpMethod.Get,
                    $"{baseUrl}/api/v1/user?take={pageSize}&skip={skip}");
                req.Headers.TryAddWithoutValidation("X-Api-Key", cfg.SeerrApiKey);

                using var resp = await client.SendAsync(req, cancellationToken).ConfigureAwait(false);
                if (!resp.IsSuccessStatusCode)
                {
                    _logger.LogWarning("Vixeo: Seerr user list returned {Status}", resp.StatusCode);
                    break;
                }

                var page = await resp.Content
                    .ReadFromJsonAsync<SeerrUserPage>(_json, cancellationToken)
                    .ConfigureAwait(false);
                var results = page?.Results;
                if (results is null || results.Count == 0)
                {
                    break;
                }

                foreach (var user in results)
                {
                    if (!string.IsNullOrEmpty(user.JellyfinUserId))
                    {
                        map[Normalize(user.JellyfinUserId)] = user.Id;
                    }
                }

                if (results.Count < pageSize)
                {
                    break;
                }
            }

            _byJellyfinId = map;
            _loadedAt = DateTime.UtcNow;
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Vixeo: failed to refresh Seerr user map");
        }
        finally
        {
            _refreshGate.Release();
        }
    }

    private static string Normalize(string id) => id.Replace("-", string.Empty).ToLowerInvariant();

    private sealed class SeerrUserPage
    {
        [JsonPropertyName("results")]
        public List<SeerrUser>? Results { get; set; }
    }

    private sealed class SeerrUser
    {
        [JsonPropertyName("id")]
        public int Id { get; set; }

        [JsonPropertyName("jellyfinUserId")]
        public string? JellyfinUserId { get; set; }
    }
}
