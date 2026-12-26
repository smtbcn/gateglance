import SwiftUI

/// "Bilgileri yapıştır" kutusu (sunucu ve VPN pencereleri). Metin tek hamlede yapışınca model ayrıştırır ve kutuyu boşaltır;
/// elle yazılan metin Return ile işlenir. Pano kendiliğinden okunmaz; yapıştırmayı kullanıcı yapar.
struct PasteBox: View {
    @Binding var text: String
    var prompt = "Bilgiyi buraya yapıştırın (⌘V): IP, kullanıcı ve şifre ya da ssh komutu"
    var submit: () -> Void

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt), axis: .vertical)
            .font(.body13)
            .lineLimit(4...4)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .groupSurface()
            .onSubmit(submit)
            .accessibilityLabel("Yapıştırma kutusu")
    }
}
