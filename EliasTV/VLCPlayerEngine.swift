import UIKit

/// Embedded VLC engine (MobileVLCKit via CocoaPods, see Podfile).
/// Handles the formats AVPlayer cannot: live .ts, MKV, HEVC.
/// When the pod is not installed the stub reports unavailable and
/// the player ladder falls through to AVPlayer — the app still
/// builds and runs with `pod install` skipped.
#if canImport(MobileVLCKit)
import MobileVLCKit

class VLCPlayerEngine: NSObject, VLCMediaPlayerDelegate {
    static let isAvailable = true
    let view = UIView()
    private let player = VLCMediaPlayer()
    var onPlaying: (() -> Void)?
    var onError: (() -> Void)?
    var onEnded: (() -> Void)?
    private var started = false

    override init() {
        super.init()
        view.backgroundColor = .black
        player.drawable = view
        player.delegate = self
    }

    func play(url: URL, startAt: Double) {
        started = false
        let media = VLCMedia(url: url)
        media.addOption(":http-user-agent=ELIAS-TV/1.0 (iPhone; VLC)")
        media.addOption(":network-caching=3000")
        media.addOption(":live-caching=3000")
        player.media = media
        player.play()
        if startAt > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.seek(to: startAt)
            }
        }
    }

    func pause() { player.pause() }
    func resume() { player.play() }
    func stop() { player.stop() }
    var isPlaying: Bool { player.isPlaying }
    var position: Double { Double(player.time.intValue) / 1000.0 }
    var duration: Double {
        guard let length = player.media?.length else { return 0 }
        return Double(length.intValue) / 1000.0
    }
    func seek(to seconds: Double) {
        player.time = VLCTime(int: Int32(seconds * 1000))
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        switch player.state {
        case .playing:
            if !started { started = true; onPlaying?() }
        case .error:
            onError?()
        case .ended, .stopped:
            if started { onEnded?() } else { onError?() }
        default:
            break
        }
    }
}
#else
class VLCPlayerEngine {
    static let isAvailable = false
    let view = UIView()
    var onPlaying: (() -> Void)?
    var onError: (() -> Void)?
    var onEnded: (() -> Void)?
    func play(url: URL, startAt: Double) { onError?() }
    func pause() {}
    func resume() {}
    func stop() {}
    var isPlaying: Bool { false }
    var position: Double { 0 }
    var duration: Double { 0 }
    func seek(to seconds: Double) {}
}
#endif
