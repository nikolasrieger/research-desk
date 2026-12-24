import SwiftUI

struct ClaudeQuestion: Identifiable {
    struct Choice: Identifiable {
        let label: String
        let detail: String
        var id: String { label }
    }

    let id: Int
    let prompt: String
    let multiple: Bool
    let choices: [Choice]

    static func decode(_ input: [String: Any]) -> [Self] {
        (input["questions"] as? [[String: Any]] ?? []).enumerated().compactMap { index, item in
            guard let prompt = item["question"] as? String, !prompt.isEmpty else { return nil }
            var seen = Set<String>()
            let choices = (item["options"] as? [[String: Any]] ?? []).compactMap { option -> Choice? in
                guard let label = option["label"] as? String, !label.isEmpty, seen.insert(label).inserted else { return nil }
                return Choice(label: label, detail: option["description"] as? String ?? "")
            }
            return Self(id: index, prompt: prompt, multiple: item["multiSelect"] as? Bool == true, choices: choices)
        }
    }
}

struct ClaudeQuestionCard: View {
    let questions: [ClaudeQuestion]
    let submit: ([String: String]) -> Void
    let cancel: () -> Void
    @State private var selections: [Int: Set<String>] = [:]
    @State private var custom: [Int: String] = [:]

    private func answer(_ question: ClaudeQuestion) -> String {
        let chosen = selections[question.id] ?? []
        let text = custom[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        if !question.multiple && !text.isEmpty { return text }
        return (question.choices.map(\.label).filter { chosen.contains($0) } + (text.isEmpty ? [] : [text])).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 7) {
                    Text(question.prompt).font(DeskTypography.controlLabel).fixedSize(horizontal: false, vertical: true)
                    ForEach(question.choices) { choice in
                        let selected = selections[question.id]?.contains(choice.label) == true
                        Button {
                            if question.multiple {
                                if selected { selections[question.id]?.remove(choice.label) }
                                else { selections[question.id, default: []].insert(choice.label) }
                            } else {
                                selections[question.id] = [choice.label]
                                custom[question.id] = ""
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: selected ? (question.multiple ? "checkmark.square.fill" : "largecircle.fill.circle") : (question.multiple ? "square" : "circle"))
                                    .foregroundStyle(selected ? DeskStyle.controlTint : DeskStyle.muted)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(choice.label).font(DeskTypography.controlLabel)
                                    if !choice.detail.isEmpty {
                                        Text(choice.detail).font(DeskTypography.caption).foregroundStyle(DeskStyle.muted)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    TextField("Other answer", text: Binding(
                        get: { custom[question.id, default: ""] },
                        set: { value in
                            custom[question.id] = value
                            if !question.multiple && !value.isEmpty { selections[question.id] = [] }
                        }
                    )).textFieldStyle(DeskFieldStyle())
                }
            }
            HStack {
                Button("Skip", action: cancel).buttonStyle(DeskButtonStyle(compact: true))
                Spacer(minLength: 0)
                Button("Send answers") {
                    var answers: [String: String] = [:]
                    for question in questions { answers[question.prompt] = answer(question) }
                    submit(answers)
                }.buttonStyle(DeskButtonStyle(prominent: true, compact: true))
                    .disabled(questions.contains { answer($0).isEmpty })
            }
        }.padding(12).background(DeskStyle.raised, in: RoundedRectangle(cornerRadius: DeskRadius.control))
    }
}
