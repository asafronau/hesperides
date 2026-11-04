import SwiftUI
import UIKit
import VaultCore

@main
struct HesperidesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var privacyCover = PrivacyCover()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .background(ActivityTracker { model.noteActivity() })
                .onChange(of: scenePhase) { _, phase in
                    // Covers sheets too (it is a separate window above everything), so nothing
                    // secret appears in the app switcher snapshot.
                    privacyCover.setVisible(phase != .active && model.phase == .unlocked)
                    // Auto-lock keeps counting in the background; check it before showing anything.
                    if phase == .active { model.checkInactivity() }
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Third-party keyboards could read revealed secrets as they are typed; allow only the
    /// system keyboard.
    func application(_ application: UIApplication, shouldAllowExtensionPointIdentifier identifier: UIApplication.ExtensionPointIdentifier) -> Bool {
        identifier != .keyboard
    }
}

/// A window above the app's window (and its sheets) that hides the content.
@MainActor
final class PrivacyCover {
    private var window: UIWindow?

    func setVisible(_ visible: Bool) {
        if visible {
            guard window == nil,
                  let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene
            else { return }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.rootViewController = UIHostingController(rootView: CoverView())
            window.isHidden = false
            self.window = window
        } else {
            window?.isHidden = true
            window = nil
        }
    }

    private struct CoverView: View {
        var body: some View {
            ZStack {
                Rectangle().fill(.background)
                AppMark()
            }
            .ignoresSafeArea()
        }
    }
}

/// Reports every touch in the window to the auto-lock timer, without interfering with it.
private struct ActivityTracker: UIViewRepresentable {
    let onActivity: () -> Void

    func makeUIView(context: Context) -> TrackerView {
        TrackerView(onActivity: onActivity)
    }

    func updateUIView(_ uiView: TrackerView, context: Context) {}

    final class TrackerView: UIView {
        private let recognizer: TouchObserver

        init(onActivity: @escaping () -> Void) {
            recognizer = TouchObserver(onActivity: onActivity)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    /// A recognizer that never recognizes: it only observes touches.
    final class TouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private let onActivity: () -> Void

        init(onActivity: @escaping () -> Void) {
            self.onActivity = onActivity
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            onActivity()
            state = .failed
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
