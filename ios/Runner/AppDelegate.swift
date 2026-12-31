import Flutter
import UIKit
import AVFoundation
import Security
import LocalAuthentication
import CommonCrypto

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TvencPlatform") {
      FlutterMethodChannel(name: "com.televault.televault/tvenc",
                           binaryMessenger: registrar.messenger())
        .setMethodCallHandler(TvencPlatform.handle)
      FlutterMethodChannel(name: "com.televault.televault/media_muxer",
                           binaryMessenger: registrar.messenger())
        .setMethodCallHandler(MediaMuxerHandler.handle)
    }
  }
}

private enum TvencPlatform {
  static let queue = DispatchQueue(label: "com.televault.tvenc", qos: .userInitiated)

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    queue.async {
      let value = run(call.method, args)
      DispatchQueue.main.async { result(value) }
    }
  }

  static func run(_ method: String, _ args: [String: Any]) -> Any? {
    if method == "available" {
      return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }
    if method == "derive" {
      guard let password = args["password"] as? String,
            let salt = args["salt"] as? FlutterStandardTypedData,
            let rounds = args["iterations"] as? NSNumber,
            let output = derive(password, salt: salt.data, rounds: rounds.uint32Value)
      else { return nil }
      return FlutterStandardTypedData(bytes: output)
    }

    guard let account = args["id"] as? String else { return FlutterMethodNotImplemented }
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.televault.tvenc.biometric",
      kSecAttrAccount as String: account
    ]
    let failure = FlutterError(code: "invalidated", message: nil, details: nil)
    switch method {
    case "remove", "store":
      let deleted = SecItemDelete(query as CFDictionary)
      guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return failure }
      if method == "remove" { return nil }
      guard let key = args["key"] as? FlutterStandardTypedData,
            let acl = SecAccessControlCreateWithFlags(nil,
              kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil)
      else { return failure }
      query[kSecAttrAccessControl as String] = acl
      query[kSecValueData as String] = key.data
      return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    case "read":
      let context = LAContext()
      context.localizedFallbackTitle = ""
      context.localizedReason = args["reason"] as? String ?? "Unlock encrypted video"
      query[kSecUseAuthenticationContext as String] = context
      query[kSecReturnData as String] = true
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      if status == errSecItemNotFound { return failure }
      guard status == errSecSuccess, let data = item as? Data else { return nil }
      return FlutterStandardTypedData(bytes: data)
    default: return FlutterMethodNotImplemented
    }
  }

  static func derive(_ password: String, salt: Data, rounds: UInt32) -> Data? {
    var output = Data(count: 32)
    let status = password.utf8CString.withUnsafeBufferPointer { pass in
      salt.withUnsafeBytes { rawSalt in
        output.withUnsafeMutableBytes { bytes in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), pass.baseAddress, pass.count - 1,
            rawSalt.bindMemory(to: UInt8.self).baseAddress, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
            bytes.bindMemory(to: UInt8.self).baseAddress, 32)
        }
      }
    }
    return status == kCCSuccess ? output : nil
  }
}

private enum MediaMuxerHandler {
  static let queue = DispatchQueue(label: "com.televault.media_muxer", qos: .userInitiated)

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "muxMp4" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
          let videoPath = args["videoPath"] as? String,
          let audioPath = args["audioPath"] as? String,
          let outputPath = args["outputPath"] as? String else {
      result(FlutterError(code: "bad_args", message: "videoPath, audioPath, outputPath required", details: nil))
      return
    }

    queue.async {
      let videoAsset = AVURLAsset(url: URL(fileURLWithPath: videoPath))
      let audioAsset = AVURLAsset(url: URL(fileURLWithPath: audioPath))
      let composition = AVMutableComposition()

      guard let srcVideo = videoAsset.tracks(withMediaType: .video).first,
            let dstVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "mux_failed", message: "No video track found", details: nil))
        }
        return
      }
      guard let srcAudio = audioAsset.tracks(withMediaType: .audio).first,
            let dstAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "mux_failed", message: "No audio track found", details: nil))
        }
        return
      }

      do {
        try dstVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoAsset.duration), of: srcVideo, at: .zero)
        let audioDuration = CMTimeMinimum(audioAsset.duration, videoAsset.duration)
        try dstAudio.insertTimeRange(CMTimeRange(start: .zero, duration: audioDuration), of: srcAudio, at: .zero)
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "mux_failed", message: error.localizedDescription, details: nil))
        }
        return
      }

      let outputUrl = URL(fileURLWithPath: outputPath)
      let tempUrl = URL(fileURLWithPath: "\(outputPath).part")
      let fm = FileManager.default
      try? fm.createDirectory(at: outputUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? fm.removeItem(at: tempUrl)

      guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "mux_failed", message: "Could not create AVAssetExportSession", details: nil))
        }
        return
      }
      exporter.outputURL = tempUrl
      exporter.outputFileType = .mp4
      exporter.exportAsynchronously {
        DispatchQueue.main.async {
          switch exporter.status {
          case .completed:
            do {
              if fm.fileExists(atPath: outputUrl.path) {
                try fm.removeItem(at: outputUrl)
              }
              try fm.moveItem(at: tempUrl, to: outputUrl)
              result(nil)
            } catch {
              try? fm.removeItem(at: tempUrl)
              result(FlutterError(code: "mux_failed", message: error.localizedDescription, details: nil))
            }
          default:
            try? fm.removeItem(at: tempUrl)
            result(FlutterError(code: "mux_failed", message: exporter.error?.localizedDescription ?? "Export failed", details: nil))
          }
        }
      }
    }
  }
}
