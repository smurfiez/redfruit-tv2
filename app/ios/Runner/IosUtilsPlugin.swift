// SPDX-License-Identifier: GPL-3.0-only
// Small iOS utilities that Flutter cannot reach without extra packages:
// opening external URLs and saving an image to the Photo Library.
//
// Channel: com.redfruit.tv2/ios_utils

import Flutter
import Photos
import UIKit

final class IosUtilsPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.redfruit.tv2/ios_utils"

  private static var shared: IosUtilsPlugin?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = IosUtilsPlugin()
    shared = instance
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      instance.handleCall(call, result: result)
    }
  }

  private func handleCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "openUrl":
      openUrl(args, result: result)
    case "saveImageToPhotos":
      saveImageToPhotos(args, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func openUrl(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let raw = args["url"] as? String, let url = URL(string: raw) else {
      result(
        FlutterError(
          code: "invalid_url",
          message: "a valid url is required",
          details: nil
        )
      )
      return
    }
    UIApplication.shared.open(url, options: [:]) { success in
      result(success)
    }
  }

  private func saveImageToPhotos(
    _ args: [String: Any],
    result: @escaping FlutterResult
  ) {
    guard let typed = args["bytes"] as? FlutterStandardTypedData,
      let image = UIImage(data: typed.data)
    else {
      result(
        FlutterError(
          code: "invalid_image",
          message: "the payload is not a decodable image",
          details: nil
        )
      )
      return
    }

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "permission_denied",
              message: "Photo Library add access was denied",
              details: nil
            )
          )
        }
        return
      }
      PHPhotoLibrary.shared().performChanges {
        PHAssetChangeRequest.creationRequestForAsset(from: image)
      } completionHandler: { success, error in
        DispatchQueue.main.async {
          if success {
            result(true)
          } else {
            result(
              FlutterError(
                code: "save_failed",
                message: error?.localizedDescription ?? "the image was not saved",
                details: nil
              )
            )
          }
        }
      }
    }
  }
}
