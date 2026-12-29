import UIKit
import AVFoundation

/// Native in-app player. Engines embedded in the app, auto-switching
/// when one fails (same behaviour Muhammad asked for on Android):
///   live channels : VLC (.ts, deep buffer) -> AVPlayer (.m3u8)
///   MKV episodes  : VLC -> AVPlayer
///   MP4 films     : AVPlayer -> VLC
/// MPV/ExoPlayer choices from the web settings map onto this ladder;
/// the engine label shows the engine actually playing.
/// Controls: back, title, live badge, play/pause, -10/+10,
/// prev/next in queue, seek bar (VOD), buffering spinner, retry.
class PlayerViewController: UIViewController {
    var onReturn: ((Double, Double, Int) -> Void)?

    private let queue: [(url: String, title: String)]
    private var index: Int
    private let live: Bool
    private var startAt: Double
    private let engineChoice: String

    private enum Engine { case vlc, avPlayer }
    private var candidates: [Engine] = []
    private var candidateIndex = 0
    private var currentEngine: Engine = .avPlayer
    private var startedPlaying = false
    private var failTimer: Timer?
    private var hideTimer: Timer?
    private var controlsVisible = true
    private var isPausedByUser = false

    // AVPlayer
    private var avPlayer: AVPlayer?
    private var avLayer: AVPlayerLayer?
    private var statusObservation: NSKeyValueObservation?
    private var timeObserver: Any?

    // VLC
    private var vlc: VLCPlayerEngine?
    private var progressTimer: Timer?

    // UI
    private let videoContainer = UIView()
    private let topBar = UIView()
    private let bottomBar = UIView()
    private let titleLabel = UILabel()
    private let liveBadge = UILabel()
    private let engineLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let seekSlider = UISlider()
    private let timeLabel = UILabel()
    private let errorLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let navy = UIColor(red: 0.027, green: 0.067, blue: 0.149, alpha: 1)
    private let gold = UIColor(red: 0.85, green: 0.65, blue: 0.25, alpha: 1)

    init(queue: [(url: String, title: String)], index: Int, live: Bool,
         startAt: Double, engine: String) {
        self.queue = queue
        self.index = index
        self.live = live
        self.startAt = startAt
        self.engineChoice = engine
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        UIApplication.shared.isIdleTimerDisabled = true
        buildUI()
        startCurrent()
        pokeControls()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Engine ladder

    private func ladder(for urlString: String) -> [Engine] {
        let lower = urlString.lowercased()
        let isMKV = lower.contains(".mkv")
        var order: [Engine]
        switch engineChoice {
        case "vlc", "mpv":
            order = [.vlc, .avPlayer]
        case "internal", "exoplayer":
            order = live || isMKV ? [.vlc, .avPlayer] : [.avPlayer, .vlc]
        default: // auto: smoothest first
            order = live || isMKV ? [.vlc, .avPlayer] : [.avPlayer, .vlc]
        }
        if !VLCPlayerEngine.isAvailable {
            order = order.filter { $0 != .vlc }
        }
        return order.isEmpty ? [.avPlayer] : order
    }

    /// AVPlayer needs HLS for live; VLC wants the raw .ts stream
    /// (continuous, deep buffer — the smooth football path).
    private func urlForEngine(_ engine: Engine, _ raw: String) -> URL? {
        var s = raw
        if live {
            switch engine {
            case .avPlayer:
                if s.lowercased().contains(".ts") {
                    s = s.replacingOccurrences(of: ".ts", with: ".m3u8",
                                               options: .caseInsensitive)
                } else if !s.lowercased().contains(".m3u8") {
                    s += ".m3u8"
                }
            case .vlc:
                if s.lowercased().contains(".m3u8") {
                    s = s.replacingOccurrences(of: ".m3u8", with: ".ts",
                                               options: .caseInsensitive)
                }
            }
        }
        return URL(string: s)
    }

    private func startCurrent() {
        stopEngines()
        startedPlaying = false
        isPausedByUser = false
        errorLabel.isHidden = true
        retryButton.isHidden = true
        spinner.startAnimating()
        titleLabel.text = queue[index].title
        liveBadge.isHidden = !live
        seekSlider.isHidden = live
        timeLabel.isHidden = live
        candidates = ladder(for: queue[index].url)
        candidateIndex = 0
        tryCandidate()
        updatePlayButton()
    }

    private func tryCandidate() {
        guard candidateIndex < candidates.count else {
            showError()
            return
        }
        currentEngine = candidates[candidateIndex]
        engineLabel.text = currentEngine == .vlc ? "VLC" : "داخلي"
        guard let url = urlForEngine(currentEngine, queue[index].url) else {
            candidateFailed()
            return
        }
        spinner.startAnimating()
        failTimer?.invalidate()
        failTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self = self, !self.startedPlaying else { return }
            self.candidateFailed()
        }
        switch currentEngine {
        case .avPlayer: startAVPlayer(url: url)
        case .vlc: startVLC(url: url)
        }
    }

    private func candidateFailed() {
        failTimer?.invalidate()
        stopEngines()
        candidateIndex += 1
        if candidateIndex < candidates.count {
            tryCandidate()
        } else {
            showError()
        }
    }

    private func markPlaying() {
        if !startedPlaying {
            startedPlaying = true
            failTimer?.invalidate()
        }
        spinner.stopAnimating()
        updatePlayButton()
    }

    private func showError() {
        spinner.stopAnimating()
        errorLabel.isHidden = false
        retryButton.isHidden = false
        pokeControls()
    }

    private func stopEngines() {
        failTimer?.invalidate()
        progressTimer?.invalidate()
        statusObservation?.invalidate()
        statusObservation = nil
        if let observer = timeObserver {
            avPlayer?.removeTimeObserver(observer)
            timeObserver = nil
        }
        avPlayer?.pause()
        avPlayer = nil
        avLayer?.removeFromSuperlayer()
        avLayer = nil
        vlc?.stop()
        vlc?.view.removeFromSuperview()
        vlc = nil
    }

    // MARK: - AVPlayer

    private func startAVPlayer(url: URL) {
        let headers = ["User-Agent": "ELIAS-TV/1.0 (iPhone; AVPlayer)"]
        let asset = AVURLAsset(url: url,
                               options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = live ? 30 : 10
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        avPlayer = player

        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.frame = videoContainer.bounds
        videoContainer.layer.addSublayer(layer)
        avLayer = layer

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if item.status == .readyToPlay {
                    if self.startAt > 1 && !self.live {
                        let target = CMTime(seconds: self.startAt, preferredTimescale: 600)
                        self.avPlayer?.seek(to: target)
                    }
                    self.avPlayer?.play()
                    self.markPlaying()
                } else if item.status == .failed {
                    if self.startedPlaying { self.showError() } else { self.candidateFailed() }
                }
            }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(avItemEnded),
            name: .AVPlayerItemDidPlayToEndTime, object: item)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { [weak self] _ in
            self?.updateProgress()
        }
        player.play()
    }

    @objc private func avItemEnded() { playNext(auto: true) }

    // MARK: - VLC

    private func startVLC(url: URL) {
        let engine = VLCPlayerEngine()
        vlc = engine
        engine.view.frame = videoContainer.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoContainer.addSubview(engine.view)
        engine.onPlaying = { [weak self] in
            DispatchQueue.main.async { self?.markPlaying() }
        }
        engine.onError = { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.startedPlaying { self.showError() } else { self.candidateFailed() }
            }
        }
        engine.onEnded = { [weak self] in
            DispatchQueue.main.async { self?.playNext(auto: true) }
        }
        engine.play(url: url, startAt: live ? 0 : startAt)
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateProgress()
        }
    }

    // MARK: - Playback state helpers

    private var position: Double {
        switch currentEngine {
        case .avPlayer:
            guard let t = avPlayer?.currentTime().seconds, t.isFinite else { return 0 }
            return t
        case .vlc:
            return vlc?.position ?? 0
        }
    }

    private var duration: Double {
        switch currentEngine {
        case .avPlayer:
            guard let d = avPlayer?.currentItem?.duration.seconds, d.isFinite else { return 0 }
            return d
        case .vlc:
            return vlc?.duration ?? 0
        }
    }

    private var isPlayingNow: Bool {
        switch currentEngine {
        case .avPlayer: return (avPlayer?.rate ?? 0) > 0
        case .vlc: return vlc?.isPlaying ?? false
        }
    }

    private func updateProgress() {
        guard !live else { return }
        let pos = position
        let dur = duration
        if dur > 0 && !seekSlider.isTracking {
            seekSlider.value = Float(pos / dur)
        }
        timeLabel.text = "\(formatTime(pos)) / \(formatTime(dur))"
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%d:%02d", m, s)
    }

    private func seek(to seconds: Double) {
        switch currentEngine {
        case .avPlayer:
            avPlayer?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        case .vlc:
            vlc?.seek(to: seconds)
        }
    }

    // MARK: - Actions

    @objc private func closePlayer() {
        let pos = position
        let dur = duration
        stopEngines()
        dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            self.onReturn?(pos, dur, self.index)
        }
    }

    @objc private func togglePlay() {
        if isPlayingNow {
            isPausedByUser = true
            avPlayer?.pause()
            vlc?.pause()
        } else {
            isPausedByUser = false
            avPlayer?.play()
            vlc?.resume()
        }
        updatePlayButton()
        pokeControls()
    }

    @objc private func back10() { seek(to: max(position - 10, 0)); pokeControls() }
    @objc private func forward10() { seek(to: position + 10); pokeControls() }

    @objc private func playPrev() {
        guard index > 0 else { return }
        index -= 1
        startAt = 0
        startCurrent()
        pokeControls()
    }

    @objc private func playNextButton() { playNext(auto: false) }

    private func playNext(auto: Bool) {
        if index + 1 < queue.count {
            index += 1
            startAt = 0
            startCurrent()
        } else if auto && !live {
            closePlayer()
        }
        pokeControls()
    }

    @objc private func sliderChanged() {
        let dur = duration
        guard dur > 0 else { return }
        seek(to: Double(seekSlider.value) * dur)
    }

    @objc private func retry() { startCurrent() }

    @objc private func tappedVideo() {
        controlsVisible.toggle()
        applyControlsVisibility()
        if controlsVisible { pokeControls() }
    }

    private func pokeControls() {
        controlsVisible = true
        applyControlsVisibility()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
            guard let self = self, self.errorLabel.isHidden else { return }
            self.controlsVisible = false
            self.applyControlsVisibility()
        }
    }

    private func applyControlsVisibility() {
        UIView.animate(withDuration: 0.25) {
            self.topBar.alpha = self.controlsVisible ? 1 : 0
            self.bottomBar.alpha = self.controlsVisible ? 1 : 0
            self.playButton.alpha = self.controlsVisible ? 1 : 0
        }
    }

    private func updatePlayButton() {
        let name = isPlayingNow || !isPausedByUser ? "pause.circle.fill" : "play.circle.fill"
        playButton.setImage(UIImage(systemName: name), for: .normal)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        avLayer?.frame = videoContainer.bounds
    }

    // MARK: - UI (navy/gold, same arrangement as web player)

    private func buildUI() {
        videoContainer.frame = view.bounds
        videoContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoContainer.backgroundColor = .black
        view.addSubview(videoContainer)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedVideo))
        videoContainer.addGestureRecognizer(tap)

        spinner.color = gold
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        // Top bar: back, title, live badge, engine
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        let back = UIButton(type: .system)
        back.setImage(UIImage(systemName: "chevron.forward"), for: .normal)
        back.tintColor = .white
        back.translatesAutoresizingMaskIntoConstraints = false
        back.addTarget(self, action: #selector(closePlayer), for: .touchUpInside)
        topBar.addSubview(back)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(titleLabel)

        liveBadge.text = " مباشر "
        liveBadge.textColor = navy
        liveBadge.backgroundColor = gold
        liveBadge.font = .systemFont(ofSize: 12, weight: .bold)
        liveBadge.layer.cornerRadius = 6
        liveBadge.clipsToBounds = true
        liveBadge.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(liveBadge)

        engineLabel.textColor = gold
        engineLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        engineLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(engineLabel)

        // Center play/pause
        playButton.tintColor = gold
        playButton.contentVerticalAlignment = .fill
        playButton.contentHorizontalAlignment = .fill
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        view.addSubview(playButton)

        // Bottom bar: prev, -10, +10, next, seek, time
        bottomBar.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        let prev = controlButton("backward.end.fill", #selector(playPrev))
        let back10Button = controlButton("gobackward.10", #selector(back10))
        let fwd10Button = controlButton("goforward.10", #selector(forward10))
        let next = controlButton("forward.end.fill", #selector(playNextButton))
        let row = UIStackView(arrangedSubviews: [prev, back10Button, fwd10Button, next])
        row.axis = .horizontal
        row.spacing = 28
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(row)

        seekSlider.minimumTrackTintColor = gold
        seekSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        seekSlider.thumbTintColor = gold
        seekSlider.translatesAutoresizingMaskIntoConstraints = false
        seekSlider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        bottomBar.addSubview(seekSlider)

        timeLabel.textColor = .white
        timeLabel.font = .systemFont(ofSize: 13)
        timeLabel.textAlignment = .center
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(timeLabel)

        errorLabel.text = "تعذّر تشغيل البث هسه، جرّب إعادة المحاولة أو قناة ثانية"
        errorLabel.textColor = .white
        errorLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorLabel)

        retryButton.setTitle("إعادة المحاولة", for: .normal)
        retryButton.setTitleColor(navy, for: .normal)
        retryButton.backgroundColor = gold
        retryButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .bold)
        retryButton.layer.cornerRadius = 14
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        view.addSubview(retryButton)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 56),
            back.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            back.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            back.widthAnchor.constraint(equalToConstant: 44),
            back.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.trailingAnchor.constraint(equalTo: back.leadingAnchor, constant: -8),
            titleLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            liveBadge.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            liveBadge.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            engineLabel.leadingAnchor.constraint(equalTo: liveBadge.trailingAnchor, constant: 10),
            engineLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            playButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 76),
            playButton.heightAnchor.constraint(equalToConstant: 76),

            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 92),
            row.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            row.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 8),
            seekSlider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 24),
            seekSlider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -24),
            seekSlider.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 6),
            timeLabel.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            timeLabel.topAnchor.constraint(equalTo: seekSlider.bottomAnchor, constant: 2),

            errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -30),
            errorLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            errorLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 20),
            retryButton.widthAnchor.constraint(equalToConstant: 200),
            retryButton.heightAnchor.constraint(equalToConstant: 50)
        ])
    }

    private func controlButton(_ symbol: String, _ action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = .white
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }
}
