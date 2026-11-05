import AppCore
import SwiftUI
import UIKit
import VaultCore

@main
struct HesperidesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #if DEBUG
    @State private var model = UITesting.isEnabled ? UITesting.makeModel() : AppModel()
    #else
    @State private var model = AppModel()
    #endif
    @State private var privacyCover = PrivacyCover()
    @State private var screenCapture = ScreenCaptureMonitor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(\.isScreenCaptured, screenCapture.isCaptured)
                .background(ActivityTracker { model.noteActivity() })
                .onAppear {
                    privacyCover.isNeeded = { model.phase == .unlocked }
                    screenCapture.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    // Also driven synchronously from UIKit (see PrivacyCover); this is the backup.
                    privacyCover.setVisible(phase != .active && model.phase == .unlocked)
                    // Auto-lock keeps counting in the background; check it before showing anything.
                    if phase == .active { model.checkInactivity() }
                }
                // Lock when the device locks, as the Mac app does when the screen locks.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    model.lock()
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

/// A window above the app's window (and its sheets) that hides the content. Shown from the
/// scene's will-deactivate notification, which UIKit posts before taking the app-switcher
/// snapshot, so the snapshot never shows the vault.
final class PrivacyCover {
    private var window: UIWindow?
    private var observers: [NSObjectProtocol] = []
    /// Whether there is anything to hide (the vault is unlocked).
    var isNeeded: () -> Bool = { false }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map { $0.setVisible($0.isNeeded()) } }
        })
        observers.append(center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setVisible(false) }
        })
    }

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

/// Whether the screen is being recorded, mirrored or shared; revealed secrets are masked then.
@Observable
final class ScreenCaptureMonitor {
    private(set) var isCaptured = false
    @ObservationIgnored private var registration: (any UITraitChangeRegistration)?

    func start() {
        guard registration == nil,
              let scene = UIApplication.shared.connectedScenes.first(where: { $0 is UIWindowScene }) as? UIWindowScene
        else { return }
        isCaptured = scene.traitCollection.sceneCaptureState == .active
        registration = scene.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (scene: UIWindowScene, _: UITraitCollection) in
            self?.isCaptured = scene.traitCollection.sceneCaptureState == .active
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
