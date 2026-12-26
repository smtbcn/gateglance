import AppKit
import Combine
import GateGlanceCore
import SwiftUI

/// Panelin sağ sütununda gösterilen ekran. Formların modelleri `PanelNavigator` üzerinde durur.
enum PanelRoute: Equatable {
    /// Seçili öğe yok: ilk açılış ekranı ya da (VPN ve sunucu yokken) durum kartı.
    case empty
    case vpn(UUID)
    case server(UUID)
    case profileEditor
    case serverEditor
    case importer
    case settings

    var isDetail: Bool {
        switch self {
        case .empty, .vpn, .server: return true
        default: return false
        }
    }

    var isForm: Bool {
        switch self {
        case .profileEditor, .serverEditor, .importer: return true
        default: return false
        }
    }
}

/// Panelin içinde, tüm içeriğin üstünde çıkan soru kartı (NSAlert ve confirmationDialog yerine).
/// Vurgulu düğme ve Return her zaman güvenli seçenektir (`cancelTitle`); `confirm` yıkıcı ya da geri alınmaz eylemdir.
struct PanelQuestion: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var confirmTitle: String
    var cancelTitle: String
    var isDestructive: Bool
    /// Onay eylemi. Hata metni dönerse kart açık kalır ve metni gösterir; nil dönerse kart kapanır.
    var confirm: @MainActor () async -> String?
}

/// Panelin gezinmesi ve formların yaşam döngüsü: hangi ekran açık, hangi form modeli canlı, kaydedilmemiş yazı var mı,
/// soru kartı açık mı. Panel penceresi (`PanelController`) yalnız kapanma isteğini ve kapanışı bildirir.
///
/// Kurallar: aynı anda en çok bir form modeli yaşar. Formdan her çıkışta (kaydet, vazgeç, geri, soldan geçiş) eski modelin
/// sırları temizlenir. Eskiyen modelin gecikmiş `close()` çağrısı kimlik karşılaştırmasıyla yok sayılır.
@MainActor
final class PanelNavigator: ObservableObject {
    let vpn: VPNModel
    let ssh: SSHModel

    @Published private(set) var route: PanelRoute = .empty
    @Published private(set) var question: PanelQuestion?
    @Published private(set) var questionBusy = false
    @Published private(set) var questionError: String?
    @Published private(set) var profileEditor: ProfileEditorModel?
    @Published private(set) var serverEditor: SSHEditorModel?
    @Published private(set) var importer: SSHImportModel?
    /// Son seçili ayrıntı ekranı; formdan ya da ayarlardan çıkınca buraya dönülür.
    private(set) var selection: PanelRoute = .empty

    /// Kapanma isteği onaylandı (ya da sorulacak bir şey yok): paneli kapatır.
    var closePanel: () -> Void = {}
    /// Özel anahtar dosyası seçici (panele sayfa olarak bağlanır). Anlık görüntü ve testlerde hiç çağrılmaz.
    var pickKeyFile: (URL?) async -> URL? = { _ in nil }
    /// Panonun metni; yalnız "Yapıştır" düğmesi çağırır.
    var readPasteboard: () -> String? = { NSPasteboard.general.string(forType: .string) }
    /// Ayarlar ekranı açılırken (oturum açılışı durumunu yenilemek için).
    var settingsOpened: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }

    private var cancellables = Set<AnyCancellable>()

    init(vpn: VPNModel, ssh: SSHModel) {
        self.vpn = vpn
        self.ssh = ssh
        // Listeler değişince (kayıt, silme, yeniden yükleme) seçili öğenin hâlâ var olduğu denetlenir.
        Publishers.CombineLatest(vpn.$entries, ssh.$entries)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcile() }
            .store(in: &cancellables)
        reconcile()
    }

    // MARK: Türetilmiş

    /// Soldan seçili görünen VPN: ayrıntısı açık olan ya da düzenlenen (yeni profil hiçbirini seçmez).
    var highlightedVPN: UUID? {
        switch route {
        case .vpn(let id): return id
        case .profileEditor: return profileEditor.flatMap { $0.isNew ? nil : $0.id }
        default: return nil
        }
    }

    var highlightedServer: UUID? {
        switch route {
        case .server(let id): return id
        case .serverEditor: return serverEditor.flatMap { $0.isNew ? nil : $0.id }
        default: return nil
        }
    }

    /// Başlık çubuğundaki ekran adı.
    var title: String {
        switch route {
        case .empty: return "GateGlance"
        case .vpn(let id): return vpn.entry(id)?.profile.name ?? "VPN"
        case .server(let id): return ssh.entry(id)?.server.alias ?? "Sunucu"
        case .profileEditor: return profileEditor?.title ?? "Profil"
        case .serverEditor: return serverEditor?.title ?? "Sunucu"
        case .importer: return "Sunucuları içe aktar"
        case .settings: return "Ayarlar"
        }
    }

    /// Alt ekranlarda (formlar, içe aktarma, ayarlar) başlık çubuğunda "Geri" görünür.
    var showsBack: Bool { route.isForm || route == .settings }

    /// Açık formda kaydedilmemiş yazı var mı.
    var hasUnsavedForm: Bool {
        switch route {
        case .profileEditor: return profileEditor?.hasUnsavedChanges ?? false
        case .serverEditor: return serverEditor?.hasUnsavedChanges ?? false
        case .importer: return importer?.hasUnsavedChanges ?? false
        default: return false
        }
    }

    /// Panel bir işin ortasında mı: kaydedilmemiş yazı, süren kayıt/tarama, sonuç adımı ya da açık soru.
    /// Sunucu anahtarı değişince bu doluysa ekran bölünmez.
    var isEngaged: Bool {
        question != nil || hasUnsavedForm || (profileEditor?.saving ?? false)
            || (serverEditor?.hasWorkInProgress ?? false) || (importer?.hasWorkInProgress ?? false)
    }

    /// Panel sonuç adımında kapanırsa deneme sonuçları silinmesin diye korunacak sunucular.
    var resultIDsToKeep: Set<UUID> {
        var ids = Set<UUID>()
        if let editor = serverEditor, editor.step == .result, let id = editor.savedID { ids.insert(id) }
        if let importer, importer.step == .result { ids.formUnion(importer.addedIDs) }
        return ids
    }

    /// Kart ve boş ekranın ortak eylemleri.
    var actions: PanelActions {
        PanelActions(
            editProfile: { [weak self] id in self?.showProfileEditor(for: id) },
            editServer: { [weak self] id in self?.showServerEditor(for: id) },
            importServers: { [weak self] in self?.showImporter() },
            testServer: { [weak self] id in self?.ssh.tryConnection(id) },
            openSettings: { [weak self] in self?.showSettings() },
            quit: { [weak self] in self?.quit() }
        )
    }

    // MARK: Seçim

    /// İlk açılışta gösterilecek öğe: kartın gösterdiği VPN, yoksa ilk sunucu; hiçbiri yoksa nil.
    var firstRoute: PanelRoute? {
        if let entry = vpn.cardEntry { return .vpn(entry.id) }
        if let server = ssh.entries.first { return .server(server.id) }
        return nil
    }

    private func exists(_ target: PanelRoute) -> Bool {
        switch target {
        case .vpn(let id): return vpn.entry(id) != nil
        case .server(let id): return ssh.entry(id) != nil
        case .empty: return firstRoute == nil
        default: return false
        }
    }

    /// Formdan çıkınca gidilecek ayrıntı: tercih edilen öğe varsa o, yoksa son seçim, yoksa kalan ilk öğe, yoksa boş ekran.
    private func detailAfterLeaving(preferring preferred: PanelRoute?) -> PanelRoute {
        if let preferred, exists(preferred) { return preferred }
        if selection != .empty, exists(selection) { return selection }
        return firstRoute ?? .empty
    }

    private func show(detail target: PanelRoute) {
        route = target
        selection = target
    }

    /// Listeler değişti: seçili öğe kaybolduysa kalan ilk öğeye ya da boş ekrana geçilir; hiçbiri seçili değilken öğe
    /// gelirse ilki seçilir. Açık form ve ayarlar yerinde kalır.
    func reconcile() {
        switch route {
        case .vpn(let id):
            if vpn.entry(id) == nil { show(detail: firstRoute ?? .empty) }
        case .server(let id):
            if ssh.entry(id) == nil { show(detail: firstRoute ?? .empty) }
        case .empty:
            if let first = firstRoute { show(detail: first) }
        default:
            if selection != .empty, !exists(selection) { selection = firstRoute ?? .empty }
        }
    }

    /// Soldan bir satır seçilir (tıklama).
    func select(_ target: PanelRoute) {
        guard target.isDetail, question == nil, route != target, exists(target) else { return }
        confirmLeaving(.leave) { [self] in
            discardForms()
            show(detail: target)
        }
    }

    /// Anahtara basınca: kaydedilmemiş form yoksa sağda o VPN açılır; varsa ekran bölünmez, soru sorulmaz.
    func selectIfNoUnsavedForm(_ target: PanelRoute) {
        guard !hasUnsavedForm, question == nil else { return }
        select(target)
    }

    // MARK: Ekranlar

    func showProfileEditor(for id: UUID?) {
        guard question == nil else { return }
        if let editor = profileEditor, route == .profileEditor, editor.isNew == (id == nil), id == nil || editor.id == id { return }
        confirmLeaving(.leave) { [self] in
            discardForms()
            if let id, vpn.entry(id) != nil { selection = .vpn(id) }
            profileEditor = makeProfileEditor(for: id)
            route = .profileEditor
        }
    }

    /// `scanHostKey`: sunucunun anahtarı değişti; form açılınca parmak izi adımı hemen başlar ("Yeniden al" yolu).
    /// Açık formda bir tarama ya da onay sürüyorsa ona dokunulmaz.
    func showServerEditor(for id: UUID?, scanHostKey: Bool = false) {
        guard question == nil else { return }
        if let editor = serverEditor, route == .serverEditor, editor.step != .result, editor.isNew == (id == nil), id == nil || editor.id == id {
            if scanHostKey, !editor.isNew, editor.step == .form, editor.scan == .idle { editor.rescanFromForm() }
            return
        }
        confirmLeaving(.leave) { [self] in
            discardForms()
            if let id, ssh.entry(id) != nil { selection = .server(id) }
            let model = makeServerEditor(for: id)
            serverEditor = model
            route = .serverEditor
            if scanHostKey, !model.isNew { model.rescanFromForm() }
        }
    }

    /// "Sunucuları içe aktar" ekranı. ~/.ssh yalnız bu ekran açılınca okunur.
    func showImporter() {
        guard question == nil else { return }
        if route == .importer, importer != nil { return }
        confirmLeaving(.leave) { [self] in
            discardForms()
            importer = makeImporter()
            route = .importer
        }
    }

    func showSettings() {
        guard question == nil, route != .settings else { return }
        confirmLeaving(.leave) { [self] in
            discardForms()
            route = .settings
            settingsOpened()
        }
    }

    /// Başlıktaki "Geri". Parmak izi adımında taramayı iptal eder; yeni sunucunun boş formunda seçim adımına döner;
    /// diğerlerinde ekrandan çıkar (kaydedilmemiş yazı varsa sorar).
    func back() {
        guard question == nil, route.isForm || route == .settings else { return }
        if route == .serverEditor, let editor = serverEditor {
            if editor.step == .fingerprint {
                editor.cancelScan()
                return
            }
            if editor.isNew, editor.step == .form, !editor.hasUnsavedChanges {
                editor.backToChoose()
                return
            }
        }
        confirmLeaving(.leave) { [self] in
            discardForms()
            show(detail: detailAfterLeaving(preferring: nil))
        }
    }

    // MARK: Kapanma

    /// Esc: soru açıksa soruyu iptal eder; yoksa kapatma isteği.
    func handleEscape() {
        if question != nil {
            dismissQuestion()
        } else {
            requestClose()
        }
    }

    /// Esc ve menü simgesi: kaydedilmemiş form varsa sorar, yoksa paneli kapatır. Açık bir soru varsa yerini alır.
    func requestClose() {
        guard !questionBusy else { return }
        question = nil
        questionError = nil
        confirmLeaving(.close) { [self] in closePanel() }
    }

    /// Panel gerçekten kapanırken (her yoldan): aktif formun sırları temizlenir, soru atılır. Ekran ve model kalır;
    /// yeniden açılınca son ekranda devam edilir.
    func panelDidClose() {
        profileEditor?.clearSecrets()
        serverEditor?.clearSecrets()
        importer?.clearSecrets()
        question = nil
        questionBusy = false
        questionError = nil
    }

    // MARK: Soru kartı

    func ask(_ question: PanelQuestion) {
        questionBusy = false
        questionError = nil
        self.question = question
    }

    func dismissQuestion() {
        guard !questionBusy else { return }
        question = nil
        questionError = nil
    }

    /// Kartın onay düğmesi. Eylem hata metni dönerse kart açık kalır ve metni gösterir.
    func confirmQuestion() async {
        guard let current = question, !questionBusy else { return }
        questionBusy = true
        questionError = nil
        let error = await current.confirm()
        questionBusy = false
        if let error {
            questionError = error
        } else if question?.id == current.id {
            question = nil
        }
    }

    private enum Departure { case close, leave }

    /// Açık formda kaydedilmemiş yazı varsa önce sorar. Onaylanırsa: kapanışta model atılıp kayıttan taze kurulur
    /// (yeniden açılınca yazılanlar geri gelmez), ekran değişiminde model atılır; sonra `proceed` çalışır.
    private func confirmLeaving(_ departure: Departure, proceed: @escaping @MainActor () -> Void) {
        guard hasUnsavedForm else {
            proceed()
            return
        }
        let closing = departure == .close
        ask(PanelQuestion(
            title: "Kaydedilmemiş değişiklikler var",
            message: closing ? "Kaydetmeden kapatırsanız yazdıklarınız silinir." : "Kaydetmeden çıkarsanız yazdıklarınız silinir.",
            confirmTitle: closing ? "Kaydetmeden kapat" : "Kaydetmeden çık",
            cancelTitle: "Düzenlemeye dön",
            isDestructive: true
        ) { [weak self] in
            if closing { self?.rebuildFormFresh() } else { self?.discardForms() }
            proceed()
            return nil
        })
    }

    // MARK: Silme soruları

    func askDeleteProfile(_ id: UUID) {
        guard question == nil, let entry = vpn.entry(id) else { return }
        ask(PanelQuestion(
            title: "“\(entry.profile.name)” silinsin mi?",
            message: "Kayıtlı şifre de silinir. Bu işlem geri alınamaz.",
            confirmTitle: "Sil", cancelTitle: "Vazgeç", isDestructive: true
        ) { [weak self] in
            guard let self else { return nil }
            do {
                try await vpn.delete(id)
            } catch let error as VPNServiceError {
                return error.message
            } catch {
                return "Silinemedi."
            }
            reconcile()
            return nil
        })
    }

    func askDeleteServer(_ id: UUID) {
        guard question == nil, let entry = ssh.entry(id) else { return }
        ask(PanelQuestion(
            title: "“\(entry.server.alias)” silinsin mi?",
            message: Self.serverDeleteMessage(alias: entry.server.alias),
            confirmTitle: "Sil", cancelTitle: "Vazgeç", isDestructive: true
        ) { [weak self] in
            guard let self else { return nil }
            do {
                try await ssh.delete(id)
            } catch {
                return SSHPresentation.failureText(error, action: .delete)
            }
            reconcile()
            return nil
        })
    }

    private static func serverDeleteMessage(alias: String) -> String {
        "Kayıtlı şifre ve anahtar da silinir; terminalde “\(SSHPresentation.exampleCommand(alias: alias))” çalışmaz. Bu işlem geri alınamaz."
    }

    /// Formdaki "Sil…": silme başarılıysa form kendi `close()` çağrısıyla kapanır.
    private func askDelete(profile model: ProfileEditorModel) {
        guard question == nil, profileEditor === model else { return }
        let name = vpn.entry(model.id)?.profile.name ?? model.draft.name
        ask(PanelQuestion(
            title: "“\(name)” silinsin mi?",
            message: "Kayıtlı şifre de silinir. Bu işlem geri alınamaz.",
            confirmTitle: "Sil", cancelTitle: "Vazgeç", isDestructive: true
        ) { await model.confirmDelete() })
    }

    private func askDelete(server model: SSHEditorModel) {
        guard question == nil, serverEditor === model else { return }
        let alias = model.form.alias
        ask(PanelQuestion(
            title: "“\(alias)” silinsin mi?",
            message: Self.serverDeleteMessage(alias: alias),
            confirmTitle: "Sil", cancelTitle: "Vazgeç", isDestructive: true
        ) { await model.confirmDelete() })
    }

    // MARK: Form modelleri

    private func makeProfileEditor(for id: UUID?) -> ProfileEditorModel {
        let model = ProfileEditorModel(vpn: vpn, entry: vpn.entry(id))
        model.close = { [weak self, weak model] in
            guard let self, let model else { return }
            profileFormClosed(model)
        }
        model.askDelete = { [weak self, weak model] in
            guard let self, let model else { return }
            askDelete(profile: model)
        }
        return model
    }

    private func makeServerEditor(for id: UUID?) -> SSHEditorModel {
        let choices = vpn.entries.map { SSHEditorModel.VPNChoice(id: $0.id, name: $0.profile.name) }
        let model = SSHEditorModel(ssh: ssh, entry: ssh.entry(id), vpnProfiles: choices)
        model.pickKeyFile = { [weak self] directory in await self?.pickKeyFile(directory) }
        model.readPasteboard = { [weak self] in self?.readPasteboard() }
        model.openImport = { [weak self] in self?.showImporter() }
        model.close = { [weak self, weak model] in
            guard let self, let model else { return }
            serverFormClosed(model)
        }
        model.askDelete = { [weak self, weak model] in
            guard let self, let model else { return }
            askDelete(server: model)
        }
        return model
    }

    private func makeImporter() -> SSHImportModel {
        wire(SSHImportModel(ssh: ssh))
    }

    private func wire(_ model: SSHImportModel) -> SSHImportModel {
        model.close = { [weak self, weak model] in
            guard let self, let model else { return }
            importerClosed(model)
        }
        return model
    }

    /// Hazır kurulmuş bir içe aktarma modelini ekrana alır (anlık görüntü ve testler; ~/.ssh okunmaz).
    func showPreparedImporter(_ model: SSHImportModel) {
        discardForms()
        importer = wire(model)
        route = .importer
    }

    /// Kayıt, silme ya da "Vazgeç": kaydedilen öğenin ayrıntısına, silinmişse kalan ilk öğeye ya da boş ekrana dönülür.
    /// Eskiyen modelin gecikmiş çağrısı (kayıt sürerken çıkılmışsa) yeni ekranı kapatmasın diye kimlik denetlenir.
    private func profileFormClosed(_ model: ProfileEditorModel) {
        guard profileEditor === model else { return }
        discardForms()
        show(detail: detailAfterLeaving(preferring: .vpn(model.id)))
    }

    private func serverFormClosed(_ model: SSHEditorModel) {
        guard serverEditor === model else { return }
        discardForms()
        show(detail: detailAfterLeaving(preferring: .server(model.id)))
    }

    private func importerClosed(_ model: SSHImportModel) {
        guard importer === model else { return }
        let added = model.addedIDs.first
        discardForms()
        show(detail: detailAfterLeaving(preferring: added.map { .server($0) }))
    }

    /// Açık formu bırakır: modelin sırları temizlenir, model atılır.
    private func discardForms() {
        profileEditor?.clearSecrets()
        serverEditor?.clearSecrets()
        importer?.clearSecrets()
        profileEditor = nil
        serverEditor = nil
        importer = nil
    }

    /// "Kaydetmeden kapat": aynı ekran için kayıttan taze model kurulur; yazılanlar yeniden açılışta geri gelmez.
    private func rebuildFormFresh() {
        switch route {
        case .profileEditor:
            guard let old = profileEditor else { return }
            old.clearSecrets()
            profileEditor = makeProfileEditor(for: old.isNew ? nil : old.id)
        case .serverEditor:
            guard let old = serverEditor else { return }
            old.clearSecrets()
            serverEditor = makeServerEditor(for: old.isNew ? nil : old.id)
        case .importer:
            importer?.clearSecrets()
            importer = makeImporter()
        default:
            break
        }
    }
}
