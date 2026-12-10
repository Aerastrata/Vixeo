using System.Globalization;
using Vixeo.Server.Configuration;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Model.Plugins;
using MediaBrowser.Model.Serialization;

namespace Vixeo.Server;

/// <summary>
/// Entry point for the Vixeo companion plugin. Owns the plugin identity, the
/// configuration blob, and the dashboard page. Feature services (preferences
/// store, sync hub, watch broadcaster) are wired up in
/// <see cref="PluginServiceRegistrator"/>.
/// </summary>
public class Plugin : BasePlugin<PluginConfiguration>, IHasWebPages
{
    public Plugin(IApplicationPaths applicationPaths, IXmlSerializer xmlSerializer)
        : base(applicationPaths, xmlSerializer)
    {
        Instance = this;
        // Per-user state (preferences, versions) is stored here rather than in
        // the config XML so it survives config exports/imports independently.
        DataFolderPath = applicationPaths.PluginConfigurationsPath;
    }

    /// <summary>Singleton handle so services can reach current configuration.</summary>
    public static Plugin? Instance { get; private set; }

    public override string Name => "Vixeo";

    public override string Description =>
        "Companion server for the Vixeo client: account-wide preference sync and live watch data.";

    // Stable, unique id — do not change once installed anywhere.
    public override Guid Id => Guid.Parse("b0f3b9d2-6e3a-4c7a-9d3e-1f2a3b4c5d6e");

    /// <summary>
    /// Root directory Vixeo uses for its own per-user JSON stores. Deliberately
    /// hides <see cref="BasePlugin.DataFolderPath"/> (which is versioned, so it
    /// moves on every update) to pin state to the stable configurations path.
    /// </summary>
    public new string DataFolderPath { get; }

    public IEnumerable<PluginPageInfo> GetPages()
    {
        yield return new PluginPageInfo
        {
            Name = Name,
            EmbeddedResourcePath = string.Format(
                CultureInfo.InvariantCulture,
                "{0}.Configuration.configPage.html",
                GetType().Namespace),
        };
    }
}
