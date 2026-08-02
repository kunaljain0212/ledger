import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

  // The app runs on the UIScene lifecycle, so widget-tap URLs arrive here as
  // `scene:openURLContexts:` — but the home_widget plugin only listens on the
  // legacy `application(_:open:)`. Bridge the two so HomeWidget.widgetClicked
  // fires (see lib/app.dart, which routes homeWidget://voice → /voice).
  override func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) {
    super.scene(scene, openURLContexts: URLContexts)
    if let url = URLContexts.first?.url,
       let appDelegate = UIApplication.shared.delegate as? FlutterAppDelegate {
      _ = appDelegate.application(UIApplication.shared, open: url, options: [:])
    }
  }
}
