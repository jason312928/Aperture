import SwiftUI

struct ReasoningControl: View {
    let chat: ChatStore

    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette
    @State private var showOptions = false

    var body: some View {
        let settings = chat.modelSettings
        let available = settings.map { !$0.efforts.isEmpty || $0.budget != nil } ?? false
        let title = language.text("推理强度", "Reasoning effort", "推論の強さ")
        let choice = chat.reasoningSelection ?? ReasoningSelection()
        let value = available ? choice.title(in: language) : language.text("模型无可调档位", "No adjustable levels", "調整できる強度がありません")
        Button { showOptions.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .medium))
                if available {
                    Text(choice.title(in: language)).lineLimit(1)
                    Image(systemName: "chevron.up").font(.system(size: 8, weight: .semibold))
                }
            }
            .foregroundStyle(available && choice != ReasoningSelection() ? palette.tint : palette.ink)
            .frame(height: WorkspaceChrome.controlSize)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!available || chat.isGenerating)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .help("\(title) · \(value)")
        .popover(isPresented: $showOptions, arrowEdge: .bottom) {
            if let settings {
                ReasoningOptions(settings: settings, selected: choice, title: title) { value in
                    chat.chooseReasoning(value)
                    showOptions = false
                }
            }
        }
    }
}

private struct ReasoningOptions: View {
    let settings: ModelSettings
    let selected: ReasoningSelection
    let title: String
    let choose: (ReasoningSelection) -> Void

    @Environment(\.apertureLanguage) private var language
    @AperturePalette private var palette
    @State private var budgetText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .apertureFont(12, weight: .semibold)
                .foregroundStyle(Appearance.muted)
                .padding(.horizontal, 7).padding(.bottom, 3)
            option(ReasoningSelection())
            ForEach(settings.efforts, id: \.self) { effort in option(ReasoningSelection(effort: effort)) }
            if let budget = settings.budget {
                Divider().padding(.vertical, 4)
                customBudget(budget)
            }
        }
        .foregroundStyle(Appearance.ink)
        .frame(width: 190)
        .padding(8)
    }

    private func option(_ value: ReasoningSelection) -> some View {
        let active = value == selected
        return Button { choose(value) } label: {
            HStack {
                Text(value.title(in: language))
                Spacer()
                if active { Icon(.check, size: 12).foregroundStyle(palette.accent) }
            }
            .apertureFont(12)
            .padding(.horizontal, 7)
            .frame(minHeight: 25)
            .background(active ? palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(ApertureButtonStyle(radius: 6))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func customBudget(_ budget: ModelSettings.Budget) -> some View {
        let title = language.text("推理预算", "Thinking budget", "思考の上限")
        let tokens = Int(budgetText.trimmed).flatMap { (budget.min...budget.max).contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).apertureFont(12, weight: .medium)
            Text("\(budget.min.formatted())–\(budget.max.formatted()) tokens")
                .apertureFont(11).foregroundStyle(Appearance.muted)
            HStack(spacing: 6) {
                TextField(title, text: $budgetText, prompt: Text("tokens"))
                    .apertureFont(12)
                    .onSubmit { if let tokens { choose(ReasoningSelection(tokens: tokens)) } }
                Button(language.text("应用", "Apply", "適用")) {
                    if let tokens { choose(ReasoningSelection(tokens: tokens)) }
                }
                .controlSize(.small)
                .disabled(tokens == nil)
            }
        }
        .padding(.horizontal, 7).padding(.bottom, 4)
        .onAppear { budgetText = selected.tokens.map(String.init) ?? "" }
    }
}
