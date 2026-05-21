#if canImport(AppKit)
import AppKit
import Foundation

@MainActor
public final class WorkspaceObserver {
    public private(set) var lastActiveBundleID: String?
    public private(set) var lastActiveName: String?
    private var observer: NSObjectProtocol?
    private let onChange: @MainActor (String?, String?) -> Void

    public init(onChange: @escaping @MainActor (String?, String?) -> Void) {
        self.onChange = onChange
        self.lastActiveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        self.lastActiveName = NSWorkspace.shared.frontmostApplication?.localizedName
    }

    public func start() {
        let center = NSWorkspace.shared.notificationCenter
        observer = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in
                guard let self else { return }
                self.lastActiveBundleID = app.bundleIdentifier
                self.lastActiveName = app.localizedName
                self.onChange(app.bundleIdentifier, app.localizedName)
            }
        }
    }

    public func stop() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
#endif
