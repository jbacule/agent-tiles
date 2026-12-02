import SwiftUI

extension View {
    /// The "Remove worktree?" confirmation for `removal`, and an alert when git refuses.
    /// Used by the sidebar's session rows and the agents panel's Worktrees tab.
    func worktreeRemovalDialog(_ removal: Binding<WorktreeRemoval?>, onRemoved: @escaping () -> Void = {}) -> some View {
        modifier(WorktreeRemovalDialog(removal: removal, onRemoved: onRemoved))
    }
}

private struct WorktreeRemovalDialog: ViewModifier {
    @Binding var removal: WorktreeRemoval?
    let onRemoved: () -> Void
    @Environment(AppStore.self) private var store
    @State private var removalError: String?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(removal.map { "Remove worktree “\($0.name)”?" } ?? "",
                                isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                                presenting: removal) { r in
                Button(r.hasChanges ? "Discard Changes and Remove" : "Remove Worktree", role: .destructive) {
                    Task {
                        switch await store.removeWorktree(r) {
                        case .success: onRemoved()
                        case .failure(let f): removalError = f.message
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                Text(r.message)
            }
            .alert("Couldn’t remove the worktree",
                   isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(removalError ?? "")
            }
    }
}

extension WorktreeRemoval {
    /// What removing it does, for the confirmation.
    var message: String {
        var parts = ["Deletes \(path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))."]
        if hasChanges { parts.append("It has uncommitted changes, which will be lost.") }
        if let branch { parts.append("The branch “\(branch)” and its commits are kept.") }
        if sessionCount > 0 {
            parts.append(sessionCount == 1 ? "Its session leaves the list." : "Its \(sessionCount) sessions leave the list.")
        }
        if openTerminals > 0 {
            parts.append(openTerminals == 1 ? "Its open terminal will be closed." : "Its \(openTerminals) open terminals will be closed.")
        }
        return parts.joined(separator: " ")
    }
}
