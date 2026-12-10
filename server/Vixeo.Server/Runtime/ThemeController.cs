using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;

namespace Vixeo.Server.Runtime;

/// <summary>
/// Serves the admin-authored client theme document verbatim. Kept separate from
/// <c>/Vixeo/Config</c> so a client can fetch (or cache) the theme on its own
/// cadence. Returns 204 when no theme is set, so the client falls back to its
/// built-in look.
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Theme")]
public class ThemeController : ControllerBase
{
    /// <summary>The pushed theme JSON, or 204 when none is configured.</summary>
    [HttpGet]
    public IActionResult Get()
    {
        var json = Plugin.Instance?.Configuration.ThemeJson;
        if (string.IsNullOrWhiteSpace(json))
        {
            return NoContent();
        }

        return new ContentResult
        {
            StatusCode = StatusCodes.Status200OK,
            Content = json,
            ContentType = "application/json",
        };
    }
}
