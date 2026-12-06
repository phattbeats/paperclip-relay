import SwiftUI

// Answering an agent's questions on an issue thread.
//
// This sheet used to live in `DecisionCardsView`, a legacy surface. The
// reader's queue card and the issue reader both present it, so it survives
// the legacy deletions as its own file.

///
/// The interaction carries the questions; the answers go back through
/// `POST /api/issues/{id}/interactions/{interactionId}/respond`, which the
/// board validates against the interaction's own question set.
struct InteractionQuestionsSheet: View {
    let interactionID: String
    let issueID: String
    let onDone: () async -> Void

    @EnvironmentObject private var session: SessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var interaction: Interaction?
    @State private var loading = true
    @State private var sending = false
    @State private var errorMessage: String?
    @State private var selected: [String: [String]] = [:]
    @State private var typed: [String: String] = [:]
    @State private var custom: [String: String] = [:]
    @State private var summary = ""

    private let service = BoardService()

    var body: some View {
        NavigationView {
            Form {
                if loading {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    }
                } else if let interaction {
                    ForEach(interaction.answerableQuestions()) { question in
                        Section {
                            questionBody(question)
                        } header: {
                            Text(question.prompt)
                                .font(.subheadline.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                    Section("Summary (optional)") {
                        TextField("Summary", text: $summary, axis: .vertical)
                            .lineLimit(2...5)
                    }
                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundColor(.red)
                        }
                    }
                } else {
                    Section {
                        Text(errorMessage ?? "The interaction could not be loaded.")
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("Answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Send") {
                        Task { await send() }
                    }
                    .disabled(sending || interaction == nil || !canSend)
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await load() }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func questionBody(_ question: AnswerableQuestion) -> some View {
        if question.isText {
            TextField("Your answer", text: typedBinding(question.id), axis: .vertical)
                .lineLimit(3...8)
        } else {
            ForEach(question.options) { option in
                Button {
                    toggle(option.id, for: question)
                } label: {
                    HStack {
                        Image(systemName: isSelected(option.id, in: question)
                              ? "checkmark.circle.fill"
                              : "circle")
                            .foregroundColor(isSelected(option.id, in: question) ? Color.accentColor : .secondary)
                        Text(option.label)
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            if question.allowsCustomAnswer {
                TextField("Other", text: customBinding(question.id), axis: .vertical)
                    .lineLimit(1...4)
            }
        }
    }

    private var canSend: Bool {
        guard let interaction else { return false }
        for question in interaction.answerableQuestions() {
            if question.isText {
                let text = typed[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if question.isRequired && text.isEmpty { return false }
                continue
            }
            let chosen = selected[question.id] ?? []
            let customText = custom[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if question.isRequired && chosen.isEmpty && customText.isEmpty { return false }
        }
        return true
    }

    private func isSelected(_ optionID: String, in question: AnswerableQuestion) -> Bool {
        (selected[question.id] ?? []).contains(optionID)
    }

    private func toggle(_ optionID: String, for question: AnswerableQuestion) {
        var chosen = selected[question.id] ?? []
        if question.isMultiSelect {
            if let index = chosen.firstIndex(of: optionID) {
                chosen.remove(at: index)
            } else {
                chosen.append(optionID)
            }
        } else {
            chosen = chosen.contains(optionID) ? [] : [optionID]
        }
        selected[question.id] = chosen
        // A single-select answer and a custom answer cannot both be sent.
        if chosen.count == 1 { custom[question.id] = "" }
    }

    private func typedBinding(_ questionID: String) -> Binding<String> {
        Binding(get: { typed[questionID] ?? "" }, set: { typed[questionID] = $0 })
    }

    private func customBinding(_ questionID: String) -> Binding<String> {
        Binding(get: { custom[questionID] ?? "" }, set: { custom[questionID] = $0 })
    }

    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let all = try await service.interactions(issueId: issueID, auth: session.credentials)
            // Only the interaction that was asked for. Falling back to
            // another one on the same issue would put an answer on the
            // board for a question nobody tapped.
            interaction = all.first { $0.id == interactionID }
            if interaction == nil {
                errorMessage = "That question is no longer on the issue."
            }
        } catch {
            errorMessage = (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
        }
        loading = false
    }

    private func send() async {
        guard let interaction else { return }
        sending = true
        defer { sending = false }
        var answers: [InteractionAnswer] = []
        for question in interaction.answerableQuestions() {
            if question.isText {
                let text = typed[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty else { continue }
                answers.append(InteractionAnswer(questionID: question.id,
                                                  optionIDs: [],
                                                  otherText: text))
            } else {
                let chosen = selected[question.id] ?? []
                let customText = custom[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !chosen.isEmpty || !customText.isEmpty else { continue }
                answers.append(InteractionAnswer(questionID: question.id,
                                                  optionIDs: chosen,
                                                  otherText: customText.isEmpty ? nil : customText))
            }
        }
        do {
            try await service.respondToInteraction(issueId: issueID,
                                                   interactionId: interaction.id,
                                                   answers: answers,
                                                   summary: summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                                       ? nil
                                                       : summary,
                                                   auth: session.credentials)
            dismiss()
            await onDone()
        } catch {
            errorMessage = (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
        }
    }
}
