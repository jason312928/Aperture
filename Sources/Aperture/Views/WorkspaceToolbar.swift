import SwiftUI

enum WorkspaceChrome {
    static let titlebarHeight: CGFloat = 33
    static let rowHeight: CGFloat = 45
    static let controlSize: CGFloat = 34
    static let sidebarInset: CGFloat = 18
}

struct WorkspaceToolbar: View {
    let showSidebar: (() -> Void)?
    let privateSpace: Bool
    let lock: () -> Void

    @Environment(\.apertureLanguage) private var language

    var body: some View {
        HStack {
            if let showSidebar {
                let label = language.text("展开侧栏", "Show sidebar", "サイドバーを表示")
                Button(action: showSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(label)
                .help(label)
                .padding(.leading, 73)
            }
            if privateSpace {
                PrivateSpaceStatus()
                    .padding(.leading, showSidebar == nil ? 18 : 0)
                Spacer(minLength: 0)
                Button(action: lock) {
                    Label(language.text("锁定", "Lock", "ロック"), systemImage: "lock")
                        .apertureFont(12, weight: .medium)
                        .padding(.horizontal, 7).frame(height: 27)
                }
                .buttonStyle(ApertureButtonStyle())
                .padding(.trailing, 16)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: WorkspaceChrome.titlebarHeight)
        .padding(.bottom, 10)
        .background { WindowDragArea().accessibilityHidden(true) }
    }
}
