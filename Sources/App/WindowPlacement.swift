import AppKit
import SwiftUI

/// Remembers where each profile's window was (desktop, size and position) and puts it back there.
///
/// - Size and position: applied whenever a window for that profile opens, so each profile keeps its own frame.
///   (SwiftUI's own frame autosave is one frame shared by every window in the group.)
/// - Desktop (Space): applied only to the windows that come back at launch. A window you open later opens
///   on the desktop you're on.
///
/// macOS has no public API to read or set a window's desktop, and its own window restoration doesn't save
/// anything on this setup, so desktops use the private CoreGraphics (SkyLight) calls that window managers use.
/// An app may move its own windows with them. They're looked up at runtime: if macOS drops them, windows just
/// stay on the current desktop.
///
/// A desktop is saved as its position on its display ("Desktop 2"), not as the raw Space ID, which changes
/// when desktops are added or removed. Full-screen windows aren't saved.
@MainActor
enum WindowPlacement {
    struct Desktop: Codable, Equatable {
        /// `Display Identifier` from the window server: a display UUID, or "Main" when displays share Spaces.
        var display: String
        /// 0-based, counting only regular desktops on that display.
        var index: Int
    }

    struct Placement: Codable, Equatable {
        var desktop: Desktop?
        /// Window frame in screen coordinates (origin at the bottom left of the main screen).
        var frame: CGRect?
    }

    private static let enabledKey = "window.restoreDesktops"
    private static let savedKey = "window.placements"

    /// Settings ▸ General ▸ "Reopen profile windows where they were".
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private final class WeakWindow { weak var window: NSWindow?; init(_ w: NSWindow) { window = w } }
    private static var windows: [UUID: WeakWindow] = [:]
    /// Profiles whose window comes back at launch: the first window and the ones that were open at quit.
    /// Each goes back to its desktop once.
    private static var toRestore: Set<UUID>?
    private static var saved: [String: Placement] = {
        guard let data = UserDefaults.standard.data(forKey: savedKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Placement].self, from: data)) ?? [:]
    }()
    private static var installed = false

    /// Called when a window shows `profileID`. `restore` is false when a window switches to another profile:
    /// it stays where it is, at its size.
    static func attach(_ window: NSWindow, profileID: UUID, restore: Bool) {
        if toRestore == nil {
            // The first window of the launch. The saved ones follow within moments.
            toRestore = Set(WorkspacePersistence.windowsToReopen).union([profileID])
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { toRestore = [] }
        }
        installIfNeeded()
        for (id, ref) in windows where ref.window == nil || ref.window === window { windows[id] = nil }
        windows[profileID] = WeakWindow(window)
        let atLaunch = toRestore?.remove(profileID) != nil
        guard restore, isEnabled, let placement = saved[profileID.uuidString] else { return }
        // After SwiftUI has applied its shared autosaved frame, and once the window is on screen (it has to be,
        // to change desktops).
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            if let frame = placement.frame { setFrame(frame, of: window) }
            if atLaunch, let desktop = placement.desktop { move(window, to: desktop) }
        }
    }

    /// Note each window's desktop and frame. Runs every few seconds, and when a window moves or resizes or
    /// the desktop changes.
    static func record() {
        var changed = false
        for (id, ref) in windows {
            guard let window = ref.window, window.isVisible, !window.isMiniaturized,
                  !window.styleMask.contains(.fullScreen) else { continue }
            var placement = saved[id.uuidString] ?? Placement()
            if let desktop = desktop(of: window) { placement.desktop = desktop }
            placement.frame = window.frame
            if saved[id.uuidString] != placement {
                saved[id.uuidString] = placement
                changed = true
            }
        }
        if changed, let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: savedKey)
        }
    }

    private static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        let timer = Timer(timeInterval: 3, repeats: true) { _ in MainActor.assumeIsolated { record() } }
        RunLoop.main.add(timer, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { record() } }
        for name in [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow,
                          windows.values.contains(where: { $0.window === window }) else { return }
                    record()
                }
            }
        }
    }

    /// Apply a saved frame, unless the screen it was on is gone: then the window keeps the frame it opened with.
    private static func setFrame(_ frame: CGRect, of window: NSWindow) {
        guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) else { return }
        // Keep at least the window's minimum size (the frame may be from before a minimum went up).
        var frame = frame
        frame.size.width = max(frame.width, window.minSize.width)
        frame.size.height = max(frame.height, window.minSize.height)
        window.setFrame(frame, display: true)
    }

    // MARK: Window server

    private static func desktop(of window: NSWindow) -> Desktop? {
        let spaces = SkyLight.spaces(of: window.windowNumber)
        // On every desktop (or none): nothing to remember.
        guard spaces.count == 1, let space = spaces.first else { return nil }
        for display in SkyLight.desktops() {
            if let index = display.spaces.firstIndex(of: space) {
                return Desktop(display: display.id, index: index)
            }
        }
        return nil  // a full-screen space
    }

    private static func move(_ window: NSWindow, to desktop: Desktop) {
        guard window.windowNumber > 0,
              let display = SkyLight.desktops().first(where: { $0.id == desktop.display }),
              desktop.index < display.spaces.count else { return }
        let target = display.spaces[desktop.index]
        guard SkyLight.spaces(of: window.windowNumber) != [target] else { return }
        SkyLight.move(window.windowNumber, to: target)
    }
}

/// The few private window-server calls `WindowPlacement` needs, resolved with `dlsym`.
private enum SkyLight {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias MoveFn = @convention(c) (Int32, CFArray, Int) -> Void

    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    private static let connection = symbol("CGSMainConnectionID", as: ConnectionFn.self)
    private static let copySpaces = symbol("CGSCopySpacesForWindows", as: CopySpacesFn.self)
    private static let copyDisplaySpaces = symbol("CGSCopyManagedDisplaySpaces", as: CopyDisplaySpacesFn.self)
    private static let moveWindows = symbol("CGSMoveWindowsToManagedSpace", as: MoveFn.self)

    /// Spaces the window is on (mask 7: all spaces, current or not).
    static func spaces(of windowNumber: Int) -> [Int] {
        guard let connection, let copySpaces else { return [] }
        return (copySpaces(connection(), 7, [windowNumber] as CFArray)?.takeRetainedValue() as? [Int]) ?? []
    }

    /// Each display with its regular desktops in Mission Control order.
    static func desktops() -> [(id: String, spaces: [Int])] {
        guard let connection, let copyDisplaySpaces,
              let displays = copyDisplaySpaces(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return displays.compactMap { display in
            guard let id = display["Display Identifier"] as? String else { return nil }
            let spaces = (display["Spaces"] as? [[String: Any]] ?? [])
                .filter { ($0["type"] as? Int) == 0 }  // 0 = desktop; full-screen apps have other types
                .compactMap { $0["ManagedSpaceID"] as? Int }
            return (id, spaces)
        }
    }

    static func move(_ windowNumber: Int, to space: Int) {
        guard let connection, let moveWindows else { return }
        moveWindows(connection(), [windowNumber] as CFArray, space)
    }
}

/// Hands the hosting `NSWindow` to `onWindow` once the view is in a window.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { AccessorView(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        let onWindow: (NSWindow) -> Void
        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
