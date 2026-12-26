import SwiftUI

// Sunucu ekranlarının (ekle, içe aktar, sonuç) ortak parçaları.

extension View {
    /// Giriş alanı: görünür yüzey ve ince kenar. Alanın kendi çerçevesi kapalıdır (`.plain`).
    func inputBox() -> some View {
        padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).fill(Color.canvas))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Color.controlBorder, lineWidth: 1))
    }
}

/// Etiket solda sabit genişlikte, alan sağda; tüm değerler aynı hizada başlar. Alt satırda hata, "Kontrol edin" ya da yardım.
struct FieldRow<Field: View>: View {
    let label: String
    var error: String?
    var helper: String?
    var check = false
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                Text(label).font(.body13).frame(width: 112, alignment: .leading)
                field.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error {
                Label {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.toneDanger)
                }
                .font(.caption12)
                .padding(.leading, 124)
                .accessibilityLabel("Hata: \(error)")
            } else if check {
                CheckHint().padding(.leading, 124)
            } else if let helper {
                Text(helper)
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 124)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Yapıştırılan değerde ayrıştırıcı emin değilse: kehribar simge ve "Kontrol edin".
struct CheckHint: View {
    var body: some View {
        Label {
            Text("Kontrol edin").foregroundStyle(Color.secondaryText)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.toneWarning)
        }
        .font(.caption12)
        .accessibilityLabel("Kontrol edin: bu değer tahmin edildi")
    }
}

/// Ana düğme. Kapalıyken yazısı okunur kalır (soluk yeşil yerine nötr yüzey ve ikincil metin).
struct MainButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        if enabled {
            PrimaryButton(title: title, action: action)
        } else {
            Text(title)
                .font(ButtonSize.large.font)
                .foregroundStyle(Color.secondaryText)
                .padding(.horizontal, ButtonSize.large.padding)
                .frame(minHeight: ButtonSize.large.height)
                .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(Color.primary.opacity(0.08)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue("Kapalı")
                .accessibilityAddTraits(.isButton)
        }
    }
}

/// "Yeni anahtarı onayla" gibi dikkat gerektiren ikincil düğme: uyarı simgeli, nötr yüzeyli.
struct WarningButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.toneWarning).accessibilityHidden(true)
                Text(title)
            }
        }
        .buttonStyle(SecondaryButtonStyle(size: .large))
    }
}
