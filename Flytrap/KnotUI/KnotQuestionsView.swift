import AppKit
import KnotCore
import SwiftUI

/// Follow-up questioning view (`grilling` state) with collapsible original input
/// and Tab-navigable answer inputs (auto-focusing the first field).
struct KnotQuestionsView: View {
    let context: GrillingContext
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var settings: KnotSettingsStore

    @State private var isOriginalExpanded = false
    @FocusState private var focusedIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            originalInputSection

            Text(settings.t(.grillingTitle))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.primary)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(context.questions.enumerated()), id: \.element.id) { index, question in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(verbatim: "\(index + 1).")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.purple)
                                Text(question.prompt)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            TextField(
                                settings.t(.answerPlaceholder),
                                text: answerBinding(at: index)
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        focusedIndex == index
                                            ? Color.purple
                                            : Color(nsColor: .separatorColor),
                                        lineWidth: 1
                                    )
                            )
                            .focused($focusedIndex, equals: index)
                            .onSubmit {
                                if index + 1 < context.questions.count {
                                    focusedIndex = index + 1
                                } else {
                                    controller.send(.submitAnswers)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 280)

            actionRow
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .onAppear {
            if !context.questions.isEmpty {
                DispatchQueue.main.async {
                    focusedIndex = 0
                }
            }
        }
        .onChange(of: context.round) { _, _ in
            if !context.questions.isEmpty {
                DispatchQueue.main.async {
                    focusedIndex = 0
                }
            }
        }
    }

    private var originalInputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isOriginalExpanded.toggle()
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: isOriginalExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text(settings.t(.originalInput))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                    if !isOriginalExpanded {
                        Text(context.rawInput.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOriginalExpanded {
                ScrollView {
                    Text(context.rawInput)
                        .font(.system(size: 12))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 84)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button(action: { controller.send(.backToInput) }) {
                Text(settings.t(.backToInput))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Spacer()

            Button(action: { controller.send(.skipGrilling) }) {
                HStack(spacing: 4) {
                    Text(settings.t(.skipGrilling))
                        .font(.system(size: 11.5, weight: .medium))
                    Text(verbatim: "⌘K")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Button(action: { controller.send(.submitAnswers) }) {
                HStack(spacing: 4) {
                    Text(settings.t(.submitAnswers))
                        .font(.system(size: 12, weight: .semibold))
                    Text(verbatim: "⌘↩")
                        .font(.system(size: 10, design: .monospaced))
                        .opacity(0.8)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.purple)
                )
            }
            .buttonStyle(.plain)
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
