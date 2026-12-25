import Foundation

/// Kumoro runs on its own. An older companion interface (notch panel, push-to-talk, its wake word) shares some code
/// but never starts, and has no settings or chat window.
enum Edition {
    static let kumoroOnly = true
}
