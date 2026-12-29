# Testing Immich Viewer

> [!WARNING]
> **Use a disposable tvOS simulator without saved Immich accounts.**
> [HybridUserStorageTests](HybridUserStorageTests.swift) uses the app's actual
> [HybridUserStorage](../Immich-Viewer/Storage/HybridUserStorage.swift) and calls
> `removeAllUserData()`. This clears shared user records and the app's Keychain
> tokens on the selected test destination. Running only the unit-test target
> still includes these tests.

## Run in Xcode

1. Open `Immich-Viewer.xcodeproj` and select the **Immich-Viewer** scheme.
2. Choose a disposable Apple TV simulator running **tvOS 18.2 or later**.
3. Press **⌘U** to run both test targets, or use the Test navigator (**⌘6**) to run an individual suite.

## Run from the command line

From the repository root, list destinations available to the [shared scheme](../Immich-Viewer.xcodeproj/xcshareddata/xcschemes/Immich-Viewer.xcscheme):

```sh
xcodebuild -scheme Immich-Viewer -showdestinations
```

Replace `<UDID>` with the `id` of your disposable **tvOS Simulator** destination:

```sh
xcodebuild test -scheme Immich-Viewer -destination 'platform=tvOS Simulator,id=<UDID>'
```

To narrow the run, append **one** of these options to the test command:

- `-only-testing:Immich-ViewerTests` runs the Swift Testing target, including storage tests.
- `-only-testing:Immich-ViewerUITests` runs the XCTest UI target.

## What the tests cover

### Accounts and storage

- [UserManagerTests](UserManagerTests.swift): saving, finding and switching accounts, grouping by server, missing tokens, removal, logout and selection of the next user.
- [AuthenticationServiceTests](AuthenticationServiceTests.swift): authentication state, bearer and API-key headers, missing tokens, credential updates and sign-in state.
- [NetworkServiceTests](NetworkServiceTests.swift): credential initialization, updates and clearing, missing local credentials and error descriptions.
- [HybridUserStorageTests](HybridUserStorageTests.swift): user and token persistence, multiple accounts, missing tokens and deletion from both stores.

[MockUserStorage](MockUserStorage.swift) implements `UserStorageWithTokens` in memory for tests that inject it. It does not replace storage across the whole test target.

### Immich v4 and media

- [ImmichCompatibilityTests](ImmichCompatibilityTests.swift) uses a `URLProtocol` stub to exercise v4 request and response handling. Cases include people pagination, search filters and cursors, album snapshots, slideshow refresh, map lookups, Favorites counts, video URLs and both login methods. It also distinguishes missing credentials, HTTP 401 (sign in again without deleting saved accounts) and HTTP 403 (preserve the session).
- [TrashExclusionTests](TrashExclusionTests.swift) checks recent and random Top Shelf filtering, memory covers, direct media access, library refresh and statistics invalidation.
- [AssetServiceTests](AssetServiceTests.swift) checks MIME-type fixtures, video metadata, asset equality by ID and rejection of video URL requests for non-video assets. The RAW and non-RAW fixtures check the stored MIME type, not which image endpoint the service requests.

### UI and launch

The [UI test target](../Immich-ViewerUITests/) contains launch checks, launch screenshots and a launch performance measurement. These tests do not walk through a signed-in library.

## Useful next tests

- Stub image requests and verify preview-first handling for recognized RAW files, fallback to the original, and original requests for standard photos.
- Exercise remote navigation through a grid, photo details, slideshow pause/resume and dismissal.
- Check Top Shelf links to assets both inside and outside the loaded Photos grid.
- Measure map and grid behavior with a large fixture library.

See [Architecture](../ARCHITECTURE.md) for the request, storage and refresh paths behind these tests.

