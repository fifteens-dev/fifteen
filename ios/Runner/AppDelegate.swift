import Flutter
import UIKit
import MusicKit
import MediaPlayer
import StoreKit
import ObjectiveC.runtime

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let musicKitChannel = "com.fifteen.musickit"
  private let fontsChannel = "com.fifteen.fonts"
  private let instagramChannel = "com.fifteen.instagram"
  private let deepLinkChannel = "com.fifteen.deeplink"
  private let musicMemoryChannel = "com.fifteen.musicmemory"
  private var nativeMenuChannel: AnyObject?
  private var reactionPickerChannel: AnyObject?
  private var liveActivityChannel: LiveActivityChannel?
  private var deepLinkFlutterChannel: FlutterMethodChannel?
  // コールドスタート時に Flutter が準備できる前に届いた postId を保持
  private var _pendingDeepLinkPostId: String? = nil
  // 同上。招待カードの QR から起動されたときの相手の uid
  private var _pendingDeepLinkUserId: String? = nil
  // 同上。ロック画面の Live Activity から起動されたときのアクション（"compose"）
  private var _pendingDeepLinkAction: String? = nil
  /// グループの招待リンク（fifteenapp://group/{code}）のコード。
  private var _pendingDeepLinkGroupCode: String? = nil

  // MARK: - FlutterTextInputView swizzle: ペーストを常に許可

  /// FlutterTextInputView の canPerformAction:withSender: を差し替えて
  /// paste: セレクタを常に true にする。
  /// UIEditMenuInteraction (SystemContextMenu) はこの値を参照してペーストを表示する。
  private var _originalCanPerformIMP: IMP?

  private func swizzleFlutterPasteAction() {
    guard let targetClass = NSClassFromString("FlutterTextInputView") else { return }
    let sel = NSSelectorFromString("canPerformAction:withSender:")
    guard let method = class_getInstanceMethod(targetClass, sel) else { return }

    _originalCanPerformIMP = method_getImplementation(method)
    let origIMP = _originalCanPerformIMP  // ブロックにキャプチャするためローカルに保持

    // ブロックの引数: (receiver, action, sender)
    // imp_implementationWithBlock では _cmd は渡されない
    let newBlock: @convention(block) (AnyObject, Selector, AnyObject?) -> Bool =
      { (receiver, action, sender) in
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
          return true
        }
        guard let orig = origIMP else { return false }
        // 元の IMP を C 呼び出し規約で呼び出す（self, _cmd, action, sender の順）
        typealias Fn = @convention(c) (AnyObject, Selector, Selector, AnyObject?) -> Bool
        return unsafeBitCast(orig, to: Fn.self)(receiver, sel, action, sender)
      }

    method_setImplementation(method, imp_implementationWithBlock(newBlock))
  }

  /// UIKit のシステム UI（テキスト編集メニュー等）を端末言語に関わらず
  /// 日本語で表示するため、アプリ言語を起動前に強制設定する。
  override init() {
    UserDefaults.standard.set(["ja"], forKey: "AppleLanguages")
    super.init()
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // FlutterTextInputView の paste を常に許可（SystemContextMenu でペーストを常時表示）
    swizzleFlutterPasteAction()

    // PlatformView はここで登録する。
    //
    // チャンネルと違ってシーン接続を待てない。Flutter 側が UiKitView を
    // 組み立てるのはシーン接続より早く、間に合わないと
    // 「unregistered_view_type」で描画に失敗する（UIScene 移行で実際に踏んだ）。
    // registrar は FlutterViewController ではなく FlutterPluginRegistry から
    // 取るので、window がまだ無くても登録できる。
    registerPlatformViews()

    // メソッドチャンネルの登録は SceneDelegate 側で行う。
    // こちらは window（＝FlutterViewController）の binaryMessenger が要るため。

    // FCM: Request notification permissions
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self
      let authOptions: UNAuthorizationOptions = [.alert, .badge, .sound]
      UNUserNotificationCenter.current().requestAuthorization(
        options: authOptions,
        completionHandler: { _, _ in }
      )
    } else {
      let settings: UIUserNotificationSettings =
        UIUserNotificationSettings(types: [.alert, .badge, .sound], categories: nil)
      application.registerUserNotificationSettings(settings)
    }

    // FCM: Register for remote notifications
    application.registerForRemoteNotifications()

    // ホーム画面ウィジェット用。友達に「今 Apple Music で聴いている曲」を
    // 見せるため、アプリを開いていない間も再生状態を共有する。
    // 実際にいつ呼ばれるかは OS の裁量（最短 15 分、実際はもっと空く）。
    application.setMinimumBackgroundFetchInterval(
      UIApplication.backgroundFetchIntervalMinimum)

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // MARK: - PlatformView の登録

  /// UiKitView として使うネイティブビューを登録する。
  /// 起動直後に呼ぶこと（理由は呼び出し側のコメント参照）。
  private func registerPlatformViews() {
    // 上部連続ぼかし（UIVisualEffectView + グラデマスク）
    if let registrar = self.registrar(forPlugin: "VariableBlurPlugin") {
      registrar.register(
        VariableBlurFactory(messenger: registrar.messenger()),
        withId: "com.fifteen/variable_blur"
      )
    }

    // Liquid Glass（ボタンやカードの背景）
    if let registrar = self.registrar(forPlugin: "LiquidGlassPlugin") {
      registrar.register(LiquidGlassFactory(), withId: "com.fifteen/liquid_glass")
    }

    // 透明 UIButton + UIMenu（3 点メニュー）
    if #available(iOS 14.0, *) {
      if let registrar = self.registrar(forPlugin: "NativeMenuButtonPlugin") {
        registrar.register(
          NativeMenuButtonFactory(messenger: registrar.messenger()),
          withId: "com.fifteen.nativemenu/button"
        )
      }
    }
  }

  // MARK: - Flutter チャンネルの登録

  private var _didSetupChannels = false

  /// メソッドチャンネルと PlatformView をまとめて登録する。
  ///
  /// UIScene 移行前は didFinishLaunching から呼んでいたが、シーン方式では
  /// その時点で `window` が nil のため FlutterViewController を取得できない。
  /// 実際に取れるのはシーンが接続されたあと（SceneDelegate 参照）。
  func setupFlutterChannels(controller: FlutterViewController) {
    if _didSetupChannels { return }
    _didSetupChannels = true

    setupMusicKitChannel(controller: controller)
    setupFontsChannel(controller: controller)
    setupInstagramChannel(controller: controller)
    setupDeepLinkChannel(controller: controller)
    setupMusicMemoryChannel(controller: controller)

    // Live Activity（ロック画面の「今日のMusic Memory」）
    let liveActivity = LiveActivityChannel()
    liveActivity.setup(controller: controller)
    liveActivityChannel = liveActivity  // ARC で解放されないよう保持

    if #available(iOS 14.0, *) {
      let menuChannel = NativeMenuChannel()
      menuChannel.setup(controller: controller)
      nativeMenuChannel = menuChannel  // ARC で解放されないよう保持
    }

    // ネイティブ絵文字リアクションピッカー（すりガラスの吹き出し）
    if #available(iOS 13.0, *) {
      let picker = ReactionPickerChannel()
      picker.setup(controller: controller)
      reactionPickerChannel = picker  // ARC で解放されないよう保持
    }
  }

  // MARK: - Instagram Storiesチャンネル

  private func setupInstagramChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: instagramChannel,
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "shareToStories":
        guard let args = call.arguments as? [String: Any],
              let imageTypedData = args["imageData"] as? FlutterStandardTypedData else {
          result(FlutterError(code: "INVALID_ARGS", message: "imageData is required", details: nil))
          return
        }
        let imageData = imageTypedData.data
        let contentURL = args["contentURL"] as? String

        self?.writeInstagramPasteboard(imageData: imageData, contentURL: contentURL)
        result(true)

      case "isInstagramAvailable":
        let url = URL(string: "instagram-stories://share")!
        result(UIApplication.shared.canOpenURL(url))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Instagram Stories ペーストボード書き込み

  private func writeInstagramPasteboard(imageData: Data, contentURL: String?) {
    var items: [String: Any] = ["com.instagram.sharedSticker.stickerImage": imageData]
    if let url = contentURL { items["com.instagram.sharedSticker.contentURL"] = url }
    UIPasteboard.general.setItems([items], options: [.expirationDate: Date().addingTimeInterval(300)])
  }

  // MARK: - Music Memory 再生情報チャンネル
  //
  // 端末の音楽ライブラリ / 再生状態から「今聞いている曲」「最後に再生した曲＋時刻」を
  // 取得して Flutter に返す。投稿フローの Now Playing / ○時間前 表示に使う。
  // 要 NSAppleMusicUsageDescription（Info.plist）。

  private func setupMusicMemoryChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: musicMemoryChannel,
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] (call, result) in
      switch call.method {
      case "getNowPlaying":
        // includeArtwork=false のとき埋め込みアートを付けない（履歴ポーリング用の軽量版）。
        let includeArtwork =
          (call.arguments as? [String: Any])?["includeArtwork"] as? Bool ?? true
        self?.ensureMediaAuth { authorized in
          guard authorized else {
            NSLog("[MM native] getNowPlaying: NOT authorized")
            result(nil)
            return
          }
          let player = MPMusicPlayerController.systemMusicPlayer
          if let item = player.nowPlayingItem {
            // playbackStoreID = Apple Music カタログID（非ストア曲は "0"）。
            // これがあれば曲名検索に頼らず、同一バージョン・同一アートで解決できる。
            let storeId = item.playbackStoreID
            var payload: [String: Any] = [
              "title": item.title ?? "",
              "artist": item.artist ?? "",
              "isPlaying": player.playbackState == .playing,
              "storeId": storeId,
            ]
            // 埋め込みアートワーク（ローカル/取り込み曲でカタログ解決できない時の
            // 完璧一致用）。data URI で返し、Flutter 側でそのまま表示できるようにする。
            if includeArtwork,
               let artwork = item.artwork,
               let img = artwork.image(at: CGSize(width: 300, height: 300)),
               let data = img.jpegData(compressionQuality: 0.8) {
              payload["artworkDataUri"] =
                "data:image/jpeg;base64," + data.base64EncodedString()
            }
            result(payload)
          } else {
            result(nil)
          }
        }
      case "getRecentlyPlayed":
        let limit = (call.arguments as? [String: Any])?["limit"] as? Int ?? 20
        self?.ensureMediaAuth { authorized in
          guard authorized else { result([]); return }
          let items = (MPMediaQuery.songs().items ?? [])
            .filter { $0.lastPlayedDate != nil }
            .sorted {
              ($0.lastPlayedDate ?? .distantPast) > ($1.lastPlayedDate ?? .distantPast)
            }
            .prefix(limit)
          let mapped: [[String: Any]] = items.map { item in
            [
              "title": item.title ?? "",
              "artist": item.artist ?? "",
              "playedAtMs": Int((item.lastPlayedDate?.timeIntervalSince1970 ?? 0) * 1000),
            ]
          }
          result(mapped)
        }
      case "getLibraryRecentlyPlayed":
        // 【実験】MusicKit（iOS16+）の Song.lastPlayedDate でライブラリの再生履歴を取得。
        // MediaPlayer の lastPlayedDate が付かない Apple Music クラウド曲でも
        // こちらなら時刻が取れるか検証する目的。取得不可時は空配列。
        let mkLimit = (call.arguments as? [String: Any])?["limit"] as? Int ?? 30
        if #available(iOS 16.0, *) {
          Task {
            guard MusicAuthorization.currentStatus == .authorized else {
              NSLog("[MM native] getLibraryRecentlyPlayed(MusicKit): NOT authorized")
              DispatchQueue.main.async { result([]) }
              return
            }
            do {
              var request = MusicLibraryRequest<Song>()
              request.limit = mkLimit
              request.sort(by: \.lastPlayedDate, ascending: false)
              let response = try await request.response()
              let mapped: [[String: Any]] = response.items.compactMap { song in
                guard let d = song.lastPlayedDate else { return nil }
                var m: [String: Any] = [
                  "title": song.title,
                  "artist": song.artistName,
                  "playedAtMs": Int(d.timeIntervalSince1970 * 1000),
                  "id": song.id.rawValue,
                ]
                // アートワーク URL（表示用）。無ければ Dart 側でプレビュー取得時に補完。
                if let artURL = song.artwork?.url(width: 640, height: 640) {
                  m["artworkUrl"] = artURL.absoluteString
                }
                return m
              }
              NSLog("[MM native] getLibraryRecentlyPlayed(MusicKit): \(mapped.count)/\(response.items.count) items have lastPlayedDate")
              DispatchQueue.main.async { result(mapped) }
            } catch {
              NSLog("[MM native] getLibraryRecentlyPlayed(MusicKit) error: \(error)")
              DispatchQueue.main.async { result([]) }
            }
          }
        } else {
          result([])
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// メディアライブラリ権限を確認し、必要なら要求してから completion(認可可否) を返す。
  private func ensureMediaAuth(_ completion: @escaping (Bool) -> Void) {
    switch MPMediaLibrary.authorizationStatus() {
    case .authorized:
      completion(true)
    case .notDetermined:
      MPMediaLibrary.requestAuthorization { status in
        DispatchQueue.main.async { completion(status == .authorized) }
      }
    default:
      completion(false)
    }
  }

  // MARK: - SF Pro フォントチャンネル

  private func setupFontsChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: fontsChannel,
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      guard self != nil else {
        result(FlutterError(code: "UNAVAILABLE", message: "App delegate not available", details: nil))
        return
      }
      switch call.method {
      case "getSFProFonts":
        self?.getSFProFonts(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// SF Pro の固有フォントファイルデータをリストで返す
  /// UIFont.systemFont を使うことで iOS が正しく SF Pro を解決する
  private func getSFProFonts(result: @escaping FlutterResult) {
    // UIFont.Weight で各ウェイトのシステムフォントを取得
    let weights: [(name: String, uiWeight: UIFont.Weight)] = [
      ("w100", .ultraLight),
      ("w200", .thin),
      ("w300", .light),
      ("w400", .regular),
      ("w500", .medium),
      ("w600", .semibold),
      ("w700", .bold),
      ("w800", .heavy),
      ("w900", .black),
    ]

    var seenURLs = Set<String>()
    var fontDataList: [FlutterStandardTypedData] = []

    for (_, uiWeight) in weights {
      let uiFont = UIFont.systemFont(ofSize: 17, weight: uiWeight)
      let ctFont = uiFont as CTFont
      guard let fontURL = CTFontCopyAttribute(ctFont, kCTFontURLAttribute) as? URL else { continue }

      let urlString = fontURL.absoluteString
      guard !seenURLs.contains(urlString) else { continue }
      seenURLs.insert(urlString)

      guard let data = try? Data(contentsOf: fontURL) else { continue }
      fontDataList.append(FlutterStandardTypedData(bytes: data))
    }

    if fontDataList.isEmpty {
      result(FlutterError(code: "FONT_ERROR", message: "Failed to load any SF Pro fonts", details: nil))
    } else {
      result(fontDataList)
    }
  }

  // MARK: - MusicKit チャンネル

  private func setupMusicKitChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: musicKitChannel,
      binaryMessenger: controller.binaryMessenger
    )

    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      guard self != nil else {
        result(FlutterError(code: "UNAVAILABLE", message: "App delegate not available", details: nil))
        return
      }

      switch call.method {
      case "requestAuthorization":
        self?.requestMusicKitAuthorization(result: result)
      case "getAuthorizationStatus":
        self?.getAuthorizationStatus(result: result)
      case "getUserToken":
        let args = call.arguments as? [String: Any]
        let developerToken = args?["developerToken"] as? String
        self?.getUserToken(result: result, developerToken: developerToken)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func requestMusicKitAuthorization(result: @escaping FlutterResult) {
    // Check iOS version
    if #available(iOS 15.0, *) {
      Task {
        do {
          let status = await MusicAuthorization.request()

          let statusString: String
          switch status {
          case .authorized:
            statusString = "authorized"
          case .denied:
            statusString = "denied"
          case .notDetermined:
            statusString = "notDetermined"
          case .restricted:
            statusString = "restricted"
          @unknown default:
            statusString = "unknown"
          }

          DispatchQueue.main.async {
            result(statusString)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(
              code: "AUTHORIZATION_ERROR",
              message: "Failed to request authorization: \(error.localizedDescription)",
              details: nil
            ))
          }
        }
      }
    } else {
      // iOS 15未満では利用不可
      result(FlutterError(
        code: "UNAVAILABLE",
        message: "MusicKit requires iOS 15.0 or later",
        details: nil
      ))
    }
  }

  private func getAuthorizationStatus(result: @escaping FlutterResult) {
    // Check iOS version
    if #available(iOS 15.0, *) {
      let status = MusicAuthorization.currentStatus

      let statusString: String
      switch status {
      case .authorized:
        statusString = "authorized"
      case .denied:
        statusString = "denied"
      case .notDetermined:
        statusString = "notDetermined"
      case .restricted:
        statusString = "restricted"
      @unknown default:
        statusString = "unknown"
      }

      result(statusString)
    } else {
      // iOS 15未満では「denied」を返す
      result("denied")
    }
  }

  private func getUserToken(result: @escaping FlutterResult, developerToken: String?) {
    if #available(iOS 15.0, *) {
      // Check if user is authorized first
      let status = MusicAuthorization.currentStatus
      guard status == .authorized else {
        result(FlutterError(
          code: "NOT_AUTHORIZED",
          message: "User is not authorized for Apple Music",
          details: nil
        ))
        return
      }

      guard let devToken = developerToken, !devToken.isEmpty else {
        result(FlutterError(
          code: "TOKEN_ERROR",
          message: "Developer token is required to obtain user token",
          details: nil
        ))
        return
      }

      // 一時的な失敗（ネットワーク瞬断・StoreKit 権限の伝播遅延）はリトライで吸収する。
      // エラーは種類ごとに分類して返し、従来のように全失敗を NO_SUBSCRIPTION に潰さない。
      requestUserTokenWithRetry(developerToken: devToken, attemptsLeft: 3, result: result)
    } else {
      result(FlutterError(
        code: "UNAVAILABLE",
        message: "MusicKit requires iOS 15.0 or later",
        details: nil
      ))
    }
  }

  /// SKCloudServiceController.requestUserToken を、指数バックオフでリトライしつつ実行する。
  /// - 一時的なエラー（ネットワーク瞬断・unknown）はリトライ。
  /// - 尽きたら、原因をコード分類して Flutter に返す（サブスク未加入と断定しない）。
  private func requestUserTokenWithRetry(developerToken: String,
                                         attemptsLeft: Int,
                                         result: @escaping FlutterResult) {
    let controller = SKCloudServiceController()
    controller.requestUserToken(forDeveloperToken: developerToken) { [weak self] (userToken, error) in
      if let error = error {
        let nsError = error as NSError
        print("🔍 requestUserToken error - code: \(nsError.code), domain: \(nsError.domain), attemptsLeft: \(attemptsLeft)")

        if AppDelegate.isTransientTokenError(nsError) && attemptsLeft > 1 {
          let delayMs = (4 - attemptsLeft) * 400 // 400ms, 800ms
          DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
            self?.requestUserTokenWithRetry(developerToken: developerToken,
                                            attemptsLeft: attemptsLeft - 1,
                                            result: result)
          }
          return
        }

        let (code, message) = AppDelegate.classifyTokenError(nsError)
        DispatchQueue.main.async {
          result(FlutterError(
            code: code,
            message: message,
            details: "domain=\(nsError.domain) code=\(nsError.code)"
          ))
        }
      } else if let userToken = userToken, !userToken.isEmpty {
        DispatchQueue.main.async { result(userToken) }
      } else if attemptsLeft > 1 {
        // 空トークンは一時的なことがあるためリトライ
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
          self?.requestUserTokenWithRetry(developerToken: developerToken,
                                          attemptsLeft: attemptsLeft - 1,
                                          result: result)
        }
      } else {
        DispatchQueue.main.async {
          result(FlutterError(code: "TOKEN_ERROR", message: "User token was empty", details: nil))
        }
      }
    }
  }

  /// ネットワーク瞬断など、リトライで回復し得る一時エラーか。
  private static func isTransientTokenError(_ nsError: NSError) -> Bool {
    if nsError.domain == SKErrorDomain, let skCode = SKError.Code(rawValue: nsError.code) {
      switch skCode {
      case .cloudServiceNetworkConnectionFailed, .unknown:
        return true
      default:
        return false
      }
    }
    if nsError.domain == NSURLErrorDomain { return true }
    return false
  }

  /// requestUserToken のエラーを Flutter 向けコード/メッセージに分類する。
  /// 「サブスク未加入」とは断定しない（真の判定は API 側の 403 で行う）。
  private static func classifyTokenError(_ nsError: NSError) -> (String, String) {
    if nsError.domain == SKErrorDomain, let skCode = SKError.Code(rawValue: nsError.code) {
      switch skCode {
      case .cloudServicePermissionDenied, .cloudServiceRevoked:
        return ("NOT_AUTHORIZED", "Apple Music へのアクセスが許可されていません。設定から許可してください。")
      case .privacyAcknowledgementRequired:
        return ("PRIVACY_ACK_REQUIRED", "Apple Music の利用規約への同意が必要です。ミュージック App を一度開いてください。")
      case .cloudServiceNetworkConnectionFailed:
        return ("NETWORK_ERROR", "通信エラーが発生しました。電波の良い場所で再度お試しください。")
      case .unsupportedPlatform:
        return ("UNAVAILABLE", "この端末では Apple Music を利用できません。")
      default:
        return ("TOKEN_ERROR", "Apple Music トークンの取得に失敗しました。時間をおいて再度お試しください。")
      }
    }
    if nsError.domain == NSURLErrorDomain {
      return ("NETWORK_ERROR", "通信エラーが発生しました。電波の良い場所で再度お試しください。")
    }
    return ("TOKEN_ERROR", "Apple Music トークンの取得に失敗しました。時間をおいて再度お試しください。")
  }

  // MARK: - ディープリンクチャンネル
  // fifteenapp://post/{postId} / fifteenapp://user/{uid} / fifteenapp://compose

  private func setupDeepLinkChannel(controller: FlutterViewController) {
    let ch = FlutterMethodChannel(name: deepLinkChannel, binaryMessenger: controller.binaryMessenger)
    deepLinkFlutterChannel = ch

    // Flutter から呼ばれるメソッドを処理
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "getInitialPostId":
        // コールドスタート時に保持した postId を返して消去
        result(self._pendingDeepLinkPostId)
        self._pendingDeepLinkPostId = nil
      case "getInitialUserId":
        // QR から起動されたときに保持した uid を返して消去
        result(self._pendingDeepLinkUserId)
        self._pendingDeepLinkUserId = nil
      case "getInitialGroupCode":
        result(self._pendingDeepLinkGroupCode)
        self._pendingDeepLinkGroupCode = nil
      case "getInitialAction":
        // コールドスタート時に保持したアクション（Live Activity の "compose"）
        result(self._pendingDeepLinkAction)
        self._pendingDeepLinkAction = nil
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// ユニバーサルリンク（https://fifteens-39cfe.web.app/g/{code}）。
  ///
  /// アプリが入っていれば Web ページを挟まずにここへ届く（2026-12-01）。
  /// 今の fifteenapp://group/{code} と同じ処理に流す。
  /// 対象のパスは public/.well-known/apple-app-site-association で決めている。
  func handleUniversalLink(_ url: URL) -> Bool {
    guard url.host == "fifteens-39cfe.web.app" else { return false }
    let segments = url.pathComponents.filter { $0 != "/" }
    guard segments.count >= 2, segments[0] == "g",
          let app = URL(string: "fifteenapp://group/\(segments[1])") else { return false }
    return handleDeepLinkURL(app)
  }

  func handleDeepLinkURL(_ url: URL) -> Bool {
    guard url.scheme == "fifteenapp" else { return false }

    // Live Activity（ロック画面）の「投稿する」→ 投稿フローを開く。
    if url.host == "compose" {
      _pendingDeepLinkAction = "compose"
      deepLinkFlutterChannel?.invokeMethod("onDeepLink", arguments: ["action": "compose"])
      return true
    }

    // グループの招待（fifteenapp://group/{code}）→ 参加の確認。
    if url.host == "group" {
      let segments = url.pathComponents.filter { $0 != "/" }
      guard let code = segments.first, !code.isEmpty else { return false }
      _pendingDeepLinkGroupCode = code
      deepLinkFlutterChannel?.invokeMethod("onDeepLink", arguments: ["groupCode": code])
      return true
    }

    // 招待カードの QR（fifteenapp://user/{uid}）→ 相手のプロフィール。
    if url.host == "user" {
      let segments = url.pathComponents.filter { $0 != "/" }
      guard let uid = segments.first, !uid.isEmpty else { return false }
      _pendingDeepLinkUserId = uid
      deepLinkFlutterChannel?.invokeMethod("onDeepLink", arguments: ["userId": uid])
      return true
    }

    guard url.host == "post" else { return false }
    let segments = url.pathComponents.filter { $0 != "/" }
    guard let postId = segments.first, !postId.isEmpty else { return false }

    // 常に pending に保存（Flutter が未準備のコールドスタートに備える）
    _pendingDeepLinkPostId = postId

    // Flutter が既に起動済みならすぐ通知（バックグラウンド復帰など）
    deepLinkFlutterChannel?.invokeMethod("onDeepLink", arguments: ["postId": postId])
    return true
  }

  /// Background App Refresh。再生状態を書き込むだけで、Flutter は起こさない。
  ///
  /// 持ち時間が短いので、エンジンの起動に使うと間に合わないことがある。
  /// 詳細は [NowPlayingBackgroundSync] のコメント参照。
  override func application(
    _ application: UIApplication,
    performFetchWithCompletionHandler completionHandler:
      @escaping (UIBackgroundFetchResult) -> Void
  ) {
    NowPlayingBackgroundSync.publish { updated in
      completionHandler(updated ? .newData : .noData)
    }
  }

  // フォアグラウンドまたはバックグラウンドからURLで開かれたとき
  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleDeepLinkURL(url) { return true }
    return super.application(app, open: url, options: options)
  }
}

// MARK: - UIScene ライフサイクル
//
// Xcode 27（iOS 27 SDK）以降、UIScene ライフサイクルの採用が必須になった。
// Info.plist に UIApplicationSceneManifest が無いと、起動直後に
// "UIScene life cycle is required for apps built with this SDK" で落ちる。
//
// 移行にあたって変わったこと（どちらも実際に踏んだ）:
//  1. AppDelegate.window は常に nil になる。ウィンドウを持つのはシーンなので、
//     FlutterViewController はシーン接続後にしか取得できない。
//     → チャンネル登録を didFinishLaunching からここへ移した。
//  2. URL で開かれても application(_:open:) は呼ばれない。
//     コールドスタートは connectionOptions.urlContexts、
//     起動後は scene(_:openURLContexts:) に届く。
//
// FlutterSceneDelegate を継承しているのは、プラグインへのシーンイベント転送を
// Flutter 側に任せるため。super の呼び出しを外すと firebase 等のプラグインが
// シーンイベントを受け取れなくなる。
@objc(SceneDelegate)
class SceneDelegate: FlutterSceneDelegate {
  private var appDelegate: AppDelegate? {
    UIApplication.shared.delegate as? AppDelegate
  }

  private var flutterViewController: FlutterViewController? {
    window?.rootViewController as? FlutterViewController
  }

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions  // iOS 27 SDK で UISceneConnectionOptions から改名
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)

    if let controller = flutterViewController {
      appDelegate?.setupFlutterChannels(controller: controller)
    }

    // コールドスタート時の fifteenapp:// はここに届く。
    // チャンネル登録より前に来ても AppDelegate 側が pending に貯めるので取りこぼさない。
    for context in connectionOptions.urlContexts {
      if appDelegate?.handleDeepLinkURL(context.url) == true { break }
    }
    // コールドスタート時のユニバーサルリンク（招待リンク）はこちらに届く。
    for activity in connectionOptions.userActivities
    where activity.activityType == NSUserActivityTypeBrowsingWeb {
      if let url = activity.webpageURL,
         appDelegate?.handleUniversalLink(url) == true { break }
    }
  }

  /// 起動中に開かれたユニバーサルリンク。招待リンクでなければ Flutter
  /// （プラグインへの転送）に任せる。
  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
       let url = userActivity.webpageURL,
       appDelegate?.handleUniversalLink(url) == true {
      return
    }
    super.scene(scene, continue: userActivity)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    // willConnectTo の時点で rootViewController が未設定だった場合の保険。
    // setupFlutterChannels は二重呼び出しを自前で弾く。
    if let controller = flutterViewController {
      appDelegate?.setupFlutterChannels(controller: controller)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for context in URLContexts {
      if appDelegate?.handleDeepLinkURL(context.url) == true { return }
    }
    super.scene(scene, openURLContexts: URLContexts)
  }
}

// MARK: - 上部連続ぼかし PlatformView（UIVisualEffectView + グラデマスク）
//
// iOS 標準の UIVisualEffectView（GPU 合成・軽量）を CAGradientLayer マスクで
// 上端=フル / 下端=透明にフェードさせ、"連続的にぼける" 見た目を作る。
// 全て公開 API のため App Store 安全。タッチは常に背後（Flutter 側）へ通す。

class VariableBlurPlatformView: NSObject, FlutterPlatformView {
  private let container: PassthroughBlurContainer

  init(frame: CGRect, viewId: Int64, args: Any?) {
    var fullUntil: CGFloat = 0.4
    var fadeEnd: CGFloat = 1.0
    var passes = 1
    if let dict = args as? [String: Any] {
      if let v = dict["fullUntil"] as? Double { fullUntil = CGFloat(v) }
      if let v = dict["fadeEnd"] as? Double { fadeEnd = CGFloat(v) }
      if let v = dict["passes"] as? Int { passes = max(1, min(3, v)) }
    }
    container = PassthroughBlurContainer(
      frame: frame, fullUntil: fullUntil, fadeEnd: fadeEnd, passes: passes)
    super.init()
  }

  func view() -> UIView { return container }
}

/// ぼかし本体＋グラデーションマスクを保持し、レイアウト時にサイズ追従させるコンテナ。
/// hitTest で常に nil を返すため、タッチは背後の Flutter コンテンツへ通り抜ける。
final class PassthroughBlurContainer: UIView {
  private var blurViews: [UIVisualEffectView] = []
  private let gradientMask = CAGradientLayer()

  init(frame: CGRect, fullUntil: CGFloat, fadeEnd: CGFloat, passes: Int) {
    super.init(frame: frame)

    isUserInteractionEnabled = false
    backgroundColor = .clear

    // UIVisualEffectView を複数枚重ねると「ぼけた結果をさらにぼかす」ため
    // 全体のぼかしが強くなる（公開 API・GPU 合成のまま）。
    for _ in 0..<max(1, passes) {
      let bv = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
      bv.isUserInteractionEnabled = false
      addSubview(bv)
      blurViews.append(bv)
    }

    // グラデーションマスクはコンテナ全体に掛け、重ねたぼかしをまとめてフェード。
    gradientMask.colors = [
      UIColor.white.cgColor,
      UIColor.white.cgColor,
      UIColor.clear.cgColor,
    ]
    gradientMask.locations = [0.0, NSNumber(value: Double(fullUntil)), NSNumber(value: Double(fadeEnd))]
    gradientMask.startPoint = CGPoint(x: 0.5, y: 0.0)
    gradientMask.endPoint = CGPoint(x: 0.5, y: 1.0)
    layer.mask = gradientMask
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    for bv in blurViews { bv.frame = bounds }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradientMask.frame = bounds
    CATransaction.commit()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { return nil }
}

/// PlatformView ファクトリ。
class VariableBlurFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    return VariableBlurPlatformView(frame: frame, viewId: viewId, args: args)
  }
}


// MARK: - Liquid Glass（iOS 26 の UIGlassEffect）

// Flutter のボタンやカードの背景に、iOS 本来のガラスを敷く PlatformView。
// iOS 26 未満では同じ形のぼかし（UIBlurEffect）に落とす。
// 中身（アイコンや文字）は Flutter が上に描き、タッチも Flutter 側で受ける。

class LiquidGlassPlatformView: NSObject, FlutterPlatformView {
  private let container: LiquidGlassContainer

  init(frame: CGRect, args: Any?) {
    let dict = args as? [String: Any] ?? [:]
    // 負の値は「丸（カプセル）」の意味。
    let radius = CGFloat((dict["cornerRadius"] as? Double) ?? -1)
    let clear = (dict["style"] as? String) == "clear"
    var tint: UIColor?
    if let argb = dict["tint"] as? Int {
      tint = UIColor(
        red: CGFloat((argb >> 16) & 0xFF) / 255,
        green: CGFloat((argb >> 8) & 0xFF) / 255,
        blue: CGFloat(argb & 0xFF) / 255,
        alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }
    container = LiquidGlassContainer(frame: frame, radius: radius, clear: clear, tint: tint)
    super.init()
  }

  func view() -> UIView { return container }
}

final class LiquidGlassContainer: UIView {
  private let effectView: UIVisualEffectView
  private let radius: CGFloat

  init(frame: CGRect, radius: CGFloat, clear: Bool, tint: UIColor?) {
    self.radius = radius
    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: clear ? .clear : .regular)
      glass.tintColor = tint
      effectView = UIVisualEffectView(effect: glass)
    } else {
      effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    }
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    // アプリは暗い画面なので、ガラスも暗い側の見た目にそろえる。
    overrideUserInterfaceStyle = .dark
    effectView.isUserInteractionEnabled = false
    addSubview(effectView)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    effectView.frame = bounds
    let r = radius < 0 ? min(bounds.width, bounds.height) / 2 : radius
    if #available(iOS 26.0, *) {
      effectView.cornerConfiguration = .corners(radius: .fixed(r))
    } else {
      effectView.layer.cornerRadius = r
      effectView.layer.cornerCurve = .continuous
      effectView.clipsToBounds = true
    }
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { return nil }
}

class LiquidGlassFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    return LiquidGlassPlatformView(frame: frame, args: args)
  }
}
