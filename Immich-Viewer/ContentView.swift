import SwiftUI
import TVServices

/// Enumeration of all available tabs in the app
enum TabName: Int, CaseIterable {
    case photos = 0
    case albums = 1
    case people = 2
    case tags = 3
    case folders = 4
    case explore = 5
    case worldMap = 6
    case search = 7
    case settings = 8
    
    var title: String {
        switch self {
        case .photos: return String(localized: "Photos")
        case .albums: return String(localized: "Albums")
        case .people: return String(localized: "People")
        case .tags: return String(localized: "Tags")
        case .folders: return String(localized: "Folders")
        case .explore: return String(localized: "Explore")
        case .worldMap: return String(localized: "World Map")
        case .search: return String(localized: "Search")
        case .settings: return String(localized: "Settings")
        }
    }
    
    var iconName: String {
        switch self {
        case .photos: return "photo.on.rectangle"
        case .albums: return "folder"
        case .people: return "person.crop.circle"
        case .tags: return "tag"
        case .folders: return "folder.fill"
        case .explore: return "globe"
        case .worldMap: return "map"
        case .search: return "magnifyingglass"
        case .settings: return "gear"
        }
    }
}

extension Notification.Name {
    static let refreshAllTabs = Notification.Name(NotificationNames.refreshAllTabs)
}

struct ContentView: View {
    // MARK: - Auto Slideshow State
    /// Timeout in minutes before auto-slideshow starts (0 = disabled)
    @AppStorage(UserDefaultsKeys.autoSlideshowTimeout) private var autoSlideshowTimeout: Int = 0
    @AppStorage(UserDefaultsKeys.slideshowAlbumId) private var slideshowAlbumId: String = ""
    @AppStorage(UserDefaultsKeys.slideshowAlbumName) private var slideshowAlbumName: String = ""
    @State private var inactivityTimer: Timer? = nil
    @State private var lastInteractionDate = Date()
    @State private var showingAutoSlideshow = false
    @StateObject private var userManager = UserManager()
    @StateObject private var networkService: NetworkService
    @StateObject private var authService: AuthenticationService
    @StateObject private var assetService: AssetService
    @StateObject private var albumService: AlbumService
    @StateObject private var peopleService: PeopleService
    @StateObject private var tagService: TagService
    @StateObject private var searchService: SearchService
    @State private var library: LibrarySnapshot
    @Environment(\.scenePhase) private var scenePhase
    // MARK: - Tab Management
    @State private var selectedTab = 0
    @State private var needsDefaultTab = true
    @AppStorage(UserDefaultsKeys.showTagsTab) private var showTagsTab = false
    @AppStorage(UserDefaultsKeys.showFoldersTab) private var showFoldersTab = false
    @AppStorage(UserDefaultsKeys.showAlbumsTab) private var showAlbumsTab = true
    @AppStorage(UserDefaultsKeys.showWorldMapTab) private var showWorldMapTab = false
    @AppStorage(UserDefaultsKeys.defaultStartupTab) private var defaultStartupTab = "photos"
    @State private var searchTabHighlighted = false
    /// Asset ID from deep link to highlight when opening Photos tab
    @State private var deepLinkAssetId: String?
    
    init() {
        let userManager = UserManager()
        let networkService = NetworkService(userManager: userManager)
        _userManager = StateObject(wrappedValue: userManager)
        _networkService = StateObject(wrappedValue: networkService)
        _authService = StateObject(wrappedValue: AuthenticationService(networkService: networkService, userManager: userManager))
        _assetService = StateObject(wrappedValue: AssetService(networkService: networkService))
        _albumService = StateObject(wrappedValue: AlbumService(networkService: networkService))
        _peopleService = StateObject(wrappedValue: PeopleService(networkService: networkService))
        _tagService = StateObject(wrappedValue: TagService(networkService: networkService))
        _library = State(initialValue: LibrarySnapshot(networkService: networkService))
        _searchService = StateObject(wrappedValue: SearchService(networkService: networkService))
    }
    
    var body: some View {
        NavigationView {
            ZStack {
                if !authService.isAuthenticated {
                    // Show sign-in view
                    SignInView(authService: authService, userManager: userManager, mode: .signIn)
                        .errorBoundary(context: "Authentication")
                } else {
                    // Main app interface
                    TabView(selection: $selectedTab) {
                        AssetGridView(
                            assetService: assetService, 
                            authService: authService, 
                            assetProvider: AssetProviderFactory.createProvider(
                                isAllPhotos: true,
                                assetService: assetService
                            ),
                            albumId: nil, personId: nil, tagId: nil, city: nil, folderPath: nil, isAllPhotos: true, isFavorite: false,
                            onAssetsLoaded: nil, 
                            deepLinkAssetId: deepLinkAssetId
                        )
                        .errorBoundary(context: "Photos Tab")
                        .tabItem {
                            Image(systemName: TabName.photos.iconName)
                            Text(TabName.photos.title)
                        }
                        .tag(TabName.photos.rawValue)
                        
                        if showAlbumsTab {
                            AlbumListView(albumService: albumService, authService: authService, assetService: assetService, userManager: userManager)
                                .errorBoundary(context: "Albums Tab")
                                .tabItem {
                                    Image(systemName: TabName.albums.iconName)
                                    Text(TabName.albums.title)
                                }
                                .tag(TabName.albums.rawValue)
                        }
                        
                        PeopleGridView(peopleService: peopleService, authService: authService, assetService: assetService)
                            .errorBoundary(context: "People Tab")
                            .tabItem {
                                Image(systemName: TabName.people.iconName)
                                Text(TabName.people.title)
                            }
                            .tag(TabName.people.rawValue)
                        
                        if showTagsTab {
                            TagsGridView(tagService: tagService, authService: authService, assetService: assetService)
                                .errorBoundary(context: "Tags Tab")
                                .tabItem {
                                    Image(systemName: TabName.tags.iconName)
                                    Text(TabName.tags.title)
                                }
                                .tag(TabName.tags.rawValue)
                        }

                        if showFoldersTab {
                            FoldersView(folderService: library.folders, assetService: assetService, authService: authService)
                                .errorBoundary(context: "Folders Tab")
                                .tabItem {
                                    Image(systemName: TabName.folders.iconName)
                                    Text(TabName.folders.title)
                                }
                                .tag(TabName.folders.rawValue)
                        }
                        
                        ExploreView(exploreService: library.explore, assetService: assetService, authService: authService, memoriesService: library.memories)
                            .errorBoundary(context: "Explore Tab")
                            .tabItem {
                                Image(systemName: TabName.explore.iconName)
                                Text(TabName.explore.title)
                            }
                            .tag(TabName.explore.rawValue)
                        
                        if showWorldMapTab {
                            WorldMapView(mapService: library.map, assetService: assetService, authService: authService)
                                .errorBoundary(context: "WorldMap Tab")
                                .tabItem {
                                    Image(systemName: TabName.worldMap.iconName)
                                    Text(TabName.worldMap.title)
                                }
                                .tag(TabName.worldMap.rawValue)
                        }
                        
                        SearchView(searchService: searchService, assetService: assetService, authService: authService)
                            .errorBoundary(context: "Search Tab")
                            .tabItem {
                                Image(systemName: TabName.search.iconName)
                                Text(TabName.search.title)
                            }
                            .tag(TabName.search.rawValue)
                        
                        SettingsView(
                            authService: authService,
                            userManager: userManager,
                            albumService: albumService,
                            assetService: assetService
                        )
                            .errorBoundary(context: "Settings Tab")
                            .tabItem {
                                Image(systemName: TabName.settings.iconName)
                                Text(TabName.settings.title)
                            }
                            .tag(TabName.settings.rawValue)
                    }
                    .onAppear {
                        if needsDefaultTab {
                            setDefaultTab()
                            needsDefaultTab = false
                        }
                        startInactivityTimer()
                    }
                    .onChange(of: selectedTab) { oldValue, newValue in
                        searchTabHighlighted = false
                        resetInactivityTimer()
                    }
                    .onChange(of: autoSlideshowTimeout) { _, _ in
                        startInactivityTimer()
                    }
                    .onChange(of: showAlbumsTab) { _, enabled in
                        // Switch to Photos tab if Albums tab is disabled while user is viewing it
                        if !enabled && selectedTab == TabName.albums.rawValue {
                            selectedTab = TabName.photos.rawValue
                        }
                    }
                    .onChange(of: showFoldersTab) { _, enabled in
                        // Switch to Photos tab if Folders tab is disabled while user is viewing it
                        if !enabled && selectedTab == TabName.folders.rawValue {
                            selectedTab = TabName.photos.rawValue
                        }
                    }
                    .onChange(of: showWorldMapTab) { _, enabled in
                        // Switch to Photos tab if World Map tab is disabled while user is viewing it
                        if !enabled && selectedTab == TabName.worldMap.rawValue {
                            selectedTab = TabName.photos.rawValue
                        }
                    }
                    // Discard grids, their album providers, and any presented slideshow queues together.
                    .id(library.id)
                    // .accentColor(.blue)
                }
            }
            .navigationTitle("Immich-Viewer")
            .navigationBarHidden(true)
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onChange(of: authService.isAuthenticated) { _, authenticated in
            if !authenticated {
                needsDefaultTab = true
                inactivityTimer?.invalidate()
                inactivityTimer = nil
                showingAutoSlideshow = false
                refreshLibrary()
            }
        }
        .onChange(of: scenePhase) { previous, current in
            if current == .background {
                inactivityTimer?.invalidate()
                TVTopShelfContentProvider.topShelfContentDidChange()
            } else if previous == .background && authService.isAuthenticated {
                // Changes made on another device do not send this viewer a notification.
                // Keep the selected tab and slideshow preferences on a normal resume.
                lastInteractionDate = Date()
                refreshLibrary()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshAllTabs)) { _ in
            needsDefaultTab = true
            showingAutoSlideshow = false
            refreshLibrary()
            
            // Clear slideshow album selection on user switch (falls back to "All Photos")
            slideshowAlbumId = ""
            slideshowAlbumName = ""
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name(NotificationNames.openAsset))) { notification in
            // Handle deep link to open a specific asset
            if let assetId = notification.userInfo?["assetId"] as? String {
                debugLog("ContentView: Received OpenAsset notification for asset: \(assetId)")
                
                // Switch to Photos tab and set deep link asset ID for highlighting
                selectedTab = TabName.photos.rawValue
                deepLinkAssetId = assetId
                
                // Clear deep link after 1 second to prevent stale state
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    deepLinkAssetId = nil
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded { resetInactivityTimer() }
        )
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("stopAutoSlideshowTimer"))) { _ in
            debugLog("ContentView: Stopping auto-slideshow timer")
            inactivityTimer?.invalidate()
            inactivityTimer = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("restartAutoSlideshowTimer"))) { _ in
            debugLog("ContentView: Restarting auto-slideshow timer")
            resetInactivityTimer()
        }
        .fullScreenCover(isPresented: $showingAutoSlideshow) {
            SlideshowView(
                assetService: assetService,
                albumService: albumService,
                albumId: slideshowAlbumId.isEmpty ? nil : slideshowAlbumId,
                personId: nil,
                tagId: nil,
                city: nil,
                folderPath: nil,
                startingAssetId: nil,
                isFavorite: false,
                isAllPhotos: slideshowAlbumId.isEmpty
            )
            .id(library.id)
        }
    }

    private func refreshLibrary() {
        StatsCache.shared.clearCache()
        library = LibrarySnapshot(networkService: networkService)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
    
    // MARK: - Inactivity Timer Logic
    
    /// Starts the inactivity timer that triggers auto-slideshow after timeout
    private func startInactivityTimer() {
        inactivityTimer?.invalidate()
        inactivityTimer = nil
        if authService.isAuthenticated && autoSlideshowTimeout > 0 {
            debugLog("ContentView: Starting inactivity timer with timeout: \(autoSlideshowTimeout) minutes")
            // Check every second if timeout has been reached
            inactivityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                let elapsed = Date().timeIntervalSince(lastInteractionDate)
                if elapsed > Double(autoSlideshowTimeout * 60) {
                    debugLog("ContentView: Auto-slideshow timeout reached! Elapsed: \(elapsed) seconds")
                    inactivityTimer?.invalidate()
                    inactivityTimer = nil
                    
                    // Check if a specific album is selected for slideshow
                    if !slideshowAlbumId.isEmpty {
                        // Start slideshow directly with the selected album
                        debugLog("ContentView: Starting auto-slideshow with album: \(slideshowAlbumId)")
                        showingAutoSlideshow = true
                    } else {
                        // Default behavior: Switch to Photos tab and start auto slideshow
                        selectedTab = TabName.photos.rawValue
                        // Wait 5 seconds for tab switch animation to complete before starting slideshow
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                            NotificationCenter.default.post(name: NSNotification.Name(NotificationNames.startAutoSlideshow), object: nil)
                        }
                    }
                }
            }
        } else {
            debugLog("ContentView: Auto-slideshow disabled (timeout = 0)")
        }
    }
    
    /// Resets the inactivity timer when user interacts with the app
    
    private func resetInactivityTimer() {
        debugLog("ContentView: Resetting inactivity timer")
        lastInteractionDate = Date()
        startInactivityTimer() // Restart the timer
    }
    
    /// Sets the initial tab based on user preference, falling back to Photos if preferred tab is disabled
    private func setDefaultTab() {
        switch defaultStartupTab {
        case "photos":
            selectedTab = TabName.photos.rawValue
        case "albums":
            if showAlbumsTab {
                selectedTab = TabName.albums.rawValue
            } else {
                selectedTab = TabName.photos.rawValue
            }
        case "people":
            selectedTab = TabName.people.rawValue
        case "tags":
            if showTagsTab {
                selectedTab = TabName.tags.rawValue
            } else {
                // Default to photos if tags tab is disabled
                selectedTab = TabName.photos.rawValue
            }
        case "folders":
            if showFoldersTab {
                selectedTab = TabName.folders.rawValue
            } else {
                selectedTab = TabName.photos.rawValue
            }
        case "explore":
            selectedTab = TabName.explore.rawValue
        case "worldmap":
            if showWorldMapTab {
                selectedTab = TabName.worldMap.rawValue
            } else {
                selectedTab = TabName.photos.rawValue
            }
        case "search":
            selectedTab = TabName.search.rawValue
        case "settings":
            selectedTab = TabName.settings.rawValue
        default:
            selectedTab = TabName.photos.rawValue
        }
    }
}

#Preview {
    ContentView()
}
