using Vixeo.Server.Preferences;
using Vixeo.Server.Ratings;
using Vixeo.Server.Seerr;
using Vixeo.Server.Sync;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Plugins;
using Microsoft.Extensions.DependencyInjection;

namespace Vixeo.Server;

/// <summary>
/// Wires the plugin's services into Jellyfin's DI container. Called once at
/// startup; the hosted <see cref="WatchEventBroadcaster"/> attaches to session
/// events, and the controllers resolve the store and hub from here.
/// </summary>
public class PluginServiceRegistrator : IPluginServiceRegistrator
{
    public void RegisterServices(IServiceCollection serviceCollection, IServerApplicationHost applicationHost)
    {
        serviceCollection.AddSingleton<IPreferencesStore, FilePreferencesStore>();
        serviceCollection.AddSingleton<ISyncHub, SyncHub>();
        serviceCollection.AddSingleton<SeerrUserResolver>();
        serviceCollection.AddSingleton<RatingsService>();
        serviceCollection.AddHostedService<WatchEventBroadcaster>();
    }
}
