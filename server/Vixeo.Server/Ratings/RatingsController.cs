using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;

namespace Vixeo.Server.Ratings;

/// <summary>
/// Serves aggregated ratings for a title by TMDB id, from a shared server-side
/// cache. Clients call this instead of hitting a ratings API directly, so the
/// key stays on the server and one warmed lookup serves every device.
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Ratings")]
[Produces("application/json")]
public class RatingsController : ControllerBase
{
    private readonly RatingsService _ratings;

    public RatingsController(RatingsService ratings)
    {
        _ratings = ratings;
    }

    /// <summary>Ratings for a movie/show TMDB id, or 204 when none are available.</summary>
    [HttpGet("{mediaType}/{tmdbId:int}")]
    public async Task<IActionResult> Get(string mediaType, int tmdbId, CancellationToken cancellationToken)
    {
        var result = await _ratings.GetAsync(mediaType, tmdbId, cancellationToken).ConfigureAwait(false);
        if (result is null)
        {
            return NoContent();
        }

        return Ok(result);
    }
}
