import Foundation
import SwiftUI
import AVKit

// MARK: - SimpleVideoPlayerViewModel

@MainActor
class SimpleVideoPlayerViewModel: ObservableObject {
    // MARK: - Published Properties (View State)
    @Published var player: AVPlayer?
    @Published var isLoading = true
    @Published var errorMessage: String?
    
    // MARK: - Dependencies
    private let assetService: AssetService
    private let authenticationService: AuthenticationService
    
    // MARK: - Configuration
    let asset: ImmichAsset
    
    // MARK: - Internal State
    private var hasAttemptedLoad = false
    
    // MARK: - Initialization
    
    init(
        asset: ImmichAsset,
        assetService: AssetService,
        authenticationService: AuthenticationService
    ) {
        self.asset = asset
        self.assetService = assetService
        self.authenticationService = authenticationService
    }
    
    // MARK: - Public Methods
    
    /// Loads the video if not already loaded
    func loadVideoIfNeeded(force: Bool = false) async {
        guard !hasAttemptedLoad || force else { return }
        
        hasAttemptedLoad = true
        isLoading = true
        errorMessage = nil
        
        debugLog("SimpleVideoPlayerViewModel: Loading video for asset \(asset.id)")
        
        // Validate asset type
        guard asset.type == .video else {
            debugLog("SimpleVideoPlayerViewModel: Asset is not a video")
            errorMessage = String(localized: "This asset is not a video")
            isLoading = false
            return
        }
        
        // Try the playback endpoint first, then fall back to original if needed
        await loadVideoFromEndpoint(useOriginal: false)
    }
    
    /// Use the same header-only authentication for playback, seeking and the original file.
    func makeVideoAsset(useOriginal: Bool) async throws -> AVURLAsset {
        let server = authenticationService.baseURL
        let headers = authenticationService.getAuthHeaders()
        guard !headers.isEmpty else { throw VideoPlaybackError.authenticationFailed }

        let url = try await (useOriginal
            ? assetService.loadOriginalVideoURL(asset: asset)
            : assetService.loadVideoURL(asset: asset))
        // Don't send a previous account's credentials if the server changed during URL resolution.
        guard server == authenticationService.baseURL, headers == authenticationService.getAuthHeaders() else {
            throw CancellationError()
        }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }

    /// Loads video from specified endpoint (playback or original)
    private func loadVideoFromEndpoint(useOriginal: Bool) async {
        do {
            let urlAsset = try await makeVideoAsset(useOriginal: useOriginal)
            guard try await urlAsset.load(.isPlayable) else {
                throw VideoPlaybackError.unknown
            }
            
            // Create player
            let playerItem = AVPlayerItem(asset: urlAsset)
            let player = AVPlayer(playerItem: playerItem)
            
            debugLog("SimpleVideoPlayerViewModel: Player created successfully")
            self.player = player
            self.isLoading = false
        } catch is CancellationError {
            isLoading = false
        } catch VideoPlaybackError.authenticationFailed {
            handleLoadError(VideoPlaybackError.authenticationFailed)
        } catch {
            if !useOriginal {
                debugLog("SimpleVideoPlayerViewModel: Falling back to original endpoint after error")
                await loadVideoFromEndpoint(useOriginal: true)
                return
            }
            
            handleLoadError(error)
        }
    }
    
    /// Retries loading the video
    func retry() async {
        cleanup()
        await loadVideoIfNeeded(force: true)
    }
    
    /// Retries with the original video endpoint (fallback)
    func retryWithFallback() async {
        cleanup()
        hasAttemptedLoad = true
        isLoading = true
        errorMessage = nil
        
        // Skip playback endpoint and go directly to original
        await loadVideoFromEndpoint(useOriginal: true)
    }
    
    /// Cleans up the player
    func cleanup() {
        debugLog("SimpleVideoPlayerViewModel: Cleaning up player")
        
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        hasAttemptedLoad = false
    }
    
    // MARK: - Error Handling
    
    private func handleLoadError(_ error: Error) {
        isLoading = false
        
        let nsError = error as NSError
        debugLog("SimpleVideoPlayerViewModel: Error domain: \(nsError.domain), code: \(nsError.code)")
        
        // Map error to user-friendly message
        errorMessage = mapErrorToMessage(nsError)
    }
    
    private func mapErrorToMessage(_ error: NSError) -> String {
        // URL errors
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorTimedOut:
                return "Connection timed out. Please check your network."
            case NSURLErrorNotConnectedToInternet:
                return "No internet connection."
            case NSURLErrorNetworkConnectionLost:
                return "Network connection lost."
            case NSURLErrorCannotFindHost:
                return "Cannot reach server. Please check the server URL."
            case NSURLErrorSecureConnectionFailed:
                return "Secure connection failed. Please check server configuration."
            case NSURLErrorUserAuthenticationRequired:
                return "Authentication required. Please sign in again."
            default:
                return "Network error: \(error.localizedDescription)"
            }
        }
        
        // AVFoundation errors
        if error.domain == AVFoundationErrorDomain {
            switch error.code {
            case AVError.Code.unknown.rawValue:
                return "Unknown playback error. Please try again."
            case AVError.Code.serverIncorrectlyConfigured.rawValue:
                return "Server configuration error. The video format may not be supported."
            case AVError.Code.noLongerPlayable.rawValue:
                return "Video is no longer available for playback."
            case AVError.Code.mediaServicesWereReset.rawValue:
                return "Media services were reset. Please try again."
            case AVError.Code.decodeFailed.rawValue:
                return "Failed to decode video. The format may not be supported."
            default:
                return "Playback error: \(error.localizedDescription)"
            }
        }
        
        // VideoPlaybackError
        if let playbackError = error as? VideoPlaybackError {
            return playbackError.localizedDescription
        }
        
        return error.localizedDescription
    }
}

// MARK: - Video Playback Error

enum VideoPlaybackError: Error, LocalizedError {
    case invalidURL
    case authenticationFailed
    case notAVideo
    case serverError(Int)
    case unknown
    
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid video URL"
        case .authenticationFailed:
            return "Authentication failed. Please sign in again."
        case .notAVideo:
            return "This asset is not a video"
        case .serverError(let code):
            return "Server error (HTTP \(code))"
        case .unknown:
            return "Unknown error occurred"
        }
    }
}

// MARK: - ImmichError Extension

extension ImmichError {
    static var videoPlaybackFailed: ImmichError {
        return .clientError(400)
    }
}
