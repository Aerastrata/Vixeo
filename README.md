<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/branding/vixeo-wordmark-light.png">
    <img alt="Vixeo" src="docs/branding/vixeo-wordmark-dark.png" width="360">
  </picture>
</p>

<p align="center">
  A lean-back Jellyfin client for Android TV and Google TV, built in Flutter.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
  <img alt="Platform: Android TV" src="https://img.shields.io/badge/platform-Android%20TV%20%7C%20Google%20TV-black">
  <img alt="Flutter 3.44" src="https://img.shields.io/badge/Flutter-3.44-02569B">
  <img alt="Jellyfin 12" src="https://img.shields.io/badge/Jellyfin-12.x-00A4DC">
</p>

<p align="center">
  <img src="docs/screenshots/01-home-spotlight.jpg" alt="Vixeo home screen spotlight" width="100%">
</p>

## Your media, your server, a first-class experience

You built your own library, and you deserve to enjoy it in style. Vixeo is a
Jellyfin front end that brings the polish of the big streaming services to your
self-hosted collection. Browse with a cinematic feel, discover picks tailored to
each profile, request something new with one tap, and pick up where you left off
on whatever screen you sit down at.

### Want even more? Add Vixeo.Server

Our optional companion server plugin makes Vixeo feel even more like yours. Your
settings follow you between devices, your watch progress updates live, and your
ratings are saved on your server. Its built-in Seerr proxy also keeps your API
keys off your devices, giving you added peace of mind.

## Screenshots

| | |
|---|---|
| ![Home rows](docs/screenshots/02-home-rows.jpg) | ![Title page](docs/screenshots/03-title-page.jpg) |
| **Home** — spotlight plus personalised rows, with a match score for every title | **Title page** — logo, IMDb / Rotten Tomatoes / Metacritic / Trakt / Letterboxd ratings, one-press actions |
| ![Episodes](docs/screenshots/04-episodes.jpg) | ![Cast](docs/screenshots/05-cast.jpg) |
| **Episodes** — the series page morphs in place into its episode list | **Cast** — every credit opens a person page |
| ![Person](docs/screenshots/06-person.jpg) | ![Discover](docs/screenshots/07-discover.jpg) |
| **Person** — facts, biography, what's in your library, and the rest of their filmography | **Discover** — trending and upcoming titles from TMDB and Seerr |
| ![Requests](docs/screenshots/08-discover-requests.jpg) | ![Categories](docs/screenshots/09-categories.jpg) |
| **Requests** — request, coming-soon and available badges straight from Seerr | **Categories** — genres, collections and studios |
| ![Search](docs/screenshots/10-search.jpg) | ![Player](docs/screenshots/11-player.jpg) |
| **Search** — a remote-friendly on-screen keyboard with live results | **Player** — native playback with audio and subtitle tracks |
| ![Settings](docs/screenshots/12-settings.jpg) | |
| **Settings** — playback, appearance, account, discovery, accessibility and more | |

## Everything you love about movie night, built around you

**Made for your remote**<br>
Glide through every screen with your D-pad. A clear white selector shows where
you are, the side rail slides out when you need it, and Back does what you'd
expect.

**Smooth, native playback**<br>
Hardware-accelerated ExoPlayer (Media3) keeps video smooth, even on modest TVs.
Choose your audio and subtitles, resume where you stopped, skip intros
automatically after a countdown, and roll into the next episode.

**A picture that respects your TV**<br>
Vixeo matches frame rate and resolution while honouring your TV's "Match
content frame rate" setting, so you stay in control.

**Title pages worth exploring**<br>
Enjoy title logos, combined ratings, trailers, collections, cast and "More Like
This", all on one page that adapts as you move.

**Picks that feel personal**<br>
See how well each title suits you with a match score, and find your next
favourite in Top Picks for You. Your taste profile is stored locally.

**Discover and request**<br>
Browse trending and upcoming titles that aren't in your library yet, then
request them through Seerr. Add the companion plugin and requests are linked to
your own Seerr account.

**A space for everyone**<br>
Sign in easily with Quick Connect and give each person a profile with a custom
avatar, content rating limit and optional PIN.

**Seamless across screens**<br>
With Vixeo.Server, your preferences follow your account and your watch progress
updates live on your other devices.

**Coming to your phone**<br>
A touch-friendly mobile app is in the works, powered by the same services. It's
at an early stage, and this is just the beginning.

## Simple at heart, richer when you want it

Vixeo connects directly to your Jellyfin server, so signing in, browsing your
libraries, tracking playback and remembering what you've watched all work from
the library you already have. When you're ready for more, a few optional sources
can enrich your experience.

| Concern | Source | Code |
|---|---|---|
| Library, playback, users | Jellyfin REST API | `lib/services/jellyfin_service.dart` |
| Title logos and Discover artwork | TMDB (v3 API key) | `lib/services/tmdb_service.dart` |
| Discover, requests | Seerr, through the plugin proxy or a direct connection | `lib/services/seerr_service.dart` |
| Trailers | YouTube | `lib/services/trailer_service.dart`, `youtube_service.dart` |
| Ratings | MDBList, through Vixeo.Server | `lib/services/vixeo_ratings_service.dart` |
| Preference + live sync | Vixeo.Server (SSE) | `lib/services/vixeo_sync_service.dart` |
| Server capabilities | `GET /Vixeo/Config` | `lib/services/vixeo_config_service.dart` |

The client asks the server what it supports through `/Vixeo/Config` and only
lights up features the server actually offers. Without the plugin, Vixeo is a
complete Jellyfin client: you only lose sync, ratings, and the Seerr proxy.

## Project structure

```
lib/
  main.dart, app.dart        Entry point and app root (TV); picks the mobile UI by flavor
  core/                      Theme, motion tokens, focus helpers, shared widgets
  features/                  One folder per screen: home, detail, discover, person,
                             search, categories, mylist, playback, settings, auth, …
  services/                  Jellyfin, TMDB, Seerr, trailers, sync, ratings, display mode
  mobile/                    Phone UI for the `mobile` flavor
android/                     TV/mobile flavors, native ExoPlayer view, display-mode channel
server/Vixeo.Server/         Companion Jellyfin plugin (C#, .NET 10)
assets/                      Fonts (Rubik, OFL), avatars, rating marks, branding, legal text
tool/install-tv.sh           Build and update the TV app in place over adb
```

## Getting started

### Requirements

- A Jellyfin server (12.x for the companion plugin; see its README for older lines)
- An Android TV / Google TV device with **developer options → USB/network
  debugging** enabled
- Flutter **3.44** (Dart 3.12), the Android SDK, and JDK 17+

### Build and install on a TV

```bash
git clone https://github.com/Aerastrata/Vixeo.git
cd Vixeo
flutter pub get
```

Optionally put a [TMDB v3 API key](https://www.themoviedb.org/settings/api) in
`tmdb.key` at the repo root (it's gitignored). It gets built in as the default
for title artwork. Without one, users can still enter their own under
**Settings → Discovery → Personal TMDB Key**.

```bash
tool/install-tv.sh 192.168.1.50:5555
```

That builds the release TV APK and updates it **in place** with `adb install -r`,
so your sign-in survives updates. (`flutter install` uninstalls first, which
logs you out.) You can also set `VIXEO_TV` instead of passing the address.

Or build by hand:

```bash
flutter build apk --release --flavor tv --dart-define=TMDB_API_KEY=your_key
flutter build apk --release --flavor mobile   # the phone app (dev.vixeo.mobile)
```

### Release signing

Release builds use `android/key.properties` and the keystore it points at when
present, and fall back to the debug key otherwise. Keep a stable key if you want
updates to install over each other. Both files are gitignored.

```properties
# android/key.properties
storeFile=vixeo-release.jks
storePassword=…
keyAlias=…
keyPassword=…
```

### First run

Enter your server's address (e.g. `192.168.1.10:8096`; `http://` is assumed),
then pick a profile and sign in with your password or **Quick Connect**.
Configure Seerr under **Settings → Discovery** if you aren't using the plugin's
proxy.

## Companion plugin: Vixeo.Server

The plugin lives in [`server/`](server/README.md). In short:

```bash
cd server/Vixeo.Server
dotnet publish -c Release -o ./bin/publish
```

Copy `Vixeo.Server.dll` and `meta.json` into `plugins/Vixeo_<version>/` in your
Jellyfin data directory, restart Jellyfin, and configure it under
**Dashboard → Plugins → Vixeo** (Seerr URL and key, MDBList key, theme). The
plugin must be built against the exact Jellyfin version you run. See the
[server README](server/README.md) for version pinning and the full API.

## Development

```bash
flutter analyze
flutter test
flutter run --flavor tv -d <device>
```

The UI is laid out for a 1920×1080 logical canvas and scaled to the display.
Most screens are written against D-pad key events rather than touch, so test on
a real TV or an Android TV emulator.

## Credits

Vixeo uses metadata and images from [TMDB](https://www.themoviedb.org/) but is
not endorsed or certified by TMDB. Ratings come from
[MDBList](https://mdblist.com/). Requests are handled by
[Seerr](https://github.com/seerr-team/seerr). The Rubik font is used under the SIL Open
Font License. Screenshots show artwork from the respective rights holders, used
only to illustrate the app.

## License

Vixeo is free software: you can redistribute it and/or modify it under the
terms of the [GNU General Public License](LICENSE) as published by the Free
Software Foundation, either version 3 of the License, or (at your option) any
later version.
