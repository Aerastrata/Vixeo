using System.Text;
using System.Text.Json.Nodes;
using MediaBrowser.Common.Net;
using MediaBrowser.Controller.Net;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Logging;

namespace Vixeo.Server.Seerr;

/// <summary>
/// Reverse proxy to the configured Jellyseerr/Overseerr instance. The client
/// calls <c>/Vixeo/Seerr/{path}</c> with only its Jellyfin token; the plugin
/// injects the Seerr API key server-side, so the key never leaves the server.
/// On <c>POST /request</c> the calling Jellyfin user is mapped to their Seerr
/// user id and stamped into the body, so requests are attributed to that person
/// rather than the API key owner (single sign-on).
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Seerr")]
public class SeerrProxyController : ControllerBase
{
    private readonly IHttpClientFactory _httpClientFactory;
    private readonly IAuthorizationContext _auth;
    private readonly SeerrUserResolver _users;
    private readonly ILogger<SeerrProxyController> _logger;

    public SeerrProxyController(
        IHttpClientFactory httpClientFactory,
        IAuthorizationContext auth,
        SeerrUserResolver users,
        ILogger<SeerrProxyController> logger)
    {
        _httpClientFactory = httpClientFactory;
        _auth = auth;
        _users = users;
        _logger = logger;
    }

    /// <summary>The Seerr user linked to the calling Jellyfin account, or 404.</summary>
    [HttpGet("me")]
    public async Task<IActionResult> Me(CancellationToken cancellationToken)
    {
        var info = await _auth.GetAuthorizationInfo(Request).ConfigureAwait(false);
        var seerrId = await _users.ResolveAsync(info.UserId, cancellationToken).ConfigureAwait(false);
        if (seerrId is null)
        {
            return NotFound(new { message = "No linked Seerr user for this account." });
        }

        return await Forward($"user/{seerrId}", cancellationToken).ConfigureAwait(false);
    }

    [HttpGet("{**path}")]
    public Task<IActionResult> ProxyGet(string path, CancellationToken cancellationToken)
        => Forward(path, cancellationToken);

    [HttpPost("{**path}")]
    public Task<IActionResult> ProxyPost(string path, CancellationToken cancellationToken)
        => Forward(path, cancellationToken);

    [HttpPut("{**path}")]
    public Task<IActionResult> ProxyPut(string path, CancellationToken cancellationToken)
        => Forward(path, cancellationToken);

    [HttpDelete("{**path}")]
    public Task<IActionResult> ProxyDelete(string path, CancellationToken cancellationToken)
        => Forward(path, cancellationToken);

    private async Task<IActionResult> Forward(string path, CancellationToken cancellationToken)
    {
        var cfg = Plugin.Instance?.Configuration;
        if (cfg is null || string.IsNullOrWhiteSpace(cfg.SeerrUrl) || string.IsNullOrWhiteSpace(cfg.SeerrApiKey))
        {
            return StatusCode(
                StatusCodes.Status503ServiceUnavailable,
                new { message = "Seerr is not configured on the server." });
        }

        var baseUrl = cfg.SeerrUrl.TrimEnd('/');
        var target = $"{baseUrl}/api/v1/{path}{Request.QueryString.Value}";

        using var upstream = new HttpRequestMessage(new HttpMethod(Request.Method), target);
        upstream.Headers.TryAddWithoutValidation("X-Api-Key", cfg.SeerrApiKey);

        if (HttpMethods.IsPost(Request.Method) || HttpMethods.IsPut(Request.Method))
        {
            var body = await ReadBodyAsync(cancellationToken).ConfigureAwait(false);
            body = await MaybeAttributeRequestAsync(cfg, path, body, cancellationToken).ConfigureAwait(false);
            upstream.Content = new StringContent(body, Encoding.UTF8, "application/json");
        }

        try
        {
            var client = _httpClientFactory.CreateClient(NamedClient.Default);
            using var resp = await client
                .SendAsync(upstream, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
                .ConfigureAwait(false);

            var payload = await resp.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
            var contentType = resp.Content.Headers.ContentType?.ToString() ?? "application/json";

            return new ContentResult
            {
                StatusCode = (int)resp.StatusCode,
                Content = payload,
                ContentType = contentType,
            };
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Vixeo: Seerr proxy failed for {Path}", path);
            return StatusCode(StatusCodes.Status502BadGateway, new { message = "Seerr is unreachable." });
        }
    }

    private async Task<string> ReadBodyAsync(CancellationToken cancellationToken)
    {
        using var reader = new StreamReader(Request.Body, Encoding.UTF8);
        return await reader.ReadToEndAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// For <c>POST request</c>, stamps the body with the calling user's Seerr id
    /// (when enabled and not already present) so the request belongs to them.
    /// Any parsing hiccup falls back to the original body untouched.
    /// </summary>
    private async Task<string> MaybeAttributeRequestAsync(
        Configuration.PluginConfiguration cfg,
        string path,
        string body,
        CancellationToken cancellationToken)
    {
        if (!cfg.AttributeRequestsToUser
            || !HttpMethods.IsPost(Request.Method)
            || !string.Equals(path.Trim('/'), "request", StringComparison.OrdinalIgnoreCase))
        {
            return body;
        }

        try
        {
            var node = string.IsNullOrWhiteSpace(body)
                ? new JsonObject()
                : JsonNode.Parse(body) as JsonObject;
            if (node is null || node.ContainsKey("userId"))
            {
                return body;
            }

            var info = await _auth.GetAuthorizationInfo(Request).ConfigureAwait(false);
            var seerrId = await _users.ResolveAsync(info.UserId, cancellationToken).ConfigureAwait(false);
            if (seerrId is null)
            {
                return body;
            }

            node["userId"] = seerrId.Value;
            return node.ToJsonString();
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Vixeo: could not attribute Seerr request; forwarding as-is");
            return body;
        }
    }
}
