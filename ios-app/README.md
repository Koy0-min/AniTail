# Animetail for iOS

A native SwiftUI rewrite of the Animetail Android app, living alongside the
Kotlin/Compose codebase in this repository. Inspired by Dartotsu's iOS
architecture, v0.2 adds a **JavaScriptCore Sora-compatible extension bridge**,
a native **AVPlayer** video screen with automatic progress sync, **AniList
library pull-sync**, and a **GitHub Actions macOS CI workflow** that builds
unsigned `.ipa` packages directly from Windows commits.

## Requirements

- **macOS** with **Xcode 16+** (the project uses Xcode file-system-synchronized
  groups, `objectVersion = 77`)
- iOS 17.0+ deployment target (iPhone and iPad)
- Zero third-party dependencies — Apple frameworks only (`SwiftUI`,
  `Observation`, `URLSession`, `AuthenticationServices`, `JavaScriptCore`,
  `AVKit`, `AVFoundation`)

> Developing on Windows? Push `ios-app/` and trigger the **Build iOS App**
> GitHub Actions workflow (`.github/workflows/ios-build.yml`) to verify the
> build on `macos-15` and download an unsigned `.ipa` artifact for AltStore,
> SideStore, or TrollStore.

## Running locally on Mac

1. Open `Animetail.xcodeproj` in Xcode 16+.
2. Select the **Animetail** scheme and an iOS 17+ simulator.
3. Run (⌘R). For device builds, set your development team under
   *Signing & Capabilities*.

## What works (v0.2)

| Area | Status |
| --- | --- |
| Home feed | ✅ Trending + current-season rows + **Continue Watching** from your library, AniList GraphQL API |
| Search | ✅ Debounced search with filters (genres, format, status, sort) and results grid |
| Detail | ✅ Banner/cover, meta chips, genres, next-airing countdown, description, extension episode grid + official links |
| JS Extension Bridge | ✅ Native `JavaScriptCore` runtime for third-party **Sora-compatible** module JSON URLs (`fetchv2`/`fetch`, `atob`/`btoa`, async Promises) — no bundled content/sources |
| Playback | ✅ Native `AVPlayer` (`VideoPlayerView`) with custom HTTP headers (`Referer`/`User-Agent`), quality switcher, playback speed, `+85s` OP skip, next/previous episode, and auto-watched sync at 85% |
| Library | ✅ Add/remove, watch status (Planning/Watching/Completed/Paused/Dropped), episode progress with auto-complete, JSON persistence in Application Support |
| AniList tracking | ✅ Sign-in (OAuth), automatic push of status & progress, and **Import list from AniList** (pull-sync) — **needs your own client ID**, see setup below |
| Settings | ✅ JS Extensions manager, AniList sign-in/import/sign-out, appearance picker (System/Light/Dark), About |
| iOS CI | ✅ `.github/workflows/ios-build.yml` compiles on `macos-15` and uploads `Animetail-iOS-unsigned.ipa` |
| App icon | ✅ Rendered from the Android launcher vector geometry |
| Downloads | ⛔ Placeholder — background `URLSession` queue not ported yet |
| MAL / TMDB / Simkl tracking | ⛔ Not started |
| Manga reader | ⛔ Not started |
| Home-screen widgets | ⛔ Excluded by design |

## AniList tracking setup

1. Go to <https://anilist.co/settings/developer> and create a new **API Client**
   (implicit flow).
2. Set the **Redirect URI** to `animetail://anilist-auth` (registered in
   `Info.plist`).
3. Copy the **Client ID** and paste it into `AniListTracker.clientId` in
   `ios-app/Animetail/Services/Tracking/AniListTracker.swift`, replacing
   `"PASTE_YOUR_ANILIST_CLIENT_ID"`.
4. Rebuild. Settings → AniList now shows **Sign in with AniList** and, once
   connected, **Import list from AniList**.

## Architecture

```
Animetail/
  AnimetailApp.swift              App entry; owns LibraryStore + TrackingStore + ExtensionStore
  Info.plist                      Bundle config, animetail:// URL scheme, launch screen
  Theme.swift                     Brand colors + AppearanceMode (System/Light/Dark)
  Models/
    Anime.swift                   Catalog-agnostic anime model + display label helpers
    LibraryEntry.swift            Saved-show snapshot + WatchStatus enum (+ AniList mapping)
    SearchFilters.swift           Filter options (genres/format/status/sort) shared by Search
    ExtensionModule.swift         Sora-compatible module manifest, episode, and stream models
  Services/
    AniListClient.swift           URLSession + GraphQL (trending / season / search / detail)
    LibraryStore.swift            @Observable store, JSON persistence, AniList merge helper
    Extensions/
      JSExtensionRuntime.swift    JavaScriptCore sandbox + URLSession fetchv2/fetch bridge
      ExtensionStore.swift        @Observable module registry, install/refresh/remove
    Tracking/
      AniListTracker.swift        Actor: OAuth token storage, push mutations, pull list query
      TrackingStore.swift         @Observable UI-facing state + importLibrary pull-sync
  Views/
    RootView.swift                TabView + appearance scheme
    HomeView.swift                Trending + Continue Watching + season sections
    SearchView.swift              .searchable + filter sheet + debounced results
    AnimeDetailView.swift         Detail screen; extension matching, episodes, player launch
    VideoPlayerView.swift         Native AVPlayer with headers, speed, +85s skip, auto-sync
    ExtensionsView.swift          Install/select/refresh/remove Sora-compatible JS modules
    LibraryView.swift             Filterable list, swipe-to-delete
    DownloadsView.swift           Placeholder
    SettingsView.swift            Extensions, AniList sign-in/import, appearance, About
    Components/
      AnimeCard.swift             Reusable poster card
```

## Roadmap (remaining)

1. Downloads: background `URLSession` download queue with persistence & offline playback
2. Additional trackers: MyAnimeList, Simkl, TMDB behind a shared `TrackerService` protocol
3. Manga reader (chapter/progress model + vertical/paged reader)
4. SwiftData/GRDB storage migration + unit tests
