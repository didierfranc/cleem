import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif

/// Reports user activity to the BLEManager (disconnect after inactivity, reconnect on return).
@MainActor
enum ActivityMonitor {
    private static var installed = false

    static func install(_ ble: BLEManager) {
        #if os(macOS)
        guard !installed else { return }
        installed = true
        // Events sent to the app only (nothing is observed while it is in the background).
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                     .keyDown, .scrollWheel, .mouseMoved]) { event in
            MainActor.assumeIsolated { ble.noteActivity() }
            return event
        }
        #else
        // A touch sensor on each window that intercepts nothing.
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchActivityRecognizer }) {
                let recognizer = TouchActivityRecognizer(target: nil, action: nil)
                recognizer.onTouch = { [weak ble] in ble?.noteActivity() }
                window.addGestureRecognizer(recognizer)
            }
        }
        #endif
    }
}

#if os(iOS)
final class TouchActivityRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouch: () -> Void = {}

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
