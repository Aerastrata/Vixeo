using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Vixeo.Server.Preferences;

/// <summary>Body of a preferences write.</summary>
public class WritePreferencesRequest
{
    /// <summary>The client's full preference document (stored opaquely).</summary>
    [JsonPropertyName("data")]
    public JsonElement Data { get; set; }

    /// <summary>
    /// Version the client based this edit on. A value below zero forces the
    /// write (skips the conflict check) — use only for a deliberate reset.
    /// </summary>
    [JsonPropertyName("baseVersion")]
    public long BaseVersion { get; set; } = -1;
}

/// <summary>Wire shape returned to clients — nests the stored blob as real JSON.</summary>
public class PreferencesResponse
{
    [JsonPropertyName("data")]
    public JsonNode? Data { get; set; }

    [JsonPropertyName("version")]
    public long Version { get; set; }

    [JsonPropertyName("updatedAt")]
    public DateTime UpdatedAt { get; set; }

    [JsonPropertyName("updatedByDevice")]
    public string? UpdatedByDevice { get; set; }

    public static PreferencesResponse From(UserPreferences p) => new()
    {
        Data = JsonNode.Parse(string.IsNullOrEmpty(p.Data) ? "{}" : p.Data),
        Version = p.Version,
        UpdatedAt = p.UpdatedAt,
        UpdatedByDevice = p.UpdatedByDevice,
    };
}
