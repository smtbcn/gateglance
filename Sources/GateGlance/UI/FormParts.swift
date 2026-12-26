import SwiftUI

/// Pencerelerdeki gruplu düzenin satırları. Gruplar `PanelGroup` ile, satır araları `RowDivider` ile kurulur.

/// Etiket solda, alan sağda; hata ve yardım metni alanın altında tam genişlikte.
/// `stacked`: uzun etiket ya da çok satırlı alan için etiket üstte.
struct FormRow<Field: View>: View {
    let label: String
    var error: String?
    var helper: String?
    var stacked = false
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if stacked {
                Text(label).font(.system(size: 13))
                field.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(label)
                        .font(.system(size: 13))
                        .frame(width: 112, alignment: .leading)
                    field.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let error {
                Label {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                .font(.system(size: 12))
                .accessibilityLabel("Hata: \(error)")
            } else if let helper {
                Text(helper)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Anahtarlı ayar satırı; isteğe bağlı altında tek cümle.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13))
                Spacer(minLength: 8)
                Toggle(title, isOn: $isOn)
                    .toggleStyle(.switch)
                    .tint(.green)
                    .labelsHidden()
            }
            if let message {
                Label {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.system(size: 12))
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }
}

/// Ad solda, değer sağda (yalnız gösterim).
struct ValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(Color.secondaryText)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// "Gelişmiş" gibi açılıp kapanan grup. Başlık satırı düğmedir (klavye ve VoiceOver erişimli).
struct AdvancedGroup<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isOpen.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(title).font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.secondaryText)
                .frame(minHeight: Metrics.minTarget)
                .padding(.leading, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Açık" : "Kapalı")
            .accessibilityHint(isOpen ? "Gelişmiş alanları gizler" : "Gelişmiş alanları gösterir")
            if isOpen { GroupCard { content } }
        }
        .quickAnimation(reduceMotion, value: isOpen)
    }
}
