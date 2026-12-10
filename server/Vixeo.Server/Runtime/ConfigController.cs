using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Vixeo.Server.Runtime;

/// <summary>
/// Runtime discovery for the Vixeo client. On connect the client fetches this
/// once to learn what the server offers — which capabilities are live, whether
/// Seerr is proxied, and any pushed theme — so behavior can change without an
/// app update and the client needn't probe each endpoint blindly.
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Config")]
[Produces("application/json")]
public class ConfigController : ControllerBase
{
    /// <summary>Returns the server's advertised capabilities and pushed config.</summary>
    [HttpGet]
    public ActionResult<VixeoServerConfig> Get()
    {
        var cfg = Plugin.Instance?.Configuration;
        var seerrOn = cfg is not null
            && !string.IsNullOrWhiteSpace(cfg.SeerrUrl)
            && !string.IsNullOrWhiteSpace(cfg.SeerrApiKey);
        var ratingsOn = cfg is not null && !string.IsNullOrWhiteSpace(cfg.MdbListApiKey);

        JsonNode? theme = null;
        if (cfg is not null && !string.IsNullOrWhiteSpace(cfg.ThemeJson))
        {
            try
            {
                theme = JsonNode.Parse(cfg.ThemeJson);
            }
            catch
            {
                theme = null; // malformed admin JSON — just omit it
            }
        }

        return new VixeoServerConfig
        {
            Version = Plugin.Instance?.Version?.ToString() ?? "0.0.0",
            Capabilities = new VixeoCapabilities
            {
                PreferencesSync = true,
                LiveSync = true,
                SeerrProxy = seerrOn,
                RatingsProxy = ratingsOn,
            },
            Seerr = new VixeoSeerrInfo
            {
                Enabled = seerrOn,
                AttributeRequestsToUser = seerrOn && (cfg?.AttributeRequestsToUser ?? false),
            },
            Theme = theme,
        };
    }
}

/// <summary>Wire shape of <c>GET /Vixeo/Config</c>.</summary>
public class VixeoServerConfig
{
    [JsonPropertyName("version")]
    public string Version { get; set; } = "0.0.0";

    [JsonPropertyName("capabilities")]
    public VixeoCapabilities Capabilities { get; set; } = new();

    [JsonPropertyName("seerr")]
    public VixeoSeerrInfo Seerr { get; set; } = new();

    [JsonPropertyName("theme")]
    public JsonNode? Theme { get; set; }
}

public class VixeoCapabilities
{
    [JsonPropertyName("preferencesSync")]
    public bool PreferencesSync { get; set; }

    [JsonPropertyName("liveSync")]
    public bool LiveSync { get; set; }

    [JsonPropertyName("seerrProxy")]
    public bool SeerrProxy { get; set; }

    [JsonPropertyName("ratingsProxy")]
    public bool RatingsProxy { get; set; }
}

public class VixeoSeerrInfo
{
    [JsonPropertyName("enabled")]
    public bool Enabled { get; set; }

    [JsonPropertyName("attributeRequestsToUser")]
    public bool AttributeRequestsToUser { get; set; }
}
