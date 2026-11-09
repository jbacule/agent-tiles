import SwiftUI

/// OWNER: agents agent. Counts + 5-hour / weekly usage meters.
struct StatusBarView: View {
    var body: some View {
        HStack { Text("Status").font(Theme.monoSmall).foregroundStyle(Theme.muted); Spacer() }
            .padding(.horizontal, 12).frame(height: 26).background(Theme.panel)
    }
}
