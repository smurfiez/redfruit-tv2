// SPDX-License-Identifier: GPL-3.0-only
// Native iOS playback: AVPlayer, AVPlayerLayer platform view, Picture-in-Picture,
// Control Center / Lock Screen transport commands and the Now Playing card.
//
// Channel contract (mirrored by `lib/core/player/av_player_controller.dart`):
//   method  com.redfruit.tv2/av_player
//   events  com.redfruit.tv2/av_player/events
//   probe   com.redfruit.tv2/codec_probe
//   view    com.redfruit.tv2/av_player_view
//
// The Rust engine is not imported here: FRB resolves its symbols from the host
// process (`DynamicLibrary.process`), and the static archive is force-loaded by
// the Runner target's OTHER_LDFLAGS.

import AVFoundation
import AVKit
import Flutter
import MediaPlayer
import VideoToolbox

/// `UIView` whose backing layer is the `AVPlayerLayer` handed to Flutter.
final class AVPlayerLayerContainerView: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }

  var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

  weak var plugin: AVPlayerPlugin?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard let plugin = plugin else { return }
    if window != nil {
      plugin.attach(view: self)
    } else {
      plugin.detach(view: self)
    }
  }
}

/// Wraps the layer-backed container in the Flutter platform view contract.
final class AVPlayerPlatformView: NSObject, FlutterPlatformView {
  private let container: AVPlayerLayerContainerView

  init(container: AVPlayerLayerContainerView) {
    self.container = container
    super.init()
  }

  func view() -> UIView { container }
}

/// Creates the platform view that Flutter embeds as the video surface.
final class AVPlayerViewFactory: NSObject, FlutterPlatformViewFactory {
  private weak var plugin: AVPlayerPlugin?

  init(plugin: AVPlayerPlugin) {
    self.plugin = plugin
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    let view = AVPlayerLayerContainerView(frame: frame)
    view.backgroundColor = .black
    view.playerLayer.backgroundColor = UIColor.black.cgColor
    view.playerLayer.videoGravity = .resizeAspect
    view.plugin = plugin
    return AVPlayerPlatformView(container: view)
  }
}

final class AVPlayerPlugin: NSObject, FlutterPlugin, FlutterStreamHandler,
  AVPictureInPictureControllerDelegate
{
  static let playerChannelName = "com.redfruit.tv2/av_player"
  static let eventsChannelName = "com.redfruit.tv2/av_player/events"
  static let codecProbeChannelName = "com.redfruit.tv2/codec_probe"
  static let viewType = "com.redfruit.tv2/av_player_view"

  /// Registered instances live for the whole process; the registrar only keeps
  /// the method-call delegates it was handed, so hold one strong reference.
  private static var shared: AVPlayerPlugin?

  private let player = AVPlayer()
  private var eventSink: FlutterEventSink?

  private weak var activeView: AVPlayerLayerContainerView?
  private var pipController: AVPictureInPictureController?

  private var itemObservations: [NSKeyValueObservation] = []
  private var playerObservation: NSKeyValueObservation?
  private var timeObserver: Any?

  private var currentSpeed: Float = 1.0
  private var rotationDegrees = 0
  private var aspectMode = "fit"
  private var autoPipEnabled = false
  private var completed = false

  private var lastArtworkUrl: String?
  private var artworkImage: UIImage?
  private var remoteCommandsConfigured = false
  private var notificationsRegistered = false

  private let decoderName: String =
    VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    ? "VideoToolbox.HEVC"
    : "VideoToolbox.H264"

  // ---------------------------------------------------------------------------
  // Registration
  // ---------------------------------------------------------------------------

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = AVPlayerPlugin()
    shared = instance

    let methods = FlutterMethodChannel(
      name: playerChannelName,
      binaryMessenger: registrar.messenger()
    )
    methods.setMethodCallHandler { call, result in
      instance.handleCall(call, result: result)
    }

    let events = FlutterEventChannel(
      name: eventsChannelName,
      binaryMessenger: registrar.messenger()
    )
    events.setStreamHandler(instance)

    let probe = FlutterMethodChannel(
      name: codecProbeChannelName,
      binaryMessenger: registrar.messenger()
    )
    probe.setMethodCallHandler { call, result in
      guard call.method == "probe" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(instance.codecProbe())
    }

    registrar.register(
      AVPlayerViewFactory(plugin: instance),
      withId: viewType
    )

    instance.configurePlayer()
    instance.observePlayer()
    instance.installTimeObserver()
    instance.registerNotifications()
  }

  /// Registered once and re-registered after [release]; the singleton outlives
  /// every playback session, so a released instance must be able to come back.
  private func registerNotifications() {
    guard !notificationsRegistered else { return }
    notificationsRegistered = true
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleItemPlayedToEnd(_:)),
      name: .AVPlayerItemDidPlayToEndTime,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleItemFailedToPlayToEnd(_:)),
      name: .AVPlayerItemFailedToPlayToEndTime,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAudioInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: nil
    )
  }

  private func configurePlayer() {
    player.automaticallyWaitsToMinimizeStalling = true
    player.preventsDisplaySleepDuringVideoPlayback = true
    player.actionAtItemEnd = .pause
  }

  // ---------------------------------------------------------------------------
  // Channels
  // ---------------------------------------------------------------------------

  private func handleCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "open":
      handleOpen(args, result: result)
    case "play":
      activateAudioSession()
      // A finished item must restart from the top, exactly like ExoPlayer.
      if completed {
        completed = false
        player.seek(to: .zero)
      }
      player.playImmediately(atRate: currentSpeed)
      emitSnapshot()
      result(nil)
    case "pause":
      player.pause()
      emitSnapshot()
      deactivateAudioSessionIfIdle()
      result(nil)
    case "seek":
      let positionMs = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
      completed = false
      player.seek(
        to: CMTime(value: positionMs, timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
      emitSnapshot()
      result(nil)
    case "setSpeed":
      let speed = (args["speed"] as? NSNumber)?.floatValue ?? 1.0
      currentSpeed = speed > 0 ? speed : 1.0
      // Never auto-start playback: only retime a player already running.
      if player.timeControlStatus == .playing {
        player.rate = currentSpeed
      }
      emitSnapshot()
      result(nil)
    case "setMuted":
      player.isMuted = (args["muted"] as? Bool) ?? false
      result(nil)
    case "setRotation":
      rotationDegrees = ((args["degrees"] as? NSNumber)?.intValue ?? 0) % 360
      if rotationDegrees < 0 { rotationDegrees += 360 }
      applyRotation()
      result(nil)
    case "setAspect":
      aspectMode = (args["aspect"] as? String) ?? "fit"
      applyAspect()
      result(nil)
    case "setAutoPip":
      autoPipEnabled = (args["enabled"] as? Bool) ?? false
      if #available(iOS 14.2, *) {
        pipController?.canStartPictureInPictureAutomaticallyFromInline = autoPipEnabled
      }
      result(nil)
    case "enterPip":
      result(startPictureInPicture())
    case "updateNowPlaying":
      updateNowPlaying(args)
      result(nil)
    case "clearNowPlaying":
      clearNowPlaying()
      result(nil)
    case "release":
      release()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleOpen(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let raw = args["url"] as? String, let url = URL(string: raw) else {
      result(
        FlutterError(
          code: "invalid_url",
          message: "a local stream url is required",
          details: nil
        )
      )
      return
    }
    // Defense in depth: the engine only ever serves loopback proxy URLs. A
    // non-local URL must never reach AVFoundation (no upstream CDN access).
    let host = url.host ?? ""
    guard host == "127.0.0.1" || host == "localhost" else {
      result(
        FlutterError(
          code: "non_local_url",
          message: "only loopback stream urls are accepted",
          details: nil
        )
      )
      return
    }

    activateAudioSession()
    // `release()` tears these down; a later open must rebuild them.
    observePlayer()
    installTimeObserver()
    registerNotifications()

    let startAtMs = (args["startAtMs"] as? NSNumber)?.int64Value ?? 0
    let autoPlay = (args["autoPlay"] as? Bool) ?? true
    rotationDegrees = ((args["rotation"] as? NSNumber)?.intValue ?? rotationDegrees) % 360
    if rotationDegrees < 0 { rotationDegrees += 360 }
    aspectMode = (args["aspect"] as? String) ?? aspectMode
    if let muted = args["muted"] as? Bool { player.isMuted = muted }

    completed = false

    let asset: AVURLAsset
    if #available(iOS 17.0, *) {
      // The engine serves `video/mp4`; hinting the MIME type skips a probe on
      // plain-HTTP loopback responses that omit a content type.
      asset = AVURLAsset(
        url: url,
        options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"]
      )
    } else {
      asset = AVURLAsset(url: url)
    }
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 5.0

    detachItemObservers()
    player.replaceCurrentItem(with: item)
    observe(item: item)

    applyAspect()
    applyRotation()

    if startAtMs > 0 {
      player.seek(
        to: CMTime(value: startAtMs, timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    if autoPlay {
      player.playImmediately(atRate: currentSpeed)
    } else {
      player.pause()
    }
    emitSnapshot()
    result(nil)
  }

  // ---------------------------------------------------------------------------
  // Snapshot events
  // ---------------------------------------------------------------------------

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    emitSnapshot()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func emitSnapshot() {
    guard eventSink != nil else { return }
    // KVO callbacks are not guaranteed to run on the platform thread, and
    // Flutter platform-message sends must. Build the payload on main too.
    if Thread.isMainThread {
      eventSink?(snapshotPayload())
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self, let sink = self.eventSink else { return }
        sink(self.snapshotPayload())
      }
    }
  }

  private func snapshotPayload() -> [String: Any] {
    let item = player.currentItem

    var state = "loading"
    if let item = item, item.status == .failed {
      state = "error"
    } else if completed {
      state = "completed"
    } else if item?.status == .unknown || item == nil {
      state = "loading"
    } else if player.timeControlStatus == .playing {
      state = "playing"
    } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
      state = "buffering"
    } else if item?.status == .readyToPlay {
      state = (item?.isPlaybackBufferEmpty ?? false) ? "buffering" : "paused"
    }

    var durationMs = 0
    if let duration = item?.duration, duration.isNumeric {
      durationMs = milliseconds(duration)
    }

    var bufferedMs = 0
    if let range = item?.loadedTimeRanges.last?.timeRangeValue {
      bufferedMs = milliseconds(CMTimeAdd(range.start, range.duration))
    }

    var width = 0
    var height = 0
    if let size = item?.presentationSize,
      size.width.isFinite,
      size.height.isFinite,
      size.width > 0,
      size.height > 0
    {
      width = Int(size.width.rounded())
      height = Int(size.height.rounded())
    }

    var payload: [String: Any] = [
      "type": "snapshot",
      "state": state,
      "positionMs": milliseconds(player.currentTime()),
      "durationMs": durationMs,
      "bufferedMs": bufferedMs,
      "width": width,
      "height": height,
      "droppedFrames": 0,
      "decoder": decoderName,
    ]
    if let error = item?.error {
      payload["message"] = error.localizedDescription
    }
    return payload
  }

  private func milliseconds(_ time: CMTime) -> Int {
    let seconds = CMTimeGetSeconds(time)
    guard seconds.isFinite, seconds > 0 else { return 0 }
    return Int((seconds * 1000).rounded())
  }

  // ---------------------------------------------------------------------------
  // Observation
  // ---------------------------------------------------------------------------

  private func observePlayer() {
    guard playerObservation == nil else { return }
    playerObservation = player.observe(\.timeControlStatus, options: [.new]) {
      [weak self] _, _ in
      self?.emitSnapshot()
    }
  }

  private func observe(item: AVPlayerItem) {
    detachItemObservers()
    itemObservations = [
      item.observe(\.status, options: [.new, .initial]) { [weak self] _, _ in
        self?.emitSnapshot()
      },
      item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] _, _ in
        self?.emitSnapshot()
      },
      item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] _, _ in
        self?.emitSnapshot()
      },
      item.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
        self?.emitSnapshot()
      },
    ]
  }

  private func detachItemObservers() {
    for observation in itemObservations { observation.invalidate() }
    itemObservations.removeAll()
  }

  private func installTimeObserver() {
    guard timeObserver == nil else { return }
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 250, timescale: 1000),
      queue: .main
    ) { [weak self] _ in
      self?.emitSnapshot()
    }
  }

  @objc private func handleItemPlayedToEnd(_ notification: Notification) {
    guard let item = notification.object as? AVPlayerItem,
      item === player.currentItem
    else { return }
    completed = true
    emitSnapshot()
  }

  @objc private func handleItemFailedToPlayToEnd(_ notification: Notification) {
    guard let item = notification.object as? AVPlayerItem,
      item === player.currentItem
    else { return }
    emitSnapshot()
  }

  @objc private func handleAudioInterruption(_ notification: Notification) {
    guard
      let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }

    switch type {
    case .began:
      player.pause()
    case .ended:
      let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
        player.playImmediately(atRate: currentSpeed)
      }
    @unknown default:
      break
    }
    emitSnapshot()
  }

  // ---------------------------------------------------------------------------
  // Surface attachment
  // ---------------------------------------------------------------------------

  func attach(view: AVPlayerLayerContainerView) {
    if let previous = activeView, previous !== view {
      previous.playerLayer.player = nil
    }
    activeView = view
    view.playerLayer.player = player
    applyAspect()
    applyRotation()
    rebuildPictureInPicture(for: view)
  }

  func detach(view: AVPlayerLayerContainerView) {
    // A late dispose from an outgoing route must never steal the layer from the
    // surface that is already mounted.
    guard activeView === view else { return }
    view.playerLayer.player = nil
    activeView = nil
  }

  private func applyAspect() {
    let gravity: AVLayerVideoGravity
    switch aspectMode {
    case "zoom": gravity = .resizeAspectFill
    case "fill": gravity = .resize
    default: gravity = .resizeAspect
    }
    activeView?.playerLayer.videoGravity = gravity
  }

  private func applyRotation() {
    guard let view = activeView else { return }
    let angle = CGFloat(rotationDegrees) * .pi / 180
    view.transform = .identity
    // Flutter owns the platform view's frame. For 90/270 the view is shown
    // sideways, so swap its bounds to the parent's height/width and centre it;
    // otherwise a `fill`/`zoom` layer overflows the portrait rect and clips.
    if let parent = view.superview {
      let parentBounds = parent.bounds
      let quarterTurn = rotationDegrees == 90 || rotationDegrees == 270
      let size = quarterTurn
        ? CGSize(width: parentBounds.height, height: parentBounds.width)
        : parentBounds.size
      view.bounds = CGRect(origin: .zero, size: size)
      view.center = CGPoint(x: parentBounds.midX, y: parentBounds.midY)
    }
    view.transform = CGAffineTransform(rotationAngle: angle)
  }

  private func rebuildPictureInPicture(for view: AVPlayerLayerContainerView) {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      pipController = nil
      return
    }
    // Rebuilding while PiP is on screen would tear down the active session.
    if let existing = pipController, existing.isPictureInPictureActive {
      return
    }
    pipController?.delegate = nil
    let controller = AVPictureInPictureController(playerLayer: view.playerLayer)
    controller?.delegate = self
    if #available(iOS 14.2, *) {
      controller?.canStartPictureInPictureAutomaticallyFromInline = autoPipEnabled
    }
    pipController = controller
  }

  private func startPictureInPicture() -> Bool {
    guard AVPictureInPictureController.isPictureInPictureSupported(),
      let controller = pipController,
      controller.isPictureInPicturePossible
    else { return false }
    controller.startPictureInPicture()
    return true
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    eventSink?(["type": "pipState", "active": true])
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    eventSink?(["type": "pipState", "active": false])
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:
      @escaping (Bool) -> Void
  ) {
    // The Flutter route is already mounted behind PiP, so restoring is a no-op
    // that must still acknowledge immediately on the main queue.
    DispatchQueue.main.async { completionHandler(true) }
  }

  // ---------------------------------------------------------------------------
  // Now Playing / remote commands
  // ---------------------------------------------------------------------------

  private func updateNowPlaying(_ args: [String: Any]) {
    configureRemoteCommands()

    let title = (args["title"] as? String) ?? ""
    let subtitle = (args["subtitle"] as? String) ?? ""
    let durationMs = (args["durationMs"] as? NSNumber)?.doubleValue ?? 0
    let positionMs = (args["positionMs"] as? NSNumber)?.doubleValue ?? 0
    let rate = (args["rate"] as? NSNumber)?.doubleValue ?? 1.0
    let playing = (args["playing"] as? Bool) ?? false
    let hasNext = (args["hasNext"] as? Bool) ?? false
    let hasPrev = (args["hasPrev"] as? Bool) ?? false

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: subtitle,
      MPMediaItemPropertyPlaybackDuration: durationMs / 1000.0,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: positionMs / 1000.0,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0.0,
    ]
    if let image = artworkImage {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) {
        _ in image
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info

    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = true
    center.pauseCommand.isEnabled = true
    center.togglePlayPauseCommand.isEnabled = true
    center.nextTrackCommand.isEnabled = hasNext
    center.previousTrackCommand.isEnabled = hasPrev

    if let artworkUrl = args["artworkLocalUrl"] as? String,
      artworkUrl != lastArtworkUrl
    {
      lastArtworkUrl = artworkUrl
      fetchArtwork(from: artworkUrl)
    }
  }

  private func clearNowPlaying() {
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    let center = MPRemoteCommandCenter.shared()
    center.nextTrackCommand.isEnabled = false
    center.previousTrackCommand.isEnabled = false
    lastArtworkUrl = nil
    artworkImage = nil
  }

  private func configureRemoteCommands() {
    guard !remoteCommandsConfigured else { return }
    remoteCommandsConfigured = true

    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in
      self?.sendRemoteCommand("play")
      return .success
    }
    center.pauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteCommand("pause")
      return .success
    }
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteCommand("togglePlayPause")
      return .success
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteCommand("nextEpisode")
      return .success
    }
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteCommand("previousEpisode")
      return .success
    }
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let seek = event as? MPChangePlaybackPositionCommandEvent,
        let self = self
      else { return .commandFailed }
      let positionMs = Int64((seek.positionTime * 1000).rounded())
      self.completed = false
      self.player.seek(
        to: CMTime(value: positionMs, timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
      self.emitSnapshot()
      return .success
    }
  }

  private func sendRemoteCommand(_ command: String) {
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(["type": "remoteCommand", "command": command])
    }
  }

  /// Artwork is only ever fetched from the engine's loopback image proxy; the
  /// upstream CDN URL never reaches Swift.
  private func fetchArtwork(from rawUrl: String) {
    guard let url = URL(string: rawUrl),
      let host = url.host,
      host == "127.0.0.1" || host == "localhost"
    else { return }

    URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
      guard let self = self, let data = data, let image = UIImage(data: data) else {
        return
      }
      DispatchQueue.main.async {
        guard self.lastArtworkUrl == rawUrl else { return }
        self.artworkImage = image
        if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
          info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(
            boundsSize: image.size
          ) { _ in image }
          MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
      }
    }.resume()
  }

  // ---------------------------------------------------------------------------
  // Audio session & teardown
  // ---------------------------------------------------------------------------

  private func activateAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .moviePlayback)
      try session.setActive(true)
    } catch {
      // Playback still works with the default category; the lock screen simply
      // will not keep audio alive. Never fail the open because of it.
    }
  }

  private func deactivateAudioSession() {
    do {
      try AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    } catch {
      // Nothing was holding focus; ignore.
    }
  }

  /// Release audio focus when nothing is playing (pause / leaving the player),
  /// but never while Picture in Picture still owns an active session.
  private func deactivateAudioSessionIfIdle() {
    if player.timeControlStatus == .playing { return }
    if let controller = pipController, controller.isPictureInPictureActive {
      return
    }
    deactivateAudioSession()
  }

  private func release() {
    completed = false
    player.pause()
    detachItemObservers()
    playerObservation?.invalidate()
    playerObservation = nil
    if let observer = timeObserver {
      player.removeTimeObserver(observer)
      timeObserver = nil
    }
    NotificationCenter.default.removeObserver(self)
    notificationsRegistered = false
    if let controller = pipController, controller.isPictureInPictureActive {
      controller.stopPictureInPicture()
    }
    pipController?.delegate = nil
    pipController = nil
    clearNowPlaying()
    player.replaceCurrentItem(with: nil)
    deactivateAudioSession()
    emitSnapshot()
  }

  private func codecProbe() -> [String: Any] {
    let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    return [
      "supportsHevc": hevc,
      "supportsAvc": true,
      "maxHeight": 1080,
      "decoders": hevc
        ? ["VideoToolbox.HEVC (video/hevc)", "VideoToolbox.H264 (video/avc)"]
        : ["VideoToolbox.H264 (video/avc)"],
      "apiLevel": ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
      "abi": "arm64",
      "abis": ["arm64"],
      "playerBackend": "avplayer",
    ]
  }
}
