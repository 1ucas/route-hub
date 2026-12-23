import SwiftUI

/// A field with its name on top.
struct LabeledField<Input: View>: View {
    let label: String
    @ViewBuilder let input: Input

    init(_ label: String, @ViewBuilder input: () -> Input) {
        self.label = label
        self.input = input()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).fieldLabelStyle().accessibilityHidden(true)
            input
        }
    }
}

/// A text field on a dark surface, with a violet ring while it has the focus.
struct HubTextField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var isMonospaced = false
    var isSecure = false
    var isMultiline = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let prompt = Text(verbatim: prompt).foregroundStyle(.ink3)
        Group {
            if isSecure {
                SecureField(label, text: $text, prompt: prompt)
            } else {
                TextField(label, text: $text, prompt: prompt, axis: isMultiline ? .vertical : .horizontal)
            }
        }
        .labelsHidden()
        .accessibilityLabel(label)
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .font(.system(size: 12.5, design: isMonospaced ? .monospaced : .default))
        .foregroundStyle(.ink1)
        .focused($isFocused)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.sunken, in: .rect(cornerRadius: Theme.Radius.medium))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .strokeBorder(isFocused ? .violet.opacity(0.6) : .borderMuted)
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: Theme.Radius.medium + 3)
                    .strokeBorder(.violet.opacity(0.16), lineWidth: 3)
                    .padding(-3)
            }
        }
        // The whole surface takes the click, not only the line of text.
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
    }
}

/// A choice between a few options, all in view.
struct SegmentedPicker<Option: Hashable>: View {
    let label: String
    let options: [(option: Option, title: String)]
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.option) { option, title in
                let isSelected = option == selection
                Button { selection = option } label: {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .inkOnBrand : .ink2)
                        .padding(.horizontal, 13)
                        .frame(height: 29)
                        .background {
                            if isSelected { Capsule().fill(LinearGradient.brand(aspect: 3)) }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.sunken, in: .capsule)
        .overlay { Capsule().strokeBorder(.borderSubtle) }
        .fixedSize()
        .animation(Theme.easeOut, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A command, a path or a URL to read, select and copy.
struct CodeLine<Trailing: View>: View {
    let text: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 40)
        .cardSurface(.sunken, radius: Theme.Radius.medium)
    }
}
