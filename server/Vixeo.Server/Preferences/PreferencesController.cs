using Vixeo.Server.Sync;
using MediaBrowser.Controller.Net;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using System.Text.Json;

namespace Vixeo.Server.Preferences;

/// <summary>
/// Account-wide preference sync. One blob per Jellyfin user, readable and
/// writable from any of their devices. Writes use optimistic concurrency and,
/// when accepted, notify the user's other devices over the live Sync stream so
/// they refresh without polling.
/// </summary>
[ApiController]
[Authorize]
[Route("Vixeo/Preferences")]
[Produces("application/json")]
public class PreferencesController : ControllerBase
{
    private readonly IPreferencesStore _store;
    private readonly ISyncHub _hub;
    private readonly IAuthorizationContext _auth;

    public PreferencesController(
        IPreferencesStore store,
        ISyncHub hub,
        IAuthorizationContext auth)
    {
        _store = store;
        _hub = hub;
        _auth = auth;
    }

    /// <summary>Returns the calling account's current preference blob.</summary>
    [HttpGet]
    public async Task<ActionResult<PreferencesResponse>> Get(CancellationToken cancellationToken)
    {
        var info = await _auth.GetAuthorizationInfo(Request).ConfigureAwait(false);
        var prefs = await _store.GetAsync(info.UserId, cancellationToken).ConfigureAwait(false);
        return PreferencesResponse.From(prefs);
    }

    /// <summary>
    /// Replaces the account's preference blob. Returns 200 with the new state on
    /// success, or 409 with the current server state when the client's
    /// <c>baseVersion</c> is stale.
    /// </summary>
    [HttpPut]
    public async Task<ActionResult<PreferencesResponse>> Put(
        [FromBody] WritePreferencesRequest request,
        CancellationToken cancellationToken)
    {
        var info = await _auth.GetAuthorizationInfo(Request).ConfigureAwait(false);
        var data = request.Data.ValueKind == JsonValueKind.Undefined
            ? "{}"
            : request.Data.GetRawText();

        var result = await _store
            .WriteAsync(info.UserId, data, request.BaseVersion, info.DeviceId, cancellationToken)
            .ConfigureAwait(false);

        var body = PreferencesResponse.From(result.Preferences);

        if (result.Status == PreferencesWriteStatus.Conflict)
        {
            return Conflict(body);
        }

        // Tell the user's other streams to pull the new version.
        var payload = new PreferencesChangedPayload
        {
            Version = result.Preferences.Version,
            UpdatedByDevice = result.Preferences.UpdatedByDevice,
            UpdatedAt = result.Preferences.UpdatedAt,
        };
        _hub.Publish(
            info.UserId,
            new SyncEvent(SyncEvent.PreferencesChanged, JsonSerializer.Serialize(payload)));

        return Ok(body);
    }
}
