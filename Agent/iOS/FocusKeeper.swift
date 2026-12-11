import Foundation
import UIKit

/// Keeps the focus a tap gave a text field. In an app that has not shown the keyboard yet, UIKit
/// may fail to connect to the keyboard's process, seconds after the field took the focus, and
/// then takes the focus away (`_UIRemoteKeyboards queue_failedConnection:`, iOS 27.2 simulator).
/// Only that loss is undone: one the app or the person causes stays.
@MainActor
enum FocusKeeper {
    private static weak var field: UIView?
    private static var lost = false
    private static var attempts = 0
    private static var observing = false

    static func keep(_ view: UIView) {
        field = view
        lost = false
        attempts = 3
        guard !observing else { return }
        observing = true
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                // Posted by UIKit on the main thread; the app may post its own anywhere.
                guard Thread.isMainThread, let ended = note.object as? UIView else { return }
                MainActor.assumeIsolated { editingEnded(ended) }
            }
        }
    }

    /// Posted while the focus is being given up, so the caller is on the stack.
    private static func editingEnded(_ view: UIView) {
        guard view === field else { return }
        guard attempts > 0, Thread.callStackSymbols.contains(where: { $0.contains("_UIRemoteKeyboards") }) else {
            field = nil
            return
        }
        attempts -= 1
        lost = true
        DispatchQueue.main.async { restore() }
    }

    /// Gives the focus back now: a request for text or keys may come before the main queue does.
    static func restore() {
        guard lost else { return }
        lost = false
        guard let field, field.window != nil, Typer.firstResponder() == nil,
              // A view controller the app gave the focus since.
              Shaker.firstResponder()?.isFirstResponder != true else { return }
        _ = field.becomeFirstResponder()
    }
}
