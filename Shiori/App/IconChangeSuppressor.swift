#if os(iOS)
import UIKit

/// Swallows the system's "You have changed the icon" confirmation on the iOS
/// releases where UIKit still presents that alert inside the app process.
///
/// iOS 26.1 moved the confirmation to SpringBoard, where the app cannot
/// intercept it, so newer systems use the plain API and show the alert. The
/// controller keeps its call sites identical either way.
@MainActor
enum IconChangeSuppressor {
    static var isSupported: Bool {
        if #available(iOS 26.1, *) { return false }
        return true
    }

    static func setAlternateIconName(
        _ name: String?,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard isSupported, let presenter = topViewController() else {
            UIApplication.shared.setAlternateIconName(name, completionHandler: completion)
            return
        }

        let shield = IconAlertShieldController()
        shield.modalPresentationStyle = .overFullScreen

        var started = false
        func change() {
            guard !started else { return }
            started = true
            UIApplication.shared.setAlternateIconName(name) { error in
                completion(error)
                // The shield dismisses itself as soon as it intercepts the
                // confirmation. This timeout only guards against a shield that
                // never received one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    shield.dismiss(animated: false)
                }
            }
        }

        presenter.present(shield, animated: false, completion: change)
        // `present` may drop its completion when the presenter is busy; the
        // fallback still performs the change (with the alert visible).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: change)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

private final class IconAlertShieldController: UIViewController {
    override func loadView() {
        let view = UIView()
        view.backgroundColor = .clear
        // The shield exists only to intercept the system confirmation. Leaving it
        // interactive made the whole app ignore touches until it was dismissed.
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        self.view = view
    }

    override func present(
        _ viewControllerToPresent: UIViewController,
        animated flag: Bool,
        completion: (() -> Void)? = nil
    ) {
        // The icon-change confirmation is the only thing the system presents on
        // this throwaway controller; dismissing it keeps the alert off screen.
        dismiss(animated: false, completion: completion)
    }
}
#endif
