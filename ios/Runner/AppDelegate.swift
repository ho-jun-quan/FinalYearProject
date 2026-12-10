import Flutter
import UIKit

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
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CarCareNavigation") else { return }
    let channel = FlutterMethodChannel(name: "carcare/navigation", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "navigate" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any],
            let lat = args["latitude"] as? Double, let lon = args["longitude"] as? Double,
            lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
            let app = args["app"] as? String, ["waze", "google"].contains(app) else {
        result(false); return
      }
      let link = app == "waze" ? "waze://?ll=\(lat),\(lon)&navigate=yes" :
        "comgooglemaps://?daddr=\(lat),\(lon)&directionsmode=driving"
      guard let url = URL(string: link) else { result(false); return }
      UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
    }
  }
}
