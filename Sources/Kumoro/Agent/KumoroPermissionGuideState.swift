import CoreGraphics
import Foundation

/// Where the permission guide sits. The rule that matters: it never covers the list the app has to be dropped on, so
/// with no honest room it says so (nil) instead of overlapping.
enum KumoroPermissionGuideLayout {
    enum Side: Equatable, CaseIterable {
        case right, left, below, above
        /// On top of System Settings' own sidebar: the last resort on a small screen, and still clear of the list.
        case sidebar

        /// Points from the card toward the list.
        var arrow: String {
            switch self {
            case .right: "arrow.left"
            case .left, .sidebar: "arrow.right"
            case .below: "arrow.up"
            case .above: "arrow.down"
            }
        }
        /// One step in the arrow's direction, in SwiftUI's y-down space.
        var nudge: CGSize {
            switch self {
            case .right: CGSize(width: -1, height: 0)
            case .left, .sidebar: CGSize(width: 1, height: 0)
            case .below: CGSize(width: 0, height: -1)
            case .above: CGSize(width: 0, height: 1)
            }
        }
    }

    struct Placement: Equatable {
        var frame: CGRect
        var side: Side
    }

    static let card = CGSize(width: 248, height: 212)
    static let gap: CGFloat = 12
    static let margin: CGFloat = 8
    /// How much of the window's left edge is surely sidebar. Kept a little under the real width on purpose.
    static let sidebarWidth: CGFloat = 200

    /// Window-list bounds count down from the main display's top-left corner; AppKit counts up from its bottom-left.
    /// `primaryHeight` is always the main display's height, whichever display the window is on.
    static func appKit(_ quartz: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY, width: quartz.width, height: quartz.height)
    }

    /// The part of the window that holds the list.
    static func list(in settings: CGRect) -> CGRect {
        let sidebar = min(sidebarWidth, settings.width)
        return CGRect(x: settings.minX + sidebar, y: settings.minY, width: settings.width - sidebar, height: settings.height)
    }

    /// Where the demonstration lets the icon go: among the list's upper rows.
    static func dropSpot(in settings: CGRect) -> CGPoint {
        CGPoint(x: list(in: settings).midX, y: settings.maxY - settings.height * 0.38)
    }
    /// The icon's middle, on the card.
    static func iconSpot(on card: CGRect) -> CGPoint { CGPoint(x: card.midX, y: card.maxY - 78) }

    /// Everything is in AppKit coordinates; `screens` are visible frames (no menu bar or Dock). The display holding most
    /// of the window is tried first, then the others. `keeping` is the side in use, so the card doesn't hop from one
    /// side to the other while the window is dragged about.
    static func place(card: CGSize = card, beside settings: CGRect, screens: [CGRect], keeping: Side? = nil) -> Placement? {
        func overlap(_ screen: CGRect) -> CGFloat {
            let hit = screen.intersection(settings)
            return hit.isNull ? 0 : hit.width * hit.height
        }
        let ranked = screens.sorted { overlap($0) > overlap($1) }
        let sides = ([keeping].compactMap { $0 } + [.right, .left, .below, .above]).filter { $0 != .sidebar }
        for screen in ranked {
            for side in sides {
                if let frame = frame(card, side, of: settings, on: screen) { return Placement(frame: frame, side: side) }
            }
        }
        guard let home = ranked.first, let frame = frame(card, .sidebar, of: settings, on: home) else { return nil }
        return Placement(frame: frame, side: .sidebar)
    }

    /// The card on one side of the window, slid along that side to stay on screen; nil when it doesn't fit there.
    private static func frame(_ card: CGSize, _ side: Side, of settings: CGRect, on screen: CGRect) -> CGRect? {
        let room = screen.insetBy(dx: margin, dy: margin)
        guard room.width >= card.width, room.height >= card.height else { return nil }
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, room.minX), room.maxX - card.width) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, room.minY), room.maxY - card.height) }
        // Level with the upper rows of the list, where the eye already is.
        let level = clampY(settings.maxY - settings.height * 0.4 - card.height / 2)
        let across = clampX(list(in: settings).midX - card.width / 2)
        let origin = switch side {
        case .right: CGPoint(x: max(settings.maxX + gap, room.minX), y: level)
        case .left: CGPoint(x: min(settings.minX - gap, room.maxX) - card.width, y: level)
        case .below: CGPoint(x: across, y: min(settings.minY - gap, room.maxY) - card.height)
        case .above: CGPoint(x: across, y: max(settings.maxY + gap, room.minY))
        case .sidebar: CGPoint(x: min(settings.minX + sidebarWidth, room.maxX) - card.width, y: clampY(settings.minY + gap))
        }
        let frame = CGRect(origin: origin, size: card)
        return room.contains(frame) ? frame : nil
    }

    /// System Settings' main window in a window list (still in window-list coordinates): its largest ordinary window, so
    /// a sheet or popover on top of it isn't mistaken for it. Reads owner, layer and bounds only, never titles.
    static func settingsWindow(in list: [[String: Any]], pid: pid_t) -> CGRect? {
        list.compactMap { w -> CGRect? in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let r = KumoroWindowPick.rect(w), r.width >= 400, r.height >= 300 else { return nil }
            return r
        }.max { $0.width * $0.height < $1.width * $1.height }
    }
}

/// When the guide shows, steps aside and goes away. Time is passed in, so every rule can be checked without waiting.
struct KumoroPermissionGuideFlow: Equatable {
    enum Stage: Equatable {
        /// macOS's own prompt may still be up: nothing shows until the user gets to System Settings.
        case waiting
        case guiding
        /// Settings is closed, or the user went elsewhere. Comes back if they do.
        case hidden
        case granted
        case finished
    }

    /// What one look at the Mac found.
    struct Look: Equatable {
        var window = true
        var frontmost = true
        var granted = false
        var dragging = false
    }

    static let arrival: TimeInterval = 90
    /// Short enough to feel immediate, long enough to ride out one missed look.
    static let closed: TimeInterval = 0.6
    /// Long enough for a glance at another app; Touch ID and password sheets take the front for a moment too.
    static let unfocused: TimeInterval = 5
    static let abandoned: TimeInterval = 120
    static let confirmation: TimeInterval = 6

    private(set) var stage = Stage.waiting
    private var since: TimeInterval
    private var windowSeen: TimeInterval
    private var frontSeen: TimeInterval
    private var firstGuided: TimeInterval?
    private var droppedAt: TimeInterval?

    init(at now: TimeInterval) {
        since = now
        windowSeen = now
        frontSeen = now
    }

    var dropped: Bool { droppedAt != nil }

    mutating func update(_ look: Look, at now: TimeInterval) {
        let ready = look.window && look.frontmost
        if look.window || look.dragging { windowSeen = now }
        if ready || look.dragging { frontSeen = now }
        switch stage {
        case .finished:
            return
        case .granted:
            if now - since >= Self.confirmation { enter(.finished, at: now) }
        case .waiting, .guiding, .hidden:
            if look.granted {
                // Said only to someone who was looking at the guide or the pane; otherwise there is nothing to confirm.
                let watching = stage == .guiding || ready || (stage == .hidden && look.window)
                enter(watching ? .granted : .finished, at: now)
            } else if stage == .guiding {
                if now - windowSeen > Self.closed || now - frontSeen > Self.unfocused { enter(.hidden, at: now) }
            } else if ready {
                enter(.guiding, at: now)
            } else if now - since > (stage == .waiting ? Self.arrival : Self.abandoned) {
                enter(.finished, at: now)
            }
        }
    }

    /// The icon was let go over System Settings and accepted there.
    mutating func drop(at now: TimeInterval) { droppedAt = now }

    /// macOS can hold a new permission back until the app restarts, and can't tell the running app so. Reopening is
    /// offered once the app was dropped in, or the switch has had time to be found, and nothing changed here.
    func offersReopen(at now: TimeInterval) -> Bool {
        guard stage == .guiding else { return false }
        if let droppedAt { return now - droppedAt > 3 }
        return firstGuided.map { now - $0 > 20 } ?? false
    }

    private mutating func enter(_ next: Stage, at now: TimeInterval) {
        stage = next
        since = now
        if next == .guiding, firstGuided == nil { firstGuided = now }
    }
}

/// What the card says right now.
struct KumoroPermissionGuideCard: Equatable {
    var kind = PermissionKind.screenRecording
    var side = KumoroPermissionGuideLayout.Side.right
    var granted = false
    var dropped = false
    /// macOS is holding an entry for an older build, which looks switched on but doesn't cover this one.
    var stale = false
    var offersReopen = false
    /// From macOS 15 the screen pane has a second list below, for sound only. That one doesn't let Kumoro see.
    var twoLists = Self.paneHasTwoLists

    static var paneHasTwoLists: Bool {
        if #available(macOS 15, *) { true } else { false }
    }

    /// The permission whose list the app goes into. System audio rides on Screen Recording; the microphone and speech
    /// lists don't take dropped apps, so there is nothing to guide.
    static func subject(_ kind: PermissionKind) -> PermissionKind? {
        switch kind {
        case .screenRecording, .systemAudio: .screenRecording
        case .accessibility: .accessibility
        case .microphone, .speechRecognition: nil
        }
    }

    /// Only an app bundle can be added to the list; a bare executable (`swift run`, tests) can't.
    static func canDrag(_ bundle: URL) -> Bool { bundle.isFileURL && bundle.pathExtension.lowercased() == "app" }

    var line: String {
        if granted { return "Kumoro is on" }
        if dropped { return "Now check Kumoro’s switch is on" }
        if stale { return "Drag this Kumoro in again" }
        return kind == .screenRecording && twoLists ? "Drag Kumoro into the top list" : "Drag Kumoro into the list"
    }

    var hint: String {
        if granted {
            return kind == .screenRecording ? "Can’t see your screen yet? Reopen it once." : "It can click and type when you ask."
        }
        if dropped { return offersReopen ? "Already on? Reopen Kumoro to finish." : "macOS may ask for your password." }
        if stale { return "First select the old one there and press –." }
        return offersReopen ? "Already on? Reopen Kumoro to finish." : "Already listed? Just turn on its switch."
    }
}

/// Quits this copy and opens the same bundle again.
enum KumoroReopen {
    /// Waits for the old copy to go first: opening a running app only brings it forward. The path is passed as an
    /// argument, not pasted into the command, so quotes or `$` in a folder name can't change what runs.
    static func arguments(pid: Int32, bundle: String) -> [String] {
        ["-c", #"n=0; while kill -0 "$1" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n+1)); done; exec /usr/bin/open "$2""#,
         "kumoro-reopen", String(pid), bundle]
    }
}
