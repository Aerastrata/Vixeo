using MediaBrowser.Controller.Net;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;

namespace Vixeo.Server.Sync;

/// <summary>
/// The live sync stream. A Vixeo client opens one long-lived Server-Sent Events
/// connection here and receives preference-change and watch-state events for its
/// account in real time. SSE (rather than a second WebSocket) rides the existing
/// Jellyfin auth, survives proxies with a keep-alive, and needs no client
/// handshake beyond a plain GET.
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Sync")]
public class SyncController : ControllerBase
{
    private readonly ISyncHub _hub;
    private readonly IAuthorizationContext _auth;

    public SyncController(ISyncHub hub, IAuthorizationContext auth)
    {
        _hub = hub;
        _auth = auth;
    }

    /// <summary>Opens the account's live event stream (<c>text/event-stream</c>).</summary>
    [HttpGet("Stream")]
    public async Task Stream(CancellationToken cancellationToken)
    {
        var info = await _auth.GetAuthorizationInfo(Request).ConfigureAwait(false);
        var userId = info.UserId;

        Response.Headers.ContentType = "text/event-stream";
        Response.Headers.CacheControl = "no-cache";
        Response.Headers["Connection"] = "keep-alive";
        // Tell nginx not to buffer the stream, or events would arrive in bursts.
        Response.Headers["X-Accel-Buffering"] = "no";

        var keepAlive = TimeSpan.FromSeconds(
            Math.Clamp(Plugin.Instance?.Configuration.SyncKeepAliveSeconds ?? 20, 5, 120));

        var sub = _hub.Subscribe(userId);
        await WriteRawAsync(": vixeo sync connected\n\n", cancellationToken).ConfigureAwait(false);

        try
        {
            var reader = sub.Reader;
            while (!cancellationToken.IsCancellationRequested)
            {
                using var idle = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                idle.CancelAfter(keepAlive);
                try
                {
                    if (!await reader.WaitToReadAsync(idle.Token).ConfigureAwait(false))
                    {
                        break; // hub completed the channel
                    }

                    while (reader.TryRead(out var evt))
                    {
                        await WriteEventAsync(evt, cancellationToken).ConfigureAwait(false);
                    }
                }
                catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
                {
                    // Idle window elapsed with no events: send a heartbeat comment.
                    await WriteRawAsync(": keep-alive\n\n", cancellationToken).ConfigureAwait(false);
                }
            }
        }
        catch (OperationCanceledException)
        {
            // Client disconnected — normal.
        }
        finally
        {
            _hub.Unsubscribe(userId, sub);
        }
    }

    private async Task WriteEventAsync(SyncEvent evt, CancellationToken cancellationToken)
    {
        await Response.WriteAsync($"event: {evt.Type}\n", cancellationToken).ConfigureAwait(false);
        await Response.WriteAsync($"data: {evt.Json}\n\n", cancellationToken).ConfigureAwait(false);
        await Response.Body.FlushAsync(cancellationToken).ConfigureAwait(false);
    }

    private async Task WriteRawAsync(string raw, CancellationToken cancellationToken)
    {
        await Response.WriteAsync(raw, cancellationToken).ConfigureAwait(false);
        await Response.Body.FlushAsync(cancellationToken).ConfigureAwait(false);
    }
}
