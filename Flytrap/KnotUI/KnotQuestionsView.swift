import AppKit
import KnotCore
import SwiftUI

/// Follow-up questioning view (`grilling` state): compact original input header
/// and theme-styled answer inputs with Return-to-next and Backspace-to-return support.
struct KnotQuestionsView: View {
    let context: GrillingContext
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var settings: KnotSettingsStore
    /// Optional forced highlight index for static offscreen gallery rendering.
    var forcedHighlightIndex: Int? = nil

    @Environment(\.knotTheme) private var theme
    @FocusState private var focusedIndex: Int?

    private var activeIndex: Int {
        if let forced = forcedHighlightIndex {
            return forced
        }
        return focusedIndex ?? controller.grillingFocusedIndex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top single-line original input reference
            HStack(spacing: 8) {
                Text(settings.t(.labelOriginalShort))
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.text2)
                    .fixedSize()
                Text(context.rawInput.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }

            // Question list
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(context.questions.enumerated()), id: \.element.id) { index, question in
                        questionRow(index: index, question: question)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            guard forcedHighlightIndex == nil, !context.questions.isEmpty else { return }
            controller.grillingFocusedIndex = 0
            DispatchQueue.main.async {
                focusedIndex = 0
            }
        }
        .onChange(of: context.round) { _, _ in
            guard forcedHighlightIndex == nil, !context.questions.isEmpty else { return }
            controller.grillingFocusedIndex = 0
            DispatchQueue.main.async {
                focusedIndex = 0
            }
        }
        .onChange(of: focusedIndex) { _, newValue in
            if let idx = newValue {
                controller.grillingFocusedIndex = idx
            }
        }
        .onChange(of: controller.grillingAdvanceSignal) { _, _ in
            advanceFromCurrentQuestion()
        }
    }

    private func questionRow(index: Int, question: GrillQuestion) -> some View {
        let isFocused = (activeIndex == index)
        let answerText = context.answers.indices.contains(index) ? context.answers[index] : ""
        let questionAttachments = context.attachments.filter { $0.questionID == question.id }
        let isUnreached = index > activeIndex
            && answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && questionAttachments.isEmpty

        return VStack(alignment: .leading, spacing: 6) {
            Text(question.prompt)
                .font(.system(size: 14, weight: isFocused ? .semibold : .regular))
                .foregroundColor(isUnreached ? theme.text2 : theme.text)
                .fixedSize(horizontal: false, vertical: true)

            themedAnswerField(index: index, isFocused: isFocused)

            KnotAttachmentStrip(
                attachments: questionAttachments,
                rootURL: settings.rootDirectoryURL,
                removeHelp: settings.t(.removeAttachmentHelp),
                onRemove: { controller.send(.removeAttachment($0)) }
            )
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func themedAnswerField(index: Int, isFocused: Bool) -> some View {
        let field = TextField(
            settings.t(.answerPlaceholder),
            text: answerBinding(at: index)
        )
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .foregroundColor(theme.text)
        .tint(theme.accent)
        .focused($focusedIndex, equals: index)
        .onSubmit {
            advance(from: index)
        }

        switch theme.inputStyle {
        case .underlineAccent:
            field
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(isFocused ? theme.accent : theme.line)
                        .frame(height: isFocused ? 1.5 : 1)
                }

        case .underlinePrimary:
            field
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(isFocused ? theme.text : theme.line)
                        .frame(height: isFocused ? 1.5 : 1)
                }

        case .systemBox:
            field
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isFocused ? theme.accent : theme.line,
                            lineWidth: isFocused ? 1 : 0.5
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .stroke(theme.accent.opacity(isFocused ? 0.25 : 0), lineWidth: 3)
                        .padding(-1.5)
                )
                .padding(2)
        }
    }

    private func advanceFromCurrentQuestion() {
        advance(from: activeIndex)
    }

    private func advance(from index: Int) {
        if index + 1 < context.questions.count {
            let next = index + 1
            controller.grillingFocusedIndex = next
            focusedIndex = next
        } else {
            controller.send(.submitAnswers)
        }
    }

    private func answerBinding(at index: Int) -> Binding<String> {
        Binding(
            get: {
                guard context.answers.indices.contains(index) else { return "" }
                return context.answers[index]
            },
            set: { newValue in
                controller.send(.updateAnswer(index: index, text: newValue))
            }
        )
    }
}
