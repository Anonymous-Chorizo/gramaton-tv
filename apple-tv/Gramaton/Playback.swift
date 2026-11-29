import AVKit
import SwiftUI

@MainActor final class PlaybackSession: ObservableObject, Identifiable {
  let id = UUID()
  let player = AVPlayer()
  let title: String
  let key: String
  let lookup: CaptionLookup
  private let sources: [URL]
  private var index = 0
  private var position: Double
  private var ended = false
  private var timeObserver: Any?
  private var pauseObserver: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?
  private var monitor: Task<Void, Never>?
  @Published var failure: String?
  init(sources: [URL], title: String, key: String, lookup: CaptionLookup) {
    self.sources = sources.sorted {
      ($0.lastPathComponent.match(#"(\d{3,4})p"#).flatMap(Int.init) ?? 0)
        > ($1.lastPathComponent.match(#"(\d{3,4})p"#).flatMap(Int.init) ?? 0)
    }
    self.title = title
    self.key = key
    self.lookup = lookup
    position = UserDefaults.standard.double(forKey: key)
  }
  func start() {
    guard monitor == nil, !sources.isEmpty else { return }
    load()
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.checkpoint() }
    }
    pauseObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
      if player.timeControlStatus == .paused { Task { @MainActor in self?.checkpoint() } }
    }
    monitor = Task { [weak self] in
      var waiting = 0
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? waiting + 1 : 0
        guard player.currentItem?.status == .failed || waiting >= 12 else { continue }
        checkpoint()
        guard index + 1 < sources.count else {
          failure = "Playback stopped. Open the title again for fresh stream links."
          player.pause()
          return
        }
        index += 1
        waiting = 0
        load()
      }
    }
  }
  private func load() {
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    let item = AVPlayerItem(url: sources[index])
    let metadata = AVMutableMetadataItem()
    metadata.identifier = .commonIdentifierTitle
    metadata.value = title as NSString
    metadata.extendedLanguageTag = "und"
    item.externalMetadata = [metadata]
    player.replaceCurrentItem(with: item)
    if position > 0 { player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.ended = true
        UserDefaults.standard.removeObject(forKey: self.key)
      }
    }
    player.play()
  }
  func checkpoint() {
    let time = player.currentTime().seconds
    if ended, player.rate > 0, time < (player.currentItem?.duration.seconds ?? 0) - 2 {
      ended = false
    }
    guard !ended, time.isFinite, time > 0, player.currentItem?.status == .readyToPlay else {
      return
    }
    position = time
    UserDefaults.standard.set(time, forKey: key)
  }
  func stop() {
    monitor?.cancel()
    monitor = nil
    pauseObserver = nil
    checkpoint()
    player.pause()
    if let timeObserver {
      player.removeTimeObserver(timeObserver)
      self.timeObserver = nil
    }
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player.replaceCurrentItem(with: nil)
  }
}

struct PlayerScreen: View {
  @ObservedObject var session: PlaybackSession
  @Environment(\.scenePhase) private var scene
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NativePlayer(session: session).ignoresSafeArea()
      .onAppear { session.start() }.onDisappear { session.stop() }
      .onChange(of: scene) { _, new in
        if new == .background {
          session.checkpoint()
          dismiss()
        }
      }
      .alert(
        "Playback unavailable",
        isPresented: .init(
          get: { session.failure != nil }, set: { if !$0 { session.failure = nil } })
      ) {
        Button("Back to title") { dismiss() }
      } message: {
        Text(session.failure ?? "")
      }
  }
}
struct NativePlayer: UIViewControllerRepresentable {
  let session: PlaybackSession
  func makeCoordinator() -> Coordinator { Coordinator(session: session) }
  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = AVPlayerViewController()
    controller.player = session.player
    context.coordinator.attach(controller)
    return controller
  }
  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
  static func dismantleUIViewController(
    _ controller: AVPlayerViewController, coordinator: Coordinator
  ) { coordinator.stop() }

  @MainActor final class Coordinator {
    let session: PlaybackSession
    weak var controller: AVPlayerViewController?
    private var task: Task<Void, Never>?
    private var observer: Any?
    private var cues: [CaptionCue] = []
    private var enabled = false
    private let label = UILabel()
    init(session: PlaybackSession) { self.session = session }
    func attach(_ controller: AVPlayerViewController) {
      self.controller = controller
      if let overlay = controller.contentOverlayView {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 3
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.isHidden = true
        overlay.addSubview(label)
        NSLayoutConstraint.activate([
          label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
          label.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.85),
          label.bottomAnchor.constraint(
            equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -90),
        ])
      }
      menu()
      observer = session.player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main
      ) { [weak self] time in
        Task { @MainActor in self?.showCue(time.seconds) }
      }
    }
    func stop() {
      task?.cancel()
      if let observer {
        session.player.removeTimeObserver(observer)
        self.observer = nil
      }
    }
    private func showCue(_ time: Double) {
      guard enabled else {
        label.isHidden = true
        return
      }
      var low = 0
      var high = cues.count
      while low < high {
        let mid = (low + high) / 2
        if cues[mid].start <= time { low = mid + 1 } else { high = mid }
      }
      let cue = low > 0 ? cues[low - 1] : nil
      label.text = cue.flatMap { time < $0.end ? $0.text : nil }
      label.isHidden = label.text == nil
    }
    private func menu() {
      let title =
        task != nil
        ? "Finding subtitles…" : cues.isEmpty ? "Find English subtitles" : "English subtitles"
      let action = UIAction(
        title: title, image: UIImage(systemName: "captions.bubble"),
        attributes: task == nil ? [] : .disabled, state: enabled ? .on : .off
      ) { [weak self] _ in self?.toggle() }
      let restart = UIAction(title: "Restart", image: UIImage(systemName: "backward.end")) {
        [weak self] _ in
        self?.session.player.seek(to: .zero)
        self?.session.player.play()
      }
      let info = UIAction(title: "Playback info", image: UIImage(systemName: "info.circle")) {
        [weak self] _ in
        guard let self else { return }
        let player = self.session.player
        let size = player.currentItem?.presentationSize ?? .zero
        var lines = [self.session.title]
        if size.width > 0 { lines.append("\(Int(size.width)) × \(Int(size.height))") }
        if let duration = player.currentItem?.duration.seconds, duration.isFinite {
          let end = Date().addingTimeInterval(
            max(0, duration - player.currentTime().seconds) / Double(max(1, player.rate)))
          lines.append("Ends at " + end.formatted(date: .omitted, time: .shortened))
        }
        let alert = UIAlertController(
          title: "Playback info", message: lines.joined(separator: "\\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        self.controller?.present(alert, animated: true)
      }
      controller?.transportBarCustomMenuItems = [action, restart, info]
    }
    private func toggle() {
      if !cues.isEmpty {
        enabled.toggle()
        menu()
        showCue(session.player.currentTime().seconds)
        return
      }
      let duration = session.player.currentItem?.duration.seconds ?? .nan
      task = Task {
        do {
          let result = try await session.lookup.find(duration: duration)
          try Task.checkCancellation()
          cues = result
          enabled = true
        } catch {
          if !Task.isCancelled {
            let alert = UIAlertController(
              title: "Subtitles", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            controller?.present(alert, animated: true)
          }
        }
        task = nil
        menu()
      }
      menu()
    }
  }
}
