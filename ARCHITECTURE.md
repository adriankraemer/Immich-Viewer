# Immich Viewer architecture

Immich Viewer is a SwiftUI app for tvOS 18.2 and later. It targets the Immich v4 API. The main app and the Top Shelf extension run in separate processes. They share account records, credentials, selected preferences and some Swift source, but not live service objects.

For setup and remote controls, see the [README](README.md). Before running tests, read the [test storage precautions](Immich-ViewerTests/README.md).

- [Service ownership and refresh](#service-ownership-and-refresh)
- [Authentication and requests](#authentication-and-requests)
- [Storage and migration](#storage-and-migration)
- [Asset queries and pagination](#asset-queries-and-pagination)
- [Navigation and discovery](#navigation-and-discovery)
- [Media and slideshows](#media-and-slideshows)
- [Caching](#caching)
- [Top Shelf and deep links](#top-shelf-and-deep-links)

## Service ownership and refresh

[Immich_ViewerApp](Immich-Viewer/Immich_ViewerApp.swift) registers preference defaults, creates [ContentView](Immich-Viewer/ContentView.swift) and handles incoming URLs. `ContentView` shows `SignInView` or the main `TabView` according to `AuthenticationService.isAuthenticated`.

The app uses MVVM. [Views](Immich-Viewer/Views/) handle focus, gestures and presentation. [View models](Immich-Viewer/ViewModels/) publish screen state and coordinate asynchronous work. [Services](Immich-Viewer/Services/) handle API requests, storage and data transformations. The lifetime of a service depends on its owner:

| Owner | State and services |
|---|---|
| `ContentView` (`@StateObject`) | `UserManager`, `NetworkService`, `AuthenticationService`, `AssetService`, `AlbumService`, `PeopleService`, `TagService`, `SearchService` |
| [LibrarySnapshot](Immich-Viewer/Services/LibrarySnapshot.swift) (`@State` in `ContentView`) | A new ID plus `FolderService`, `ExploreService`, `MapService` and `MemoriesService` for each library refresh |
| [SettingsView](Immich-Viewer/Views/Settings/SettingsView.swift) | Creates `StatsService` and its dependencies for the embedded statistics screen |
| Shared instances in the app process | `ThumbnailCache.shared`, `StatsCache.shared` and `GlobalErrorHandler.shared` |

### What a library refresh discards

`ContentView.refreshLibrary()` clears the statistics cache, replaces `LibrarySnapshot` and asks tvOS to refresh Top Shelf. The snapshot ID is the SwiftUI identity of the tab hierarchy and the automatic slideshow. Replacing it discards the old grids, providers and slideshow queues. Outstanding requests on the old snapshot cannot populate the replacement services.

- **Return from background while authenticated:** refresh the library and reset the inactivity clock, retaining the selected tab and slideshow preferences.
- **`refreshAllTabs` notification:** refresh the library, reapply the startup tab and clear the automatic slideshow album. This notification is also used outside account switching, for example after a successful manual refresh or an album-list sort change.
- **Transition to unauthenticated:** stop the inactivity timer, dismiss the automatic slideshow, refresh the library and prepare to reapply the startup tab after sign-in.

This is separate from clearing thumbnail files or deleting an account.

### Concurrency

The view models, `AuthenticationService`, `StatsCache` and `ThumbnailCache` use `@MainActor`. `NetworkService` isolates selected operations, including credential changes and `send`, rather than the entire class. Requests suspend while awaiting `URLSession`. Thumbnail disk reads and writes use a dedicated queue. Do not assume that `Task { ... }` moves synchronous work off the main actor.

## Authentication and requests

[SignInViewModel](Immich-Viewer/ViewModels/SignInViewModel.swift) requires a server address, email and either a password or an API key. It trims whitespace, adds `https://` when no supported scheme is present and strips a trailing slash. API paths are appended to this base URL.

| Login method | Initial request | Subsequent authenticated requests |
|---|---|---|
| Email and password | `POST /api/auth/login` returns an access token | `Authorization: Bearer <accessToken>` |
| Email and API key | `GET /api/users/me` validates the key | `x-api-key: <apiKey>` |

[UserManager](Immich-Viewer/Services/UserManager.swift) attempts to fetch `/api/users/{serverUserId}/profile-image`, saves the account and token, and records the active user. The server's user ID for the profile request is distinct from the [local account ID](Immich-Viewer/Models/UserModels.swift), which encodes `email@serverURL` as Base64.

### Startup and account switching

On startup, [AuthenticationService](Immich-Viewer/Services/AuthenticationService.swift) checks for a saved user and local credentials. With both available, it marks the session authenticated and requests `/api/users/me` asynchronously. A missing token is a local sign-in problem, not an HTTP rejection.

When switching accounts in Settings:

1. `UserManager.switchToUser` looks up the selected user's token. If it is missing, switching fails before changing the active user.
2. `UserManager` clears cookies for the **selected** server, updates `currentUser` and saves the active account ID.
3. `AuthenticationService` reloads network credentials, uses the saved profile as a starting point and requests `/api/users/me`. A non-401 profile failure can leave the saved profile in use.
4. After a successful switch, Settings posts `refreshAllTabs`.

### Error handling

[NetworkService](Immich-Viewer/Services/NetworkService.swift) builds authenticated requests with cookie handling disabled. Both JSON and raw-data requests go through `send`. A credential version check discards an old account's response before it can trigger reauthentication for a new account.

| Condition | Effect in the main app |
|---|---|
| Missing server URL or token | `missingCredentials` before sending an authenticated request |
| HTTP 401 for the current session | `notAuthenticated` invokes `onUnauthorized`. The authentication service clears in-memory credentials and presents sign-in again. Saved accounts are not deleted. |
| HTTP 403 | `forbidden` reports a permission problem without signing the user out. |
| Other HTTP errors, transport failures or decoding failures | The caller receives an error. These failures do not trigger the 401 callback. |

Individual screens decide how to display errors and whether to offer retry. The [error boundary](Immich-Viewer/Views/UniversalErrorHandler.swift) also listens for `universalErrorOccurred` with an `Error` in `notification.object`. It supplies its own context and replaces its content with `UniversalErrorDisplayView`. It does not catch arbitrary Swift errors, guarantee crash recovery or automatically dismiss after a timeout.

## Storage and migration

[HybridUserStorage](Immich-Viewer/Storage/HybridUserStorage.swift) implements [UserStorageWithTokens](Immich-Viewer/Protocols/UserStorage.swift). It delegates user records to `UserDefaultsStorage` and tokens to `KeychainTokenStorage`. `UserManager` manages the active account ID separately.

| Store | Contents |
|---|---|
| Standard `UserDefaults` | App preferences such as tab visibility, sorting, startup tab and slideshow settings |
| App Group `group.app.immich.photo` | JSON-encoded `SavedUser` records under `immich_user_{userId}`, including optional profile data; `currentActiveUserId`; Top Shelf preferences |
| Keychain | Generic password items with service `app.immich.photo`, account `token_{userId}` and accessibility `kSecAttrAccessibleWhenUnlocked` |

The [app](Immich-Viewer/Immich-Viewer.entitlements) and [extension](TopShelfExtension/TopShelfExtension.entitlements) declare the same App Group and Keychain access group, `$(AppIdentifierPrefix)app.immich.photo`. Keep these in sync with [AppConstants](Shared/AppConstants.swift) and [KeychainTokenStorage](Immich-Viewer/Storage/KeychainTokenStorage.swift). Removing an account through hybrid storage removes its record and token.

There are two distinct migration paths:

- [UserDefaultsStorage](Immich-Viewer/Storage/UserDefaultsStorage.swift) checks for a one-time migration from standard to shared defaults during initialization.
- [StorageMigration](Immich-Viewer/Storage/StorageMigration.swift) contains a separate legacy-token migration to Keychain. Its `createStorage()` helper calls that migration, but normal `UserManager` initialization constructs `HybridUserStorage` directly.

## Asset queries and pagination

[AssetService](Immich-Viewer/Services/AssetService.swift) builds metadata queries using [AssetFilter](Shared/AssetFilter.swift). The timeline filter requires `visibility == "timeline"` **and** `trashedAt == null`. Visibility alone does not exclude trash. Album, person, tag, city, Favorites and folder filters narrow this scope. Folder prefixes include a trailing slash so similarly named sibling folders do not match.

[SearchResult](Immich-Viewer/Models/ImmichModels.swift) contains `assets` and `nextCursor`. Pass `nil` to begin a query. For a server cursor, keep the filters and ordering unchanged and pass the token back without interpreting it.

The [search helpers](Immich-Viewer/Services/SearchService.swift) post to `/api/search/metadata` or `/api/search/smart`. `SearchResult.visiblePage` checks `ImmichAsset.isOnTimeline` on returned assets. If filtering leaves a page empty, it follows the next cursor until it finds visible results or reaches the end. It rejects a repeated cursor during that traversal.

### Choosing a provider

[AssetProviderFactory and the providers](Immich-Viewer/Services/AssetProvider.swift) expose `fetchAssets(cursor:limit:)` and `fetchRandomAssets(limit:)`, both returning `SearchResult`. [AssetGridViewModel](Immich-Viewer/ViewModels/AssetGridViewModel.swift) requests 30 items at a time. The meaning of a cursor depends on the provider:

| Provider | How it loads a page |
|---|---|
| `GeneralAssetProvider` | Forwards filters and server cursors to `AssetService`. Random selection uses `/api/search/random`. |
| `AlbumAssetProvider` | Collects all matching metadata in server pages of 500, then sorts and slices the snapshot locally. Shuffle samples the same snapshot. A new first-page request invalidates it. |
| `OnDemandCountryAssetProvider` | Gets a country's marker IDs from `ExploreService`, slices the IDs locally and fetches missing details for that slice. A new first-page request resets its ID and detail caches. |

The [Search screen](Immich-Viewer/ViewModels/SearchViewModel.swift) calls `SearchService` directly. The service accepts a cursor, but the screen currently displays the first returned page and does not request more on scroll.

## Navigation and discovery

The main interface uses tabs. Photos, People, Explore, Search and Settings are always present. Albums starts enabled; Tags, Folders and World Map start hidden. **Settings → Interface** controls optional tabs, startup selection and Explore mode. If the selected startup tab is unavailable, `ContentView` falls back to Photos. The sidebar is internal to Settings.

Collection screens reuse [SharedGridView](Immich-Viewer/Components/SharedGridView.swift). [GridDisplayable](Immich-Viewer/Models/ImmichModels.swift) supplies labels, identifiers and presentation metadata. [Thumbnail providers](Immich-Viewer/Components/ThumbnailProviders.swift) implement `loadThumbnails(for:)` asynchronously and return an array of images. Selecting a collection opens the appropriate detail view or asset grid.

- **Albums:** [AlbumService](Immich-Viewer/Services/AlbumService.swift) requests personal and shared albums. [AlbumListViewModel](Immich-Viewer/ViewModels/AlbumListViewModel.swift) adds Favorites as a synthetic album backed by the favorite filter, not a server album ID.
- **People, Tags and Folders:** [PeopleService](Immich-Viewer/Services/PeopleService.swift) pages through people, [TagService](Immich-Viewer/Services/TagService.swift) fetches tags, and [FolderService](Immich-Viewer/Services/FolderService.swift) builds folder trees and date groups for the timeline layout.
- **Explore → Places:** [ExploreService](Immich-Viewer/Services/ExploreService.swift) groups map markers by country. [ContinentMapper](Immich-Viewer/Models/LocationHierarchy.swift) organizes countries into continents. Selecting a country opens its asset grid.
- **Explore → Memories:** [MemoriesService](Immich-Viewer/Services/MemoriesService.swift) requests `/api/memories` and selects `on_this_day` entries matching today's month and day. [Memory conversion](Immich-Viewer/Models/MemoryModels.swift) excludes deleted memories and non-timeline assets. The screen only includes memories with photos.
- **Statistics:** [StatsService](Immich-Viewer/Services/StatsService.swift) combines asset counts, people counts including hidden people, and distinct countries, states and cities from location metadata.

### World Map

[MapService](Immich-Viewer/Services/MapService.swift) first requests `/api/map/markers` and falls back to a limited metadata search if that request fails. A [MapMarker](Immich-Viewer/Models/MapModels.swift) identifies an asset with `id`, `lat`, `lon` and optional location names. Counts belong to clusters, not individual markers.

[WorldMapViewModel](Immich-Viewer/ViewModels/WorldMapViewModel.swift) indexes markers by tile and clusters nearby markers. A region query visits intersecting tiles and filters candidate markers by bounds, so its cost depends on both tile count and marker density. Map and country detail requests resolve marker IDs through timeline-filtered metadata searches in batches of up to 100. A stale marker can therefore yield no asset.

## Media and slideshows

### Full-screen viewing

[AssetService](Immich-Viewer/Services/AssetService.swift) requests `/api/assets/{id}/original` for ordinary photos. For a recognized RAW MIME type it tries `/api/assets/{id}/thumbnail?size=preview` first, then tries the original if no preview was decoded. Trashed assets are rejected before direct image or video loading.

[FullScreenImageView](Immich-Viewer/Views/FullScreenImageView.swift) handles left/right navigation and the EXIF overlay. Video playback uses [AVPlayerViewController](Immich-Viewer/Views/SimpleVideoPlayerView.swift). [SimpleVideoPlayerViewModel](Immich-Viewer/ViewModels/SimpleVideoPlayerViewModel.swift) creates an `AVURLAsset` for the playback or original endpoint with authentication headers, keeping credentials out of the URL.

### Slideshow triggers and playback

Play/Pause in [AssetGridView](Immich-Viewer/Views/AssetGridView.swift) presents the slideshow. [SlideshowViewModel](Immich-Viewer/ViewModels/SlideshowViewModel.swift) queues images, skips videos and uses a timer to advance. Sequential playback does not automatically wrap at the end. Shuffle requests random batches unless the album is identified as shared. [SlideshowView](Immich-Viewer/Views/SlideshowView.swift) handles pause, resume and dismissal.

The [slideshow settings](Immich-Viewer/Views/Settings/SlideShowSettings.swift) select one image effect at a time and configure interval, background, overlays and shuffle. [ImageColorExtractor](Immich-Viewer/Services/ImageColorExtractor.swift) provides `extractDominantColorAsync(from:)` and `extractDominantColor(from:)` for color extraction.

### Automatic start

The [timeout picker](Immich-Viewer/Views/Settings/AutoSlideshowTimeoutPicker.swift) offers Off (`0`) or 1, 3, 5, 10, 15, 30 and 60 minutes. While enabled and authenticated, `ContentView` checks elapsed inactivity once per second. Tab changes and the root tap gesture reset the clock. `stopAutoSlideshowTimer` and `restartAutoSlideshowTimer` control the timer during playback.

When the timeout expires, the selected source determines the path:

- **Specific album:** `ContentView` presents `SlideshowView` directly for that album.
- **All Photos:** `ContentView` selects Photos, waits five seconds, then posts `startAutoSlideshow`. The asset grid receives the notification and starts playback.

## Caching

| Cache | Policy |
|---|---|
| [ThumbnailCache](Immich-Viewer/Services/ThumbnailCache.swift) in memory | `NSCache` with a 100 MiB cost limit and a 200-item count limit. These are eviction hints, not guaranteed memory bounds. |
| Thumbnail files | JPEG data under `Caches/ThumbnailCache`. Size cleanup targets 500 MiB and removes oldest files by creation date, not last access. The **Clear Expired** action removes files older than seven days. Cache controls are [debug-only](Immich-Viewer/Views/Settings/SettingsView.swift). |
| [StatsCache](Immich-Viewer/Services/StatsCache.swift) | In-memory data and `Documents/stats_cache.json` with a 24-hour expiry. Clearing the cache changes its generation so late results cannot repopulate it. |
| Map and Explore | Separate five-minute in-memory marker caches. Explore also caches location summaries. `WorldMapViewModel` keeps asset details by ID. |
| Memories | Results for the current calendar day, scoped to the `MemoriesService` instance. |

`ThumbnailCache.preloadThumbnails` checks whether entries are present. It does not download missing thumbnails. Actual loading is demand-driven through `getThumbnail` and its supplied loader.

## Top Shelf and deep links

[ContentProvider](TopShelfExtension/ContentProvider.swift) runs outside the app. It reads Top Shelf preferences and the active user from the App Group and retrieves the token through hybrid storage. It checks `/api/users/me` and makes its own authenticated requests.

1. Request 15 candidates from `/api/search/metadata` for recent photos or `/api/search/random` for random photos.
2. [TopShelfSearch](Shared/TopShelfSearch.swift) keeps up to 10 non-trashed timeline images. It accepts `width >= height` and images with missing dimensions.
3. Download previews to `Library/Caches/TopShelfTemp` in the App Group container. Remove files for IDs no longer selected. Disabling Top Shelf removes stale previews and returns no content.
4. Build a fullscreen carousel or compact section. An empty result or fetch failure produces a fallback item that opens the app.

### Following a photo link

The [app URL scheme](Immich-Viewer-Info.plist) accepts `immichgallery://asset/{id}`. `Immich_ViewerApp` posts `OpenAsset` with `userInfo["assetId"]`. `ContentView` switches to Photos and passes the ID to the grid. The grid attempts to focus the asset among loaded results and retries once after one second. It does not fetch an arbitrary ID or automatically present the full-screen viewer.
