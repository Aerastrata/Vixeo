using System.Text.Json.Serialization;

namespace Vixeo.Server.Preferences;

/// <summary>
/// One account's synced preference blob. The plugin treats <see cref="Data"/> as
/// opaque — it's whatever JSON the Vixeo client chooses to sync — while owning
/// the surrounding metadata (version, timestamps) that makes conflict-free
/// multi-device sync possible.
/// </summary>
public class UserPreferences
{
    /// <summary>
    /// The client's raw preference document, stored verbatim. Kept as a JSON
    /// string so the server never has to understand or re-shape the client's
    /// schema, and so a client upgrade can add fields without a server change.
    /// </summary>
    [JsonPropertyName("data")]
    public string Data { get; set; } = "{}";

    /// <summary>
    /// Monotonic version, bumped on every accepted write. Clients send the
    /// version they based their edit on; a mismatch means someone else wrote
    /// first and the client must merge (optimistic concurrency).
    /// </summary>
    [JsonPropertyName("version")]
    public long Version { get; set; }

    /// <summary>UTC time of the last accepted write.</summary>
    [JsonPropertyName("updatedAt")]
    public DateTime UpdatedAt { get; set; } = DateTime.UnixEpoch;

    /// <summary>Device id that made the last write, so a client can ignore its own echo.</summary>
    [JsonPropertyName("updatedByDevice")]
    public string? UpdatedByDevice { get; set; }
}
