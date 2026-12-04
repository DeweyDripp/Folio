import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit

/// Entry point for the full player. Its initializer stays cheap because
/// `NavigationLink` builds destinations eagerly for every visible cell; the
/// player model is only looked up once the screen actually appears.
struct AudiobookPlayerView: View {
    private let audiobook: Audiobook
    private let providedPlayer: AudiobookPlayerModel?
    @State private var resolvedPlayer: AudiobookPlayerModel?

    init(audiobook: Audiobook) {
        self.audiobook = audiobook
        self.providedPlayer = nil
    }

    init(player: AudiobookPlayerModel) {
        self.audiobook = player.audiobook
        self.providedPlayer = player
    }

    var body: some View {
        Group {
            if let player = providedPlayer ?? resolvedPlayer {
                AudiobookPlayerContent(player: player)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            guard providedPlayer == nil, resolvedPlayer == nil else { return }
            resolvedPlayer = AudiobookPlaybackStore.shared.player(for: audiobook)
        }
        .navigationTitle("Audiobook")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AudiobookPlayerContent: View {
    @ObservedObject var player: AudiobookPlayerModel
    @State private var showingBookmarkEditor = false
    @State private var controlsHeight: CGFloat = 400

    private var audiobook: Audiobook { player.audiobook }

    var body: some View {
        GeometryReader { geometry in
            if #available(iOS 27.1, *), let fold = tabletopFold(in: geometry) {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        artwork
                        bookDetails
                    }
                        .padding(12)
                        .frame(maxWidth: .infinity)
                        .frame(height: fold.minY)

                    Color.clear.frame(height: fold.height)

                    ScrollView {
                        playbackControls(compact: true)
                            .padding(12)
                            .frame(maxWidth: 640)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: max(0, geometry.size.height - fold.maxY))
                    .background(.thinMaterial)
                }
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        // Reserve room for the actual controls before sizing
                        // the cover. Large accessibility text can still scroll.
                        artwork.frame(height: max(0, min(320, geometry.size.height - controlsHeight - 44)))
                        playbackControls()
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { height in
                                controlsHeight = height
                            }
                    }
                    .padding(16)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            let playback = AudiobookPlaybackStore.shared
            // Opening another book's page must not stop the one that is playing.
            // A different book only takes over once the user presses play.
            if playback.currentPlayer == nil || playback.currentPlayer === player {
                playback.activate(player)
            }
            playback.setFullPlayerVisible(true, for: player)
            player.refresh()
        }
        .onDisappear {
            AudiobookPlaybackStore.shared.setFullPlayerVisible(false, for: player)
        }
        .sheet(isPresented: $showingBookmarkEditor) {
            BookmarkEditor { note in player.addBookmark(note: note); showingBookmarkEditor = false }
        }
    }

    /// A horizontal active division identifies the tabletop layout. Query in
    /// local coordinates so sheets, safe areas, and multitasking are respected.
    @available(iOS 27.1, *)
    private func tabletopFold(in geometry: GeometryProxy) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        guard let region = geometry.reservedRegions(kind: .division).first(where: {
            $0.isActive && $0.frame.width > $0.frame.height
        }) else { return nil }
        let frame = region.frame.intersection(bounds)
        guard !frame.isNull, frame.height > 0 else { return nil }
        let top = max(0, frame.minY - region.margins.top)
        let bottom = min(bounds.height, frame.maxY + region.margins.bottom)
        guard top > 0, bottom < bounds.height else { return nil }
        return CGRect(x: 0, y: top, width: bounds.width, height: bottom - top)
    }

    private var artwork: some View {
        GeometryReader { geometry in
            let side = max(0, min(geometry.size.width, geometry.size.height))
            Group {
                if let image = player.coverImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "headphones.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.indigo)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .shadow(radius: 10)
            .accessibilityLabel("Cover of \(audiobook.title)")
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private var bookDetails: some View {
        VStack(spacing: 4) {
            Text(audiobook.title).font(.headline).multilineTextAlignment(.center)
                .lineLimit(2)
            Text(audiobook.author).font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func playbackControls(compact: Bool = false) -> some View {
        VStack(spacing: compact ? 6 : 10) {
            if !compact { bookDetails }
            Picker("Chapter", selection: $player.chapterIndex) {
                ForEach(Array(audiobook.chapters.enumerated()), id: \.offset) { index, chapter in
                    Text(chapter.title).tag(index)
                }
            }
            .pickerStyle(.menu)
            Slider(value: Binding(get: { player.progress }, set: { player.previewProgress($0) }), in: 0...1) { editing in
                player.setScrubbing(editing)
            }
            HStack {
                Text(player.elapsedText)
                Spacer()
                Text("Chapter \(Int((player.progress * 100).rounded()))%")
                Spacer()
                Text("–\(player.remainingText)")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack {
                Picker("Speed", selection: $player.speed) {
                    Text("0.75×").tag(Float(0.75))
                    Text("1×").tag(Float(1.0))
                    Text("1.25×").tag(Float(1.25))
                    Text("1.5×").tag(Float(1.5))
                    Text("2×").tag(Float(2.0))
                }
                .pickerStyle(.menu)

                Spacer()

                Menu {
                    Button("Off") { player.setSleepTimer(nil) }
                    Divider()
                    Button("15 minutes") { player.setSleepTimer(15 * 60) }
                    Button("30 minutes") { player.setSleepTimer(30 * 60) }
                    Button("45 minutes") { player.setSleepTimer(45 * 60) }
                    Button("60 minutes") { player.setSleepTimer(60 * 60) }
                } label: {
                    Label(player.sleepTimerLabel, systemImage: "moon.zzz")
                }
            }
            .font(.subheadline)
            HStack(spacing: 20) {
                Button { player.previousChapter() } label: { Image(systemName: "backward.end.fill") }.font(.title3)
                Button { player.skip(by: -15) } label: { Image(systemName: "gobackward.15") }.font(.title2)
                Button { player.toggle() } label: { Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill") }.font(.system(size: 64))
                Button { player.skip(by: 30) } label: { Image(systemName: "goforward.30") }.font(.title2)
                Button { player.nextChapter() } label: { Image(systemName: "forward.end.fill") }.font(.title3)
            }
            HStack {
                Button { showingBookmarkEditor = true } label: { Label("Bookmark", systemImage: "bookmark") }
                Spacer()
                if !player.bookmarks.isEmpty {
                    Menu {
                        ForEach(player.bookmarks) { bookmark in
                            Button("Chapter \(bookmark.chapterIndex + 1) · \(player.formatTime(bookmark.time))") {
                                player.jump(to: bookmark)
                            }
                        }
                    } label: { Label("Bookmarks", systemImage: "bookmarks") }
                }
            }
            .font(.subheadline)
        }
    }
}

/// Owns everything that is global to the process: which player is current,
/// the audio session, lock-screen remote commands, Now Playing, and system
/// notifications. Player models never touch these directly, so creating a
/// model (for example to show a book's page) has no side effects.
@MainActor final class AudiobookPlaybackStore: ObservableObject {
    static let shared = AudiobookPlaybackStore()
    @Published private(set) var currentPlayer: AudiobookPlayerModel?
    @Published private(set) var closeToken = UUID()
    /// The audiobook whose full player is on screen; the mini player hides only for that book.
    @Published private(set) var visibleFullPlayerID: UUID?

    private var observers: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

    private init() {
        configureRemoteCommands()
        observeSystemNotifications()
    }

    func player(for audiobook: Audiobook) -> AudiobookPlayerModel {
        if let currentPlayer, currentPlayer.audiobook.id == audiobook.id { return currentPlayer }
        return AudiobookPlayerModel(audiobook: audiobook)
    }

    func activate(_ player: AudiobookPlayerModel) {
        AudiobookStore.markPlayed(player.audiobook.id)
        guard currentPlayer !== player else { return }
        if currentPlayer?.audiobook.id != player.audiobook.id {
            currentPlayer?.stop()
        }
        currentPlayer = player
        updateNowPlayingInfo()
    }

    func isCurrent(_ player: AudiobookPlayerModel) -> Bool {
        currentPlayer === player
    }

    func setFullPlayerVisible(_ isVisible: Bool, for player: AudiobookPlayerModel) {
        if isVisible {
            visibleFullPlayerID = player.audiobook.id
        } else if visibleFullPlayerID == player.audiobook.id {
            visibleFullPlayerID = nil
        }
    }

    func close() {
        currentPlayer?.stop()
        currentPlayer = nil
        closeToken = UUID()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Called by a player right before it starts producing audio.
    func prepareToPlay(_ player: AudiobookPlayerModel) {
        activate(player)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }

    func updateNowPlayingInfo() {
        guard let player = currentPlayer, let info = player.nowPlayingInfo() else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.preferredIntervals = [30]
        center.playCommand.addTarget { [weak self] _ in
            self?.handleRemoteCommand { $0.play() } ?? .commandFailed
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.handleRemoteCommand { $0.pause() } ?? .commandFailed
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.handleRemoteCommand { $0.toggle() } ?? .commandFailed
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.handleRemoteCommand { $0.skip(by: -15) } ?? .commandFailed
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.handleRemoteCommand { $0.skip(by: 30) } ?? .commandFailed
        }
    }

    private func handleRemoteCommand(_ action: (AudiobookPlayerModel) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let currentPlayer else { return .noActionableNowPlayingItem }
        action(currentPlayer)
        return .success
    }

    private func observeSystemNotifications() {
        let center = NotificationCenter.default
        // Audio session notifications can arrive on a background thread, so
        // deliver them on the main queue before touching main-actor state.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.handleInterruption(type: type, options: options) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                if reason == .oldDeviceUnavailable { self?.currentPlayer?.pause() }
            }
        })
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.currentPlayer?.persistPosition() }
            })
        }
    }

    /// The typed interruption enums are deprecated in iOS 27, so read the raw
    /// values: type 1 is "began", 0 is "ended"; option bit 1 is "should resume".
    private func handleInterruption(type: UInt?, options: UInt) {
        guard let player = currentPlayer else { return }
        switch type {
        case 1:
            wasPlayingBeforeInterruption = player.isPlaying
            player.pause()
        case 0:
            let shouldResume = options & 1 != 0
            if wasPlayingBeforeInterruption, shouldResume {
                player.play()
            }
            wasPlayingBeforeInterruption = false
        default:
            break
        }
    }
}

struct MiniAudiobookPlayer: View {
    @ObservedObject private var playback = AudiobookPlaybackStore.shared
    @State private var showsFullPlayer = false

    var body: some View {
        Group {
            if let player = playback.currentPlayer, playback.visibleFullPlayerID != player.audiobook.id {
                MiniAudiobookPlayerContent(player: player, showsFullPlayer: $showsFullPlayer)
            }
        }
        .sheet(isPresented: $showsFullPlayer) {
            if let player = playback.currentPlayer {
                NavigationStack {
                    AudiobookPlayerView(player: player)
                }
            }
        }
        .onChange(of: playback.closeToken) { _, _ in
            showsFullPlayer = false
        }
    }
}

private struct MiniAudiobookPlayerContent: View {
    @ObservedObject var player: AudiobookPlayerModel
    @ObservedObject private var playback = AudiobookPlaybackStore.shared
    @Binding var showsFullPlayer: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button {
                showsFullPlayer = true
            } label: {
                HStack(spacing: 12) {
                    if let image = player.coverImage {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: "headphones.circle.fill").font(.title2).foregroundStyle(.indigo)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.audiobook.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("Chapter \(player.chapterIndex + 1) · \(player.currentChapterTitle)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        ProgressView(value: player.progress)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(player.isPlaying ? "Pause audiobook" : "Play audiobook")

            Button {
                showsFullPlayer = false
                playback.close()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close mini player")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }
}

private struct BookmarkEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    let save: (String) -> Void

    var body: some View {
        NavigationStack {
            Form { TextField("Note (optional)", text: $note) }
                .navigationTitle("Add Bookmark")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { save(note); dismiss() } }
                }
        }
        .presentationDetents([.medium])
    }
}

@MainActor final class AudiobookPlayerModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    let audiobook: Audiobook
    @Published var chapterIndex: Int {
        didSet {
            guard oldValue != chapterIndex else { return }
            let shouldResume = isPlaying
            // After a chapter finishes, the player has already rewound to 0;
            // saving here would overwrite the completed position.
            if !isAdvancingAfterFinish {
                savePosition(for: oldValue)
            }
            AudiobookStore.setCurrentChapter(chapterIndex, for: audiobook.id)
            loadChapter(autoplay: shouldResume)
        }
    }
    @Published var progress = 0.0
    @Published private(set) var elapsed = 0.0
    @Published private(set) var isPlaying = false {
        didSet {
            guard oldValue != isPlaying else { return }
            isPlaying ? startTicker() : stopTicker()
        }
    }
    @Published var speed: Float = 1.0 {
        didSet {
            audioPlayer?.rate = speed
            UserDefaults.standard.set(speed, forKey: speedKey)
            updateNowPlayingInfo()
        }
    }
    @Published private(set) var sleepTimerRemaining: TimeInterval?
    @Published private(set) var bookmarks: [AudiobookBookmark]
    private(set) lazy var coverImage: UIImage? = audiobook.coverData.flatMap(UIImage.init(data:))
    private var audioPlayer: AVAudioPlayer?
    private var sleepTimer: Timer?
    private var ticker: Timer?
    private var isScrubbing = false
    private var isAdvancingAfterFinish = false
    private var lastPositionSave = Date.distantPast
    private var speedKey: String { "audiobook-\(audiobook.id.uuidString)-speed" }
    var currentChapterTitle: String {
        guard audiobook.chapters.indices.contains(chapterIndex) else { return "Audiobook" }
        return audiobook.chapters[chapterIndex].title
    }

    /// Creating a model only prepares the file; it never claims the audio
    /// session, remote commands, or Now Playing.
    init(audiobook: Audiobook) {
        self.audiobook = audiobook
        self.bookmarks = AudiobookStore.bookmarks(for: audiobook.id)
        let savedChapter = AudiobookStore.currentChapter(for: audiobook.id)
        self.chapterIndex = audiobook.chapters.indices.contains(savedChapter) ? savedChapter : 0
        super.init()
        if let savedSpeed = UserDefaults.standard.object(forKey: speedKey) as? NSNumber {
            speed = savedSpeed.floatValue
        } else {
            speed = 1
        }
        loadChapter()
    }

    deinit {
        sleepTimer?.invalidate()
        ticker?.invalidate()
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let audioPlayer, !isPlaying else { return }
        AudiobookPlaybackStore.shared.prepareToPlay(self)
        isPlaying = audioPlayer.play()
        updateNowPlayingInfo()
    }

    func pause() {
        guard isPlaying else { return }
        audioPlayer?.pause()
        isPlaying = false
        savePosition()
        updateNowPlayingInfo()
    }

    func stop() {
        savePosition()
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerRemaining = nil
        audioPlayer?.stop()
        isPlaying = false
    }

    /// Saves the current position immediately, e.g. when the app leaves the foreground.
    func persistPosition() {
        savePosition()
        lastPositionSave = Date()
    }

    func previousChapter() { guard chapterIndex > 0 else { return }; chapterIndex -= 1 }
    func nextChapter() { guard chapterIndex + 1 < audiobook.chapters.count else { return }; chapterIndex += 1 }
    func skip(by seconds: TimeInterval) {
        guard let audioPlayer else { return }
        audioPlayer.currentTime = max(0, min(audioPlayer.duration, audioPlayer.currentTime + seconds))
        refresh()
        savePosition()
        updateNowPlayingInfo()
    }
    func seek(toProgress value: Double) {
        guard let audioPlayer else { return }
        audioPlayer.currentTime = value * audioPlayer.duration
        refresh()
        savePosition()
        updateNowPlayingInfo()
    }
    func previewProgress(_ value: Double) {
        progress = value
        elapsed = value * (audioPlayer?.duration ?? 0)
    }
    func setScrubbing(_ editing: Bool) {
        isScrubbing = editing
        if !editing { seek(toProgress: progress) }
    }
    func refresh() {
        if let end = sleepTimer?.fireDate {
            sleepTimerRemaining = max(0, end.timeIntervalSinceNow)
        }
        guard let audioPlayer, !isScrubbing else { return }
        elapsed = audioPlayer.currentTime
        progress = audioPlayer.duration > 0 ? audioPlayer.currentTime / audioPlayer.duration : 0
        if isPlaying, Date().timeIntervalSince(lastPositionSave) >= 5 {
            persistPosition()
        }
    }
    var elapsedText: String { format(elapsed) }
    var remainingText: String { format(max(0, (audioPlayer?.duration ?? 0) - elapsed)) }
    var sleepTimerLabel: String {
        guard let remaining = sleepTimerRemaining else { return "Sleep Timer" }
        return "Sleep \(max(1, Int(ceil(remaining / 60))))m"
    }
    func formatTime(_ seconds: TimeInterval) -> String { format(seconds) }
    func addBookmark(note: String) {
        bookmarks.append(AudiobookBookmark(id: UUID(), chapterIndex: chapterIndex, time: elapsed, note: note, createdAt: Date()))
        AudiobookStore.saveBookmarks(bookmarks, for: audiobook.id)
    }
    func jump(to bookmark: AudiobookBookmark) {
        guard audiobook.chapters.indices.contains(bookmark.chapterIndex) else { return }
        chapterIndex = bookmark.chapterIndex
        audioPlayer?.currentTime = min(bookmark.time, audioPlayer?.duration ?? bookmark.time)
        refresh()
        savePosition()
        updateNowPlayingInfo()
    }
    func setSleepTimer(_ duration: TimeInterval?) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerRemaining = nil
        guard let duration else { return }
        sleepTimer = Timer.scheduledTimer(timeInterval: duration, target: self, selector: #selector(sleepTimerFired), userInfo: nil, repeats: false)
        sleepTimerRemaining = duration
    }
    @objc private func sleepTimerFired() {
        sleepTimer = nil
        sleepTimerRemaining = nil
        pause()
    }

    func nowPlayingInfo() -> [String: Any]? {
        guard audiobook.chapters.indices.contains(chapterIndex), let audioPlayer else { return nil }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: audiobook.chapters[chapterIndex].title,
            MPMediaItemPropertyAlbumTitle: audiobook.title,
            MPMediaItemPropertyArtist: audiobook.author,
            MPMediaItemPropertyPlaybackDuration: audioPlayer.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audioPlayer.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0
        ]
        if let image = coverImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        return info
    }

    /// Now Playing belongs to the current player only.
    private func updateNowPlayingInfo() {
        let playback = AudiobookPlaybackStore.shared
        guard playback.isCurrent(self) else { return }
        playback.updateNowPlayingInfo()
    }

    /// Drives the UI, sleep-timer label, and periodic position saves while
    /// audio plays, whether or not the full player is on screen.
    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func loadChapter(autoplay: Bool = false) {
        guard audiobook.chapters.indices.contains(chapterIndex) else { return }
        let url = AudiobookStore.audioDirectory.appending(path: audiobook.chapters[chapterIndex].fileName)
        audioPlayer?.delegate = nil
        audioPlayer = try? AVAudioPlayer(contentsOf: url)
        audioPlayer?.delegate = self
        audioPlayer?.enableRate = true
        audioPlayer?.rate = speed
        audioPlayer?.prepareToPlay()
        let duration = audioPlayer?.duration ?? 0
        var saved = UserDefaults.standard.double(forKey: key(for: chapterIndex))
        // A chapter that was listened to the end starts over instead of
        // finishing immediately and skipping ahead.
        if duration > 0, saved >= duration - min(0.5, duration * 0.05) { saved = 0 }
        audioPlayer?.currentTime = min(saved, duration)
        elapsed = audioPlayer?.currentTime ?? 0
        progress = duration > 0 ? elapsed / duration : 0
        isPlaying = autoplay && (audioPlayer?.play() ?? false)
        updateNowPlayingInfo()
    }
    private func savePosition(for chapter: Int? = nil, time: TimeInterval? = nil) {
        let index = chapter ?? chapterIndex
        guard audiobook.chapters.indices.contains(index) else { return }
        UserDefaults.standard.set(time ?? audioPlayer?.currentTime ?? 0, forKey: key(for: index))
    }
    private func key(for chapter: Int) -> String { AudiobookStore.positionKey(for: audiobook.id, chapter: chapter) }
    private func format(_ seconds: TimeInterval) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        savePosition(for: chapterIndex, time: player.duration)
        if chapterIndex + 1 < audiobook.chapters.count {
            isAdvancingAfterFinish = true
            chapterIndex += 1
            isAdvancingAfterFinish = false
        } else {
            isPlaying = false
            refresh()
        }
        updateNowPlayingInfo()
    }
}
