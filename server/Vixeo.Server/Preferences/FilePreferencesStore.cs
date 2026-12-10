using System.Collections.Concurrent;
using System.Text.Json;
using Microsoft.Extensions.Logging;

namespace Vixeo.Server.Preferences;

/// <summary>
/// Stores each account's preference blob as a single JSON file under the plugin
/// data directory (<c>vixeo/prefs/{userId}.json</c>). A per-user semaphore
/// serializes read-modify-write so concurrent device writes advance the version
/// cleanly instead of clobbering each other. State is cached in memory after
/// first load; disk is the durable backing.
/// </summary>
public class FilePreferencesStore : IPreferencesStore
{
    private static readonly JsonSerializerOptions _json = new()
    {
        WriteIndented = false,
    };

    private readonly ILogger<FilePreferencesStore> _logger;
    private readonly string _root;
    private readonly ConcurrentDictionary<Guid, SemaphoreSlim> _locks = new();
    private readonly ConcurrentDictionary<Guid, UserPreferences> _cache = new();

    public FilePreferencesStore(ILogger<FilePreferencesStore> logger)
    {
        _logger = logger;
        var basePath = Plugin.Instance?.DataFolderPath
            ?? Path.Combine(Path.GetTempPath(), "vixeo");
        _root = Path.Combine(basePath, "vixeo", "prefs");

        // Before the rename (0.1.x) the store lived under "lumen/prefs".
        // Carry it across once so nobody's synced preferences reset.
        var legacy = Path.Combine(basePath, "lumen", "prefs");
        if (!Directory.Exists(_root) && Directory.Exists(legacy))
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(_root)!);
                Directory.Move(legacy, _root);
                _logger.LogInformation("Vixeo: moved preferences from {Legacy} to {Root}", legacy, _root);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Vixeo: could not move legacy preferences from {Legacy}", legacy);
            }
        }

        Directory.CreateDirectory(_root);
    }

    public async Task<UserPreferences> GetAsync(Guid userId, CancellationToken cancellationToken)
    {
        var gate = _locks.GetOrAdd(userId, static _ => new SemaphoreSlim(1, 1));
        await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            return await LoadLockedAsync(userId, cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            gate.Release();
        }
    }

    public async Task<PreferencesWriteResult> WriteAsync(
        Guid userId,
        string data,
        long baseVersion,
        string? deviceId,
        CancellationToken cancellationToken)
    {
        var gate = _locks.GetOrAdd(userId, static _ => new SemaphoreSlim(1, 1));
        await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            var current = await LoadLockedAsync(userId, cancellationToken).ConfigureAwait(false);

            // Negative baseVersion is an explicit "force" from the client (e.g.
            // first push after a reinstall). Otherwise the versions must line up.
            if (baseVersion >= 0 && baseVersion != current.Version)
            {
                return new PreferencesWriteResult(PreferencesWriteStatus.Conflict, current);
            }

            var updated = new UserPreferences
            {
                Data = data,
                Version = current.Version + 1,
                UpdatedAt = DateTime.UtcNow,
                UpdatedByDevice = deviceId,
            };

            await PersistLockedAsync(userId, updated, cancellationToken).ConfigureAwait(false);
            _cache[userId] = updated;
            return new PreferencesWriteResult(PreferencesWriteStatus.Applied, updated);
        }
        finally
        {
            gate.Release();
        }
    }

    private async Task<UserPreferences> LoadLockedAsync(Guid userId, CancellationToken cancellationToken)
    {
        if (_cache.TryGetValue(userId, out var cached))
        {
            return cached;
        }

        var path = PathFor(userId);
        if (!File.Exists(path))
        {
            var empty = new UserPreferences();
            _cache[userId] = empty;
            return empty;
        }

        try
        {
            await using var stream = File.OpenRead(path);
            var loaded = await JsonSerializer
                .DeserializeAsync<UserPreferences>(stream, _json, cancellationToken)
                .ConfigureAwait(false) ?? new UserPreferences();
            _cache[userId] = loaded;
            return loaded;
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Vixeo: failed to read preferences for {UserId}, starting fresh", userId);
            var empty = new UserPreferences();
            _cache[userId] = empty;
            return empty;
        }
    }

    private async Task PersistLockedAsync(Guid userId, UserPreferences prefs, CancellationToken cancellationToken)
    {
        var path = PathFor(userId);
        var tmp = path + ".tmp";
        await using (var stream = File.Create(tmp))
        {
            await JsonSerializer.SerializeAsync(stream, prefs, _json, cancellationToken).ConfigureAwait(false);
        }

        // Atomic swap so a crash mid-write never leaves a half-written blob.
        File.Move(tmp, path, overwrite: true);
    }

    private string PathFor(Guid userId) => Path.Combine(_root, userId.ToString("N") + ".json");
}
