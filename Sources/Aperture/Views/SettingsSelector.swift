import SwiftUI

struct SettingsSelector<Option: Hashable>: View {
    let label: String
    let value: String
    let options: [Option]
    var selected: Option?
    let title: (Option) -> String
    let choose: (Option) -> Void

    @Binding var expanded: Bool
    @FocusState private var focusedOption: Option?

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                Text(value).lineLimit(1)
                Spacer(minLength: 0)
                Icon(.chevronDown, size: 13).foregroundStyle(Appearance.muted)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: SettingsFieldStyle.height, maxHeight: SettingsFieldStyle.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SettingsFieldStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .help(value)
        .popover(isPresented: $expanded, arrowEdge: .bottom) { choices }
    }

    private var choices: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(options, id: \.self) { option in
                        Button { pick(option) } label: {
                            HStack(spacing: 8) {
                                Text(title(option)).lineLimit(2)
                                Spacer(minLength: 0)
                                if option == selected { Icon(.check, size: 13) }
                            }
                            .font(.system(size: 13))
                            .padding(.horizontal, 9)
                            .frame(minHeight: 31, alignment: .leading)
                        }
                        .buttonStyle(ApertureButtonStyle(radius: 6))
                        .focusable()
                        .focused($focusedOption, equals: option)
                        .accessibilityAddTraits(option == selected ? [.isSelected] : [])
                    }
                }
                .padding(5)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 258, height: min(250, CGFloat(options.count * 32 + 10)))
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard !options.isEmpty else { return .ignored }
                let offset = press.key == .downArrow ? 1 : -1
                let index = focusedOption.flatMap { options.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
                focusedOption = options[(index + offset + options.count) % options.count]
                return .handled
            }
            .onKeyPress(.return) {
                guard let focusedOption else { return .ignored }
                pick(focusedOption)
                return .handled
            }
            .onChange(of: focusedOption) { _, option in
                if let option { scroll.scrollTo(option) }
            }
            .onAppear {
                if let initial = selected ?? options.first {
                    scroll.scrollTo(initial)
                    DispatchQueue.main.async { focusedOption = initial }
                }
            }
        }
    }

    private func pick(_ option: Option) {
        expanded = false
        choose(option)
    }
}

struct SettingsFieldStyle: ViewModifier {
    static let height: CGFloat = 36

    func body(content: Content) -> some View {
        content
            .background(Appearance.canvas, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Appearance.line).allowsHitTesting(false)
            }
    }
}
