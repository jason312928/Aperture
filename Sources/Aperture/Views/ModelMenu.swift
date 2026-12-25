import SwiftUI

struct ModelMenu: View {
    @AperturePalette private var palette
    @Environment(\.apertureLanguage) private var language
    let profiles: [Profile]
    let selection: Selection?
    let maxHeight: CGFloat
    let choose: (Selection) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var highlighted: Selection?
    @FocusState private var focused: Bool

    private struct ConnectionGroup: Identifiable {
        let profile: Profile
        let brands: [ModelGroup]

        var id: String { profile.id }
        var showsBrands: Bool { brands.count != 1 || brands.first?.name != profile.name }
    }

    private var groups: [ConnectionGroup] {
        let terms = ModelIDs.searchTerms(query)
        return profiles.compactMap { profile in
            let modelTerms = terms.filter { !profile.name.localizedCaseInsensitiveContains($0) }
            let brands = ModelGroup.groups(for: profile.models, fallback: profile.name, terms: modelTerms)
            return brands.isEmpty ? nil : ConnectionGroup(profile: profile, brands: brands)
        }
    }

    var body: some View {
        let groups = groups
        let options = groups.flatMap { group in
            group.brands.flatMap(\.models).map { Selection(profileId: group.id, model: $0) }
        }
        let headersHeight = groups.reduce(0) { height, group in
            height + (showsConnection(group) ? 30 : 0) + (group.showsBrands ? 23 * group.brands.count : 0)
        }
        let active = highlighted ?? options.first { $0 == selection } ?? options.first

        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Icon(.search, size: 16).foregroundStyle(Appearance.muted)
                TextField(language.text("搜索模型", "Search models", "モデルを検索"), text: $query)
                    .textFieldStyle(.plain)
                    .apertureFont(13)
                    .focused($focused)
                    .onChange(of: query) { _, _ in highlighted = nil }
                    .onSubmit { if let active { choose(active) } }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !options.isEmpty else { return .ignored }
                        let current = active.flatMap { options.firstIndex(of: $0) } ?? 0
                        let offset = key.key == .downArrow ? 1 : -1
                        highlighted = options[(current + offset + options.count) % options.count]
                        return .handled
                    }
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .background(Appearance.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Appearance.line) }

            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if options.isEmpty {
                            Text(language.text("未找到模型", "No models found", "モデルが見つかりません")).foregroundStyle(Appearance.muted)
                                .apertureFont(13).padding(9)
                        }
                        ForEach(groups) { group in
                            if showsConnection(group) {
                                heading(group.profile.name, height: 30)
                            }
                            ForEach(group.brands) { brand in
                                if group.showsBrands {
                                    heading(brand.name, height: 23)
                                }
                                ForEach(brand.models, id: \.self) { model in
                                    let option = Selection(profileId: group.id, model: model)
                                    modelRow(option, active: option == active)
                                }
                            }
                        }
                    }
                }
                .frame(height: min(maxHeight - 55, CGFloat(options.isEmpty ? 34 : options.count * 34 + headersHeight)))
                .onChange(of: active) { _, item in
                    if let item { scroll.scrollTo(item) }
                }
                .onAppear { if let active { scroll.scrollTo(active) } }
            }
        }
        .padding(8)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func showsConnection(_ group: ConnectionGroup) -> Bool {
        profiles.count > 1 || !group.showsBrands
    }

    private func heading(_ name: String, height: CGFloat) -> some View {
        Text(name)
            .apertureFont(11, weight: .semibold)
            .foregroundStyle(Appearance.muted)
            .padding(.horizontal, 9)
            .frame(height: height - 3, alignment: .bottomLeading)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func modelRow(_ option: Selection, active: Bool) -> some View {
        Button { choose(option) } label: {
            HStack(spacing: 8) {
                Text(option.model).lineLimit(2)
                Spacer(minLength: 0)
                if option == selection {
                    Icon(.check, size: 16)
                        .foregroundStyle(palette.style.accent == .aperture ? Appearance.ink : palette.accent)
                }
            }
            .apertureFont(13)
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .contentShape(Rectangle())
            .background(active ? (palette.style.accent == .aperture ? Appearance.selected : palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .id(option)
        .onHover { if $0 { highlighted = option } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.115), value: active)
        .accessibilityAddTraits(option == selection ? [.isSelected] : [])
    }
}
