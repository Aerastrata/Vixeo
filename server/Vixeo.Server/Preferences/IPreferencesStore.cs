namespace Vixeo.Server.Preferences;

/// <summary>Outcome of a preference write attempt.</summary>
public enum PreferencesWriteStatus
{
    /// <summary>Write applied and the version advanced.</summary>
    Applied,

    /// <summary>
    /// Rejected: the caller based its edit on a stale version. The returned
    /// <see cref="UserPreferences"/> is the current server state to merge against.
    /// </summary>
    Conflict,
}

/// <summary>Result pairing a status with the resulting (or current) state.</summary>
public readonly record struct PreferencesWriteResult(
    PreferencesWriteStatus Status,
    UserPreferences Preferences);

/// <summary>
/// Per-account preference persistence. Implementations are responsible for their
/// own concurrency control so a burst of writes from several devices can't
/// interleave into a torn version.
/// </summary>
public interface IPreferencesStore
{
    /// <summary>Reads a user's preferences, returning a fresh empty document if none exist yet.</summary>
    Task<UserPreferences> GetAsync(Guid userId, CancellationToken cancellationToken);

    /// <summary>
    /// Replaces a user's preference blob if <paramref name="baseVersion"/> matches
    /// the current version (or is negative to force). Bumps the version, stamps the
    /// device, and persists.
    /// </summary>
    Task<PreferencesWriteResult> WriteAsync(
        Guid userId,
        string data,
        long baseVersion,
        string? deviceId,
        CancellationToken cancellationToken);
}
