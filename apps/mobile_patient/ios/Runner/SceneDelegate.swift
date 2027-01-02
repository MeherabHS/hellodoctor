import Flutter
import UIKit

// iOS has no FLAG_SECURE equivalent to block screenshots/screen-recording
// outright; the standard mitigation is to cover the app's own content with a
// blur the instant it stops being the active app, since that's the exact
// frame iOS freezes into the app-switcher snapshot and into a screen
// recording of the switcher. Screen content here is clinical (consultation
// video, prescriptions, Health Vault documents) — this closes the same
// PHI-exposure side door the Android build's FLAG_SECURE closes natively.
//
// It has to be here: an app with scenes is no longer told through its
// AppDelegate that it stops being active.
class SceneDelegate: FlutterSceneDelegate {
  private let cover = UIVisualEffectView(effect: UIBlurEffect(style: .dark))

  override func sceneWillResignActive(_ scene: UIScene) {
    if let window = window, cover.superview == nil {
      cover.frame = window.bounds
      cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      window.addSubview(cover)
    }
    super.sceneWillResignActive(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    cover.removeFromSuperview()
    super.sceneDidBecomeActive(scene)
  }
}
