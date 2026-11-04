import SwiftUI
import UIKit
import VaultCore

@main
struct HesperidesApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .background(ActivityTracker { model.noteActivity() })
                .overlay {
                    // Hide contents in the app switcher and whenever the app is not active.
                    if scenePhase != .active && model.phase == .unlocked {
                        PrivacyCover()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    // Auto-lock keeps counting in the background; check it before showing anything.
                    if phase == .active { model.checkInactivity() }
                }
        }
    }
}

private struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            AppMark()
        }
        .ignoresSafeArea()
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
