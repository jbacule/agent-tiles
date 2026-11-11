import AppKit
import SwiftUI

/// Remembers which desktop (Space) each profile's window is on, and puts the window back there when it opens.
///
/// macOS has no public API to read or set a window's desktop, and its own window restoration doesn't save
/// anything on this setup, so this uses the private CoreGraphics (SkyLight) calls that window managers use.
/// An app may move its own windows with them. They're looked up at runtime: if macOS drops them, this does nothing.
///
/// A desktop is saved as its position on its display ("Desktop 2"), not as the raw Space ID, which changes
/// when desktops are added or removed. Full-screen spaces aren't saved.
@MainActor
enum WindowDesktops {
    struct Desktop: Codable, Equatable {
        /// `Display Identifier` from the window server: a display UUID, or "Main" when displays share Spaces.
        var display: String
        /// 0-based, counting only regular desktops on that display.
        var index: Int
    }

    private static let enabledKey = "window.restoreDesktops"
    private static let savedKey = "window.desktops"

    /// Settings ▸ General ▸ "Reopen profile windows on their desktop".
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private final class WeakWindow { weak var window: NSWindow?; init(_ w: NSWindow) { window = w } }
    private static var windows: [UUID: WeakWindow] = [:]
    /// Profiles whose window comes back at launch: the first window and the ones that were open at quit.
    /// Each is moved once. Windows you open later (New Window, ⌥-click a profile) open where you are.
    private static var toRestore: Set<UUID>?
    private static var saved: [String: Desktop] = {
        guard let data = UserDefaults.standard.data(forKey: savedKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Desktop].self, from: data)) ?? [:]
    }()
    private static var installed = false

    /// Called when a window shows `profileID`. `restore` is false when a window switches to another profile:
    /// it stays where it is.
    static func attach(_ window: NSWindow, profileID: UUID, restore: Bool) {
        if toRestore == nil {
            // The first window of the launch. The saved ones follow within moments.
            toRestore = Set(WorkspacePersistence.windowsToReopen).union([profileID])
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { toRestore = [] }
        }
        installIfNeeded()
        for (id, ref) in windows where ref.window == nil || ref.window === window { windows[id] = nil }
        windows[profileID] = WeakWindow(window)
        guard restore, toRestore?.remove(profileID) != nil, isEnabled,
              let desktop = saved[profileID.uuidString] else { return }
        // The window has to be on screen before it can move.
        DispatchQueue.main.async { [weak window] in
            if let window { move(window, to: desktop) }
        }
    }

    /// Note each window's current desktop. Runs every few seconds and when the desktop changes.
    static func record() {
        var changed = false
        for (id, ref) in windows {
            guard let window = ref.window, window.isVisible, let desktop = desktop(of: window) else { continue }
            if saved[id.uuidString] != desktop {
                saved[id.uuidString] = desktop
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

/// The few private window-server calls `WindowDesktops` needs, resolved with `dlsym`.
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
