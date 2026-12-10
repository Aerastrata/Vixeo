using System.Collections.Concurrent;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;
using MediaBrowser.Common.Net;
using Microsoft.Extensions.Logging;

namespace Vixeo.Server.Ratings;

/// <summary>
/// Aggregated ratings for a title, normalized from MDBList's per-source list
/// into the handful of scores a client actually shows. Nullable throughout —
/// a source simply may not carry a given title.
/// </summary>
public class VixeoRatings
{
    [JsonPropertyName("tmdbId")]
    public int TmdbId { get; set; }

    [JsonPropertyName("mediaType")]
    public string MediaType { get; set; } = "movie";

    [JsonPropertyName("imdb")]
    public double? Imdb { get; set; }

    [JsonPropertyName("tmdb")]
    public double? Tmdb { get; set; }

    [JsonPropertyName("rottenTomatoes")]
    public double? RottenTomatoes { get; set; }

    [JsonPropertyName("rottenTomatoesAudience")]
    public double? RottenTomatoesAudience { get; set; }

    [JsonPropertyName("metacritic")]
    public double? Metacritic { get; set; }

    [JsonPropertyName("letterboxd")]
    public double? Letterboxd { get; set; }

    [JsonPropertyName("trakt")]
    public double? Trakt { get; set; }
}

/// <summary>
/// Fetches and caches aggregated ratings from MDBList, keyed by media type +
/// TMDB id. One warmed entry is shared by every client, so a popular title's
/// ratings are looked up upstream at most once per TTL. The MDBList key lives in
/// plugin config and never reaches the client.
/// </summary>
public sealed class RatingsService
{
    private static readonly JsonSerializerOptions _json = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    private readonly IHttpClientFactory _httpClientFactory;
    private readonly ILogger<RatingsService> _logger;
    private readonly ConcurrentDictionary<string, (DateTime At, VixeoRatings? Value)> _cache = new();

    public RatingsService(IHttpClientFactory httpClientFactory, ILogger<RatingsService> logger)
    {
        _httpClientFactory = httpClientFactory;
        _logger = logger;
    }

    /// <summary>
    /// Returns ratings for a title, or null when MDBList isn't configured or has
    /// nothing for it. <paramref name="mediaType"/> is "movie" or "show".
    /// </summary>
    public async Task<VixeoRatings?> GetAsync(string mediaType, int tmdbId, CancellationToken cancellationToken)
    {
        var cfg = Plugin.Instance?.Configuration;
        if (cfg is null || string.IsNullOrWhiteSpace(cfg.MdbListApiKey))
        {
            return null;
        }

        var type = mediaType.Equals("tv", StringComparison.OrdinalIgnoreCase)
            || mediaType.Equals("series", StringComparison.OrdinalIgnoreCase)
            ? "show"
            : "movie";
        var key = $"{type}:{tmdbId}";
        var ttl = TimeSpan.FromMinutes(Math.Max(1, cfg.RatingsCacheMinutes));

        if (_cache.TryGetValue(key, out var hit) && DateTime.UtcNow - hit.At < ttl)
        {
            return hit.Value;
        }

        var value = await FetchAsync(cfg.MdbListApiKey, type, tmdbId, cancellationToken).ConfigureAwait(false);
        _cache[key] = (DateTime.UtcNow, value);
        return value;
    }

    private async Task<VixeoRatings?> FetchAsync(string apiKey, string type, int tmdbId, CancellationToken cancellationToken)
    {
        try
        {
            var client = _httpClientFactory.CreateClient(NamedClient.Default);
            using var resp = await client
                .GetAsync(
                    $"https://api.mdblist.com/tmdb/{type}/{tmdbId}?apikey={Uri.EscapeDataString(apiKey)}",
                    cancellationToken)
                .ConfigureAwait(false);
            if (!resp.IsSuccessStatusCode)
            {
                return null;
            }

            var doc = await resp.Content
                .ReadFromJsonAsync<MdbListResponse>(_json, cancellationToken)
                .ConfigureAwait(false);
            if (doc?.Ratings is null)
            {
                return null;
            }

            var result = new VixeoRatings { TmdbId = tmdbId, MediaType = type };
            foreach (var r in doc.Ratings)
            {
                if (r.Value is null)
                {
                    continue;
                }

                switch (r.Source?.ToLowerInvariant())
                {
                    case "imdb":
                        result.Imdb = r.Value;
                        break;
                    case "tmdb":
                        result.Tmdb = r.Value;
                        break;
                    case "tomatoes":
                        result.RottenTomatoes = r.Value;
                        break;
                    case "audience":
                    case "popcorn":
                        result.RottenTomatoesAudience = r.Value;
                        break;
                    case "metacritic":
                        result.Metacritic = r.Value;
                        break;
                    case "letterboxd":
                        result.Letterboxd = r.Value;
                        break;
                    case "trakt":
                        result.Trakt = r.Value;
                        break;
                }
            }

            return result;
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Vixeo: MDBList lookup failed for {Type}/{Id}", type, tmdbId);
            return null;
        }
    }

    private sealed class MdbListResponse
    {
        [JsonPropertyName("ratings")]
        public List<MdbRating>? Ratings { get; set; }
    }

    private sealed class MdbRating
    {
        [JsonPropertyName("source")]
        public string? Source { get; set; }

        [JsonPropertyName("value")]
        public double? Value { get; set; }
    }
}
