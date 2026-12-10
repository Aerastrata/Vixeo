# Vixeo.Server

Companion Jellyfin server plugin for the Vixeo client. Features:

1. **Preferences sync** — one synced blob per account, readable/writable from any
   device, with optimistic concurrency (versioned writes, 409 on conflict).
2. **Live sync** — a Server-Sent Events stream that pushes preference changes and
   live watch data (start / throttled progress / stop) to a user's other devices,
   sourced from Jellyfin's own `ISessionManager` playback reporting.
3. **Seerr proxy + SSO** — proxies Jellyseerr/Overseerr so the API key never
   reaches the client, and attributes requests to the caller's mapped Seerr user.
4. **Ratings** — aggregated IMDb / Rotten Tomatoes / Metacritic ratings via
   MDBList, cached server-side so the key stays put and lookups are shared.
5. **Runtime config + theme** — a capability/discovery document and an optional
   admin-authored client theme, so the client can adapt to what the server offers.

## API

All routes require a normal Jellyfin auth token (same as any client call).

| Method | Route                    | Purpose                                             |
|--------|--------------------------|-----------------------------------------------------|
| GET    | `/Vixeo/Preferences`     | Read the account blob → `{ data, version, ... }`    |
| PUT    | `/Vixeo/Preferences`     | Write `{ data, baseVersion }`; 200 ok / 409 stale   |
| GET    | `/Vixeo/Sync/Stream`     | SSE: `event: preferences | playback.*`              |
| GET    | `/Vixeo/Seerr/me`        | The Seerr user linked to the caller, or 404         |
| *      | `/Vixeo/Seerr/{path}`    | Proxy to `{SeerrUrl}/api/v1/{path}` (key injected)  |
| GET    | `/Vixeo/Ratings/{mediaType}/{tmdbId}` | Aggregated ratings, or 204 when none   |
| GET    | `/Vixeo/Config`          | Capability/discovery doc for the client             |
| GET    | `/Vixeo/Theme`           | Admin theme JSON, or 204 when unset                 |

`baseVersion` below zero forces the write (skips the conflict check) — use only
for a deliberate reset. On success the write is broadcast to the account's open
streams so other devices refresh without polling.

### Seerr proxy + SSO

Set **Seerr URL** and **Seerr API key** (admin key recommended) on the plugin's
dashboard page. The client then calls `/Vixeo/Seerr/{path}` with only its
Jellyfin token — the plugin injects `X-Api-Key`, so the key never leaves the
server. With **Attribute requests to the signed-in user** on, a proxied
`POST request` is stamped with the Seerr user mapped from the caller's Jellyfin
account (matched via Jellyseerr's `jellyfinUserId`), so requests, quotas and
approvals belong to that user rather than the key owner.

### Ratings

Set an **MDBList API key** on the dashboard page to enable
`/Vixeo/Ratings/{mediaType}/{tmdbId}`. One warmed entry is shared by every
device and held for **Ratings cache (minutes)**, so a popular title is looked up
upstream at most once per TTL. Leave the key blank to disable (routes 204).

### Config + theme

`/Vixeo/Config` returns a small discovery document — `capabilities`
(`preferencesSync`, `liveSync`, `seerrProxy`, `ratingsProxy`), the Seerr summary,
and the theme — so the client can light up only what the server actually offers.
`/Vixeo/Theme` serves the optional **Theme JSON** verbatim (204 when unset) so the
client can cache it on its own cadence.

## Build

The SDK you need depends on your server's Jellyfin line: **12.x targets .NET
10** (`net10.0`), **10.11.x targets .NET 9** (`net9.0`), **10.10.x targets .NET
8** (`net8.0`). `TargetFramework` in the csproj must match. Jellyfin renamed its
versioning scheme straight from 10.11 to 12.0 in September 2026 — there is no
11.x.

A stale build isn't always obvious: on the 12.0 runtime, a plugin still built
for 10.11/net9.0 loaded and ran without error, but threw
`System.BadImageFormatException: Bad IL range` inside `WatchEventBroadcaster`
the moment the host tried to *stop* it (i.e. on the next restart) — a fatal-
looking crash logged well after startup looked clean. Don't trust "it loaded";
match `TargetFramework`/`JellyfinVersion` to the host and restart once to
confirm before relying on it.

```bash
cd server/Vixeo.Server
dotnet publish -c Release -o ./bin/publish
```

Copy **both** `bin/publish/Vixeo.Server.dll` and `bin/publish/meta.json` into a
`plugins/Vixeo_<version>/` folder inside your Jellyfin data directory and restart
Jellyfin (do **not** copy the other bundled DLLs — the host provides those):

- Linux (native): `/var/lib/jellyfin/plugins/Vixeo_0.1.0.0/`
- Docker: `<config volume>/plugins/Vixeo_0.1.0.0/` (or `docker cp` into the
  container's `/config/plugins/Vixeo_0.1.0.0/`)

Then open **Dashboard → Plugins → Vixeo** to configure progress broadcasting and
keep-alive.

## Version pinning

Jellyfin binds plugin assemblies **by exact version with no redirects**, so a
mismatch fails to load ("references an incompatible version of one of the shared
libraries"). `Vixeo.Server.csproj` therefore pins `<JellyfinVersion>` to an exact
release (e.g. `10.11.8`) rather than a floating `10.11.*` — set it to whatever
**Dashboard → About** reports, and update `targetAbi`/`framework` in `build.yaml`
and `meta.json` to match.

## Verify-on-build notes

These touch version-sensitive Jellyfin APIs; if the build errors — or the plugin
loads but every route 500s — they're the first places to check against your
installed `Jellyfin.Controller`:

- Controller auth uses plain `[Authorize]`. The old named policy
  `[Authorize(Policy = "DefaultAuthorization")]` is **not registered in 10.11**
  and makes every request throw `AuthorizationPolicy ... was not found` (HTTP
  500). Admin-only endpoints use `[Authorize(Policy = "RequiresElevation")]`.
- `ISessionManager` lives in `MediaBrowser.Controller.Session` (needed by
  `WatchEventBroadcaster`).
- `IPluginServiceRegistrator.RegisterServices(IServiceCollection, IServerApplicationHost)`
  — two-arg form (10.9+); older servers took a single argument.
- `IAuthorizationContext.GetAuthorizationInfo(Request)` → `AuthorizationInfo`
  (`.UserId`, `.DeviceId`).
- `ISessionManager` events `PlaybackStart` / `PlaybackProgress` (`PlaybackProgressEventArgs`)
  and `PlaybackStopped` (`PlaybackStopEventArgs`).
