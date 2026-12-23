import AppKit
import AVFoundation

/// 動画の再生と、動画の下に置く操作の列
final class VideoController: NSObject {
    static let barHeight: CGFloat = 46
    let bar = NSView()
    let player = AVPlayer()
    /// 画素数が分かったとき(表示の準備ができたとき)
    var onReady: ((CGSize) -> Void)?
    var onFailure: (() -> Void)?

    private let playButton = NSButton()
    private let elapsed = NSTextField(labelWithString: "0:00.00")
    private let total = NSTextField(labelWithString: "0:00.00")
    private let seekBar = SeekBar()
    private let muteButton = NSButton()
    private let volume = NSSlider(value: Settings.volume, minValue: 0, maxValue: 1, target: nil, action: nil)
    private var timer: Any?
    private var observations: [NSKeyValueObservation] = []
    private var itemObservation: NSKeyValueObservation?
    private var loading: Task<Void, Never>?
    private(set) var duration = 0.0
    private var isScrubbing = false
    private var resumesAfterScrub = false
    /// 移動の処理中に来た次の行き先。いちばん新しいものだけを実行する。
    private var pendingSeek: (time: Double, exact: Bool)?
    private var isSeeking = false

    /// 押している間を知らせるシークバー
    private final class SeekBar: NSSlider {
        var onBegin: (() -> Void)?
        var onEnd: (() -> Void)?
        override func mouseDown(with event: NSEvent) {
            onBegin?()
            super.mouseDown(with: event)
            onEnd?()
        }
    }

    override init() {
        super.init()
        player.volume = Float(Settings.volume)
        player.actionAtItemEnd = .pause
        buildBar()
        observations = [player.observe(\.timeControlStatus) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updatePlayButton() }
        }]
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            guard let self, !self.isScrubbing, !self.isSeeking else { return }
            self.show(time: time.seconds)
        }
    }

    deinit { if let timer { player.removeTimeObserver(timer) } }

    var isPlaying: Bool { player.timeControlStatus != .paused }
    var currentTime: Double { player.currentTime().seconds }

    private func buildBar() {
        func setUp(_ b: NSButton, _ symbol: String, _ tip: String, _ action: Selector) {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.imagePosition = .imageOnly
            b.bezelStyle = .push
            b.toolTip = tip
            b.setAccessibilityLabel(tip)
            b.target = self
            b.action = action
            b.refusesFirstResponder = true
        }
        let back = NSButton(), forward = NSButton()
        setUp(playButton, "play.fill", "再生/一時停止(スペース)", #selector(togglePlay))
        setUp(back, "backward.frame.fill", "1コマ戻す(,)", #selector(stepBack))
        setUp(forward, "forward.frame.fill", "1コマ送る(.)", #selector(stepForward))
        setUp(muteButton, "speaker.wave.2.fill", "消音", #selector(toggleMute))
        // 押し続けると、続けてコマ送りする
        for b in [back, forward] {
            b.isContinuous = true
            b.setPeriodicDelay(0.4, interval: 0.08)
            b.sendAction(on: [.leftMouseDown, .periodic])
        }
        playButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        muteButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        for label in [elapsed, total] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        }
        seekBar.minValue = 0
        seekBar.isContinuous = true
        seekBar.target = self
        seekBar.action = #selector(seekBarMoved)
        seekBar.setAccessibilityLabel("再生位置")
        seekBar.refusesFirstResponder = true
        seekBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        seekBar.onBegin = { [weak self] in self?.beginScrub() }
        seekBar.onEnd = { [weak self] in self?.endScrub() }
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.setAccessibilityLabel("音量")
        volume.toolTip = "音量"
        volume.refusesFirstResponder = true
        volume.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let row = NSStackView(views: [back, playButton, forward, elapsed, seekBar, total, muteButton, volume])
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
    }

    // MARK: 読み込み

    /// 読み込みは裏で行い、準備ができたら再生を始める
    func open(_ url: URL) {
        close()
        let asset = AVURLAsset(url: url)
        loading = Task { @MainActor [weak self] in
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
                let (size, transform, length, playable) = (
                    try await track.load(.naturalSize), try await track.load(.preferredTransform),
                    try await asset.load(.duration), try await asset.load(.isPlayable))
                guard !Task.isCancelled, let self else { return }
                guard playable else { throw CocoaError(.fileReadCorruptFile) }
                self.duration = length.seconds.isFinite ? length.seconds : 0
                self.seekBar.maxValue = max(self.duration, 0.01)
                self.total.stringValue = Self.text(self.duration)
                self.setEnabled(true)
                let item = AVPlayerItem(asset: asset)
                self.itemObservation = item.observe(\.status) { [weak self] item, _ in
                    if item.status == .failed { DispatchQueue.main.async { self?.fail(item) } }
                }
                self.player.replaceCurrentItem(with: item)
                let shown = CGRect(origin: .zero, size: size).applying(transform)
                self.onReady?(CGSize(width: abs(shown.width), height: abs(shown.height)))
                self.player.play()
            } catch {
                guard !Task.isCancelled else { return }
                self?.onFailure?()
            }
        }
    }

    private func fail(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        close()
        onFailure?()
    }

    func close() {
        loading?.cancel()
        loading = nil
        itemObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        pendingSeek = nil
        isSeeking = false
        isScrubbing = false
        duration = 0
        show(time: 0)
        total.stringValue = Self.text(0)
        setEnabled(false)
    }

    private func setEnabled(_ enabled: Bool) {
        (bar.subviews.first as? NSStackView)?.views.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = enabled }
    }

    // MARK: 操作

    @objc func togglePlay() {
        guard player.currentItem != nil else { return }
        if isPlaying {
            player.pause()
        } else {
            // 最後まで見終わっていたら、最初から
            if currentTime >= duration - 0.05 { seek(to: 0, exact: true) }
            player.play()
        }
    }

    @objc func stepForward() { step(1) }
    @objc func stepBack() { step(-1) }

    private func step(_ count: Int) {
        guard let item = player.currentItem else { return }
        player.pause()
        item.step(byCount: count)
        show(time: currentTime)
    }

    func beginScrub() {
        guard player.currentItem != nil else { return }
        resumesAfterScrub = isPlaying
        isScrubbing = true
        player.pause()
    }

    func scrub(to time: Double) {
        elapsed.stringValue = Self.text(time)
        seek(to: time, exact: !isScrubbing)
    }

    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        seek(to: seekBar.doubleValue, exact: true)
        if resumesAfterScrub, seekBar.doubleValue < duration - 0.05 { player.play() }
    }

    @objc private func seekBarMoved() { scrub(to: seekBar.doubleValue) }

    /// ドラッグ中は、前の移動が終わってから最新の位置へ動かす。指の動きに遅れず付いてくる。
    private func seek(to time: Double, exact: Bool) {
        guard let item = player.currentItem else { return }
        guard !isSeeking else { pendingSeek = (time, exact); return }
        isSeeking = true
        let tolerance = exact ? CMTime.zero : CMTime(value: 1, timescale: 10)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 60000), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, item === self.player.currentItem else { return }
                self.isSeeking = false
                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    self.seek(to: next.time, exact: next.exact)
                } else if !self.isScrubbing {
                    self.show(time: self.currentTime)
                }
            }
        }
    }

    @objc private func volumeChanged() {
        Settings.volume = volume.doubleValue
        player.volume = volume.floatValue
        player.isMuted = false
        updateMuteButton()
    }

    @objc private func toggleMute() {
        player.isMuted.toggle()
        updateMuteButton()
    }

    // MARK: 表示

    private func updateMuteButton() {
        let silent = player.isMuted || player.volume == 0
        muteButton.image = NSImage(systemSymbolName: silent ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: "消音")
    }

    private func updatePlayButton() {
        playButton.image = NSImage(systemSymbolName: isPlaying ? "pause.fill" : "play.fill",
                                   accessibilityDescription: isPlaying ? "一時停止" : "再生")
    }

    private func show(time: Double) {
        guard time.isFinite else { return }
        seekBar.doubleValue = time
        elapsed.stringValue = Self.text(time)
    }

    /// 1コマの違いも分かるよう、100分の1秒まで出す
    static func text(_ time: Double) -> String {
        let hundredths = Int((max(0, time) * 100).rounded(.down))
        let (m, s, h) = (hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
        return m >= 60 ? String(format: "%d:%02d:%02d.%02d", m / 60, m % 60, s, h) : String(format: "%d:%02d.%02d", m, s, h)
    }
}
