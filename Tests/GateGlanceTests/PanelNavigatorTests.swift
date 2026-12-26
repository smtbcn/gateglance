import AppKit
import GateGlanceCore
import XCTest
@testable import GateGlance

/// `PanelNavigator`: hangi ekran açık, kaydedilmemiş form sorusu, silme soruları, sırların temizliği, eskiyen `close()`,
/// kaybolan seçili öğe ve kapanıp açılınca son ekran. Hizmetler bellekte çalışan taklitlerdir; pencere açılmaz.
@MainActor
final class PanelNavigatorTests: XCTestCase {
    private struct Fixture {
        let navigator: PanelNavigator
        let vpn: VPNModel
        let ssh: SSHModel
        let profiles: [VPNProfile]
        let servers: [SSHServer]
        let closed: Counter
    }

    private final class Counter {
        var value = 0
    }

    /// İki VPN profili ve üç sunucu (biri Şifreli) yüklenmiş gezgin. Gezgin yüklemeden sonra kurulur; ilk ekran hazırdır.
    private func makeFixture(vpnCount: Int = 2, serverCount: Int = 3) async -> Fixture {
        let profiles = (0..<vpnCount).map {
            VPNProfile(name: "VPN \($0 + 1)", host: "vpn\($0 + 1).example.com", username: "deneme")
        }
        let servers = (0..<serverCount).map { index in
            SSHServer(
                alias: "sunucu\(index + 1)", host: "sunucu\(index + 1).example.com", username: "deneme",
                mode: index == 1 ? .prompt : .passwordless, hostKeys: [PreviewSSHSamples.ed25519]
            )
        }
        let vpn = VPNModel(service: FakeVPNService(scenario: .success, timings: .zero, seed: profiles.map { ($0, Secret("deneme")) }))
        let ssh = SSHModel(
            servers: FakeSSHServerService(seed: servers.map { .init(server: $0, password: Secret("deneme")) }),
            sessions: PreviewSSHSessionService()
        )
        await vpn.reload()
        await ssh.reload()
        let navigator = PanelNavigator(vpn: vpn, ssh: ssh)
        let closed = Counter()
        navigator.closePanel = { closed.value += 1 }
        return Fixture(navigator: navigator, vpn: vpn, ssh: ssh, profiles: profiles, servers: servers, closed: closed)
    }

    // MARK: Açılış

    func testOpensOnHomeWhateverIsLoaded() async {
        for (vpnCount, serverCount) in [(2, 3), (0, 3), (2, 0), (0, 0)] {
            let f = await makeFixture(vpnCount: vpnCount, serverCount: serverCount)
            XCTAssertEqual(f.navigator.route, .home, "vpn=\(vpnCount) sunucu=\(serverCount)")
            XCTAssertEqual(f.navigator.firstRoute, .home)
            XCTAssertTrue(f.navigator.highlightsHome)
            XCTAssertNil(f.navigator.highlightedVPN)
            XCTAssertNil(f.navigator.highlightedServer)
            XCTAssertEqual(f.navigator.title, "Ana sayfa")
        }
    }

    func testHomeRowSelectionAndBackToHome() async {
        let f = await makeFixture()
        f.navigator.select(.server(f.servers[0].id))
        XCTAssertFalse(f.navigator.highlightsHome)
        f.navigator.select(.home)
        XCTAssertEqual(f.navigator.route, .home)
        XCTAssertTrue(f.navigator.highlightsHome)
    }

    func testRowSelectionShowsDetailAndHighlight() async {
        let f = await makeFixture()
        f.navigator.select(.server(f.servers[1].id))
        XCTAssertEqual(f.navigator.route, .server(f.servers[1].id))
        XCTAssertEqual(f.navigator.highlightedServer, f.servers[1].id)
        XCTAssertNil(f.navigator.highlightedVPN)
        f.navigator.select(.vpn(f.profiles[1].id))
        XCTAssertEqual(f.navigator.highlightedVPN, f.profiles[1].id)
        XCTAssertNil(f.navigator.highlightedServer)
    }

    // MARK: Kaydedilmemiş form sorusu

    func testCleanFormClosesWithoutQuestion() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.requestClose()
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(f.closed.value, 1)
    }

    func testUnsavedFormAsksBeforeClosing() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.navigator.requestClose()
        let question = f.navigator.question
        XCTAssertEqual(question?.title, "Kaydedilmemiş değişiklikler var")
        XCTAssertEqual(question?.message, "Kaydetmeden kapatırsanız yazdıklarınız silinir.")
        XCTAssertEqual(question?.confirmTitle, "Kaydetmeden kapat")
        XCTAssertEqual(question?.cancelTitle, "Düzenlemeye dön")
        XCTAssertEqual(question?.isDestructive, true)
        XCTAssertEqual(f.closed.value, 0, "soru açıkken panel kapanmaz")
    }

    func testReturningToEditingKeepsFormAndText() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        let model = f.navigator.profileEditor
        f.navigator.requestClose()
        f.navigator.dismissQuestion()
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(f.closed.value, 0)
        XCTAssertEqual(f.navigator.route, .profileEditor)
        XCTAssertTrue(f.navigator.profileEditor === model)
        XCTAssertEqual(f.navigator.profileEditor?.draft.name, "Yarım")
    }

    func testConfirmingCloseDiscardsTextAndKeepsScreen() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.navigator.profileEditor?.password = "gizli"
        let old = f.navigator.profileEditor
        f.navigator.requestClose()
        await f.navigator.confirmQuestion()
        XCTAssertEqual(f.closed.value, 1)
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(old?.password, "", "eski modelin şifresi silinir")
        XCTAssertEqual(f.navigator.route, .profileEditor, "yeniden açılınca aynı ekran")
        XCTAssertFalse(f.navigator.profileEditor === old)
        XCTAssertEqual(f.navigator.profileEditor?.draft.name, "")
        XCTAssertFalse(f.navigator.hasUnsavedForm)
    }

    func testEscapeCancelsQuestionBeforeClosing() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.navigator.handleEscape()
        XCTAssertNotNil(f.navigator.question)
        f.navigator.handleEscape()
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(f.closed.value, 0)
        XCTAssertEqual(f.navigator.profileEditor?.draft.name, "Yarım")
        // Soru yokken Esc yine sorar (kapatma isteği).
        f.navigator.handleEscape()
        XCTAssertNotNil(f.navigator.question)
    }

    func testEscapeOnDetailClosesPanel() async {
        let f = await makeFixture()
        f.navigator.handleEscape()
        XCTAssertEqual(f.closed.value, 1)
    }

    func testIconClickWhileQuestionOpenKeepsAsking() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.form.host = "baska.example.com"
        f.navigator.requestClose()
        f.navigator.requestClose()
        XCTAssertNotNil(f.navigator.question)
        XCTAssertEqual(f.closed.value, 0)
    }

    func testLeavingDirtyFormForAnotherRowAsksAndDiscardsOnConfirm() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.password = "yeni-sifre"
        let old = f.navigator.serverEditor
        f.navigator.select(.vpn(f.profiles[1].id))
        XCTAssertEqual(f.navigator.question?.message, "Kaydetmeden çıkarsanız yazdıklarınız silinir.")
        XCTAssertEqual(f.navigator.question?.confirmTitle, "Kaydetmeden çık")
        XCTAssertEqual(f.navigator.route, .serverEditor, "onaya kadar yerinde")
        await f.navigator.confirmQuestion()
        XCTAssertEqual(f.navigator.route, .vpn(f.profiles[1].id))
        XCTAssertNil(f.navigator.serverEditor)
        XCTAssertEqual(old?.password, "")
        XCTAssertEqual(f.closed.value, 0)
    }

    func testSettingsButtonAsksWhenFormIsDirtyAndOpensWhenClean() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.showSettings()
        XCTAssertEqual(f.navigator.route, .settings, "temiz form sormadan terk edilir")
        XCTAssertNil(f.navigator.profileEditor)

        f.navigator.back()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.navigator.showSettings()
        XCTAssertNotNil(f.navigator.question)
        XCTAssertEqual(f.navigator.route, .profileEditor)
    }

    func testSwitchPressDoesNotChangeRoute() async {
        // Soldaki anahtar yalnız `vpn.setOn` çağırır; ekranı değiştirmez (form açıkken de, ayrıntı açıkken de).
        let f = await makeFixture()
        f.vpn.setOn(true, for: f.profiles[1].id)
        XCTAssertEqual(f.navigator.route, .home)
        f.navigator.select(.server(f.servers[0].id))
        f.vpn.setOn(true, for: f.profiles[0].id)
        XCTAssertEqual(f.navigator.route, .server(f.servers[0].id))
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.vpn.setOn(true, for: f.profiles[1].id)
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(f.navigator.route, .profileEditor)
        f.vpn.disconnect()
    }

    func testRowSelectionIgnoredWhileQuestionOpen() async {
        let f = await makeFixture()
        f.navigator.askDeleteServer(f.servers[0].id)
        let route = f.navigator.route
        f.navigator.select(.server(f.servers[1].id))
        f.navigator.showSettings()
        f.navigator.showProfileEditor(for: nil)
        XCTAssertEqual(f.navigator.route, route)
    }

    // MARK: Geri

    func testBackFromNewServerFormReturnsToChooseStep() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: nil)
        f.navigator.serverEditor?.startManually()
        XCTAssertEqual(f.navigator.serverEditor?.step, .form)
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertEqual(f.navigator.serverEditor?.step, .choose)
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .home, "seçim adımında Geri ekrandan çıkar")
    }

    func testBackFromFingerprintStepCancelsScanOnly() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.step = .fingerprint
        f.navigator.serverEditor?.scan = .scanning
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertEqual(f.navigator.serverEditor?.step, .form)
        XCTAssertEqual(f.navigator.serverEditor?.scan, .idle)
    }

    func testCancelAfterLeavingGoesToItemDetail() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: f.profiles[1].id)
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .vpn(f.profiles[1].id))
    }

    // MARK: Sırlar

    func testPanelCloseClearsEverySecretButKeepsScreen() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: nil)
        f.navigator.serverEditor?.startManually()
        f.navigator.serverEditor?.password = "gizli"
        f.navigator.serverEditor?.passphrase = "parola"
        let model = f.navigator.serverEditor
        f.navigator.panelDidClose()
        XCTAssertEqual(model?.password, "")
        XCTAssertEqual(model?.passphrase, "")
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertTrue(f.navigator.serverEditor === model)
        XCTAssertNil(f.navigator.question)
    }

    func testPanelCloseClearsProfilePasswordAndDropsQuestion() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: f.profiles[0].id)
        f.navigator.profileEditor?.password = "gizli"
        let model = f.navigator.profileEditor
        f.navigator.requestClose()
        XCTAssertNotNil(f.navigator.question)
        f.navigator.panelDidClose()
        XCTAssertEqual(model?.password, "")
        XCTAssertNil(f.navigator.question, "kapanışta açık soru atılır")
    }

    func testLeavingFormClearsOldSecrets() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: nil)
        f.navigator.serverEditor?.startManually()
        f.navigator.serverEditor?.password = "gizli"
        let old = f.navigator.serverEditor
        f.navigator.serverEditor?.step = .choose
        f.navigator.back()
        XCTAssertNil(f.navigator.question)
        XCTAssertEqual(old?.password, "")
        XCTAssertNil(f.navigator.serverEditor)
    }

    // MARK: Eskiyen close

    func testStaleCloseOfDiscardedFormDoesNotAffectNewScreen() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        let stale = f.navigator.profileEditor?.close
        XCTAssertNotNil(stale)
        f.navigator.back()
        f.navigator.showServerEditor(for: f.servers[0].id)
        let current = f.navigator.serverEditor
        stale?()
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertTrue(f.navigator.serverEditor === current)

        // Aynı ekranın yeniden kurulan formunda da eski modelin çağrısı yok sayılır.
        f.navigator.serverEditor?.form.host = "baska.example.com"
        let old = f.navigator.serverEditor
        let oldClose = old?.close
        f.navigator.requestClose()
        await f.navigator.confirmQuestion()
        XCTAssertFalse(f.navigator.serverEditor === old)
        let rebuilt = f.navigator.serverEditor
        oldClose?()
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertTrue(f.navigator.serverEditor === rebuilt)
    }

    func testFormClosedAfterSaveShowsSavedItem() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: f.profiles[1].id)
        f.navigator.profileEditor?.close()
        XCTAssertEqual(f.navigator.route, .vpn(f.profiles[1].id))
        f.navigator.showServerEditor(for: f.servers[2].id)
        f.navigator.serverEditor?.close()
        XCTAssertEqual(f.navigator.route, .server(f.servers[2].id))
    }

    func testOpenEditorRightAfterCloseKeepsNewScreen() async {
        // `vpn.openEditor` hemen ardından `done()` çağıran akış: yeni ekran kapanmamalı.
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        let first = f.navigator.serverEditor
        f.navigator.showProfileEditor(for: f.profiles[0].id)
        first?.close()
        XCTAssertEqual(f.navigator.route, .profileEditor)
    }

    // MARK: Silme

    func testDeleteProfileQuestionThenFallsBackToFirstRemaining() async {
        let f = await makeFixture()
        f.navigator.select(.vpn(f.profiles[1].id))
        f.navigator.askDeleteProfile(f.profiles[1].id)
        XCTAssertEqual(f.navigator.question?.confirmTitle, "Sil")
        XCTAssertEqual(f.navigator.question?.cancelTitle, "Vazgeç")
        XCTAssertEqual(f.navigator.question?.isDestructive, true)
        await f.navigator.confirmQuestion()
        XCTAssertNil(f.navigator.question)
        XCTAssertNil(f.vpn.entry(f.profiles[1].id))
        XCTAssertEqual(f.navigator.route, .home, "silinen kayıttan sonra yedek hedef ana sayfa")
    }

    func testDeleteCancelKeepsItem() async {
        let f = await makeFixture()
        f.navigator.askDeleteServer(f.servers[0].id)
        f.navigator.dismissQuestion()
        XCTAssertNotNil(f.ssh.entry(f.servers[0].id))
    }

    func testDeletingLastServerAndVPNEndsOnHome() async {
        let f = await makeFixture(vpnCount: 1, serverCount: 1)
        f.navigator.select(.server(f.servers[0].id))
        f.navigator.askDeleteServer(f.servers[0].id)
        await f.navigator.confirmQuestion()
        XCTAssertEqual(f.navigator.route, .home)
        f.navigator.select(.vpn(f.profiles[0].id))
        f.navigator.askDeleteProfile(f.profiles[0].id)
        await f.navigator.confirmQuestion()
        XCTAssertEqual(f.navigator.route, .home)
        XCTAssertTrue(f.vpn.entries.isEmpty && f.ssh.entries.isEmpty)
    }

    func testDeleteFromFormGoesToFirstRemaining() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.askDelete()
        XCTAssertNotNil(f.navigator.question)
        await f.navigator.confirmQuestion()
        XCTAssertNil(f.ssh.entry(f.servers[0].id))
        XCTAssertNil(f.navigator.serverEditor)
        XCTAssertEqual(f.navigator.route, .home)
    }

    func testQuestionErrorKeepsCardOpenAndShowsText() async {
        let f = await makeFixture()
        f.navigator.ask(PanelQuestion(
            title: "Deneme", message: "m", confirmTitle: "Sil", cancelTitle: "Vazgeç", isDestructive: true
        ) { "Silinemedi." })
        await f.navigator.confirmQuestion()
        XCTAssertNotNil(f.navigator.question)
        XCTAssertEqual(f.navigator.questionError, "Silinemedi.")
        XCTAssertFalse(f.navigator.questionBusy)
        f.navigator.dismissQuestion()
        XCTAssertNil(f.navigator.question)
        XCTAssertNil(f.navigator.questionError)
    }

    // MARK: Kaybolan öğe

    func testVanishedSelectedItemFallsBackWithoutQuestion() async {
        let f = await makeFixture()
        f.navigator.select(.server(f.servers[2].id))
        try? await f.ssh.delete(f.servers[2].id)
        f.navigator.reconcile()
        XCTAssertEqual(f.navigator.route, .home)

        f.navigator.select(.vpn(f.profiles[1].id))
        try? await f.vpn.delete(f.profiles[1].id)
        f.navigator.reconcile()
        XCTAssertEqual(f.navigator.route, .home)
    }

    func testVanishedItemDoesNotTearDownOpenForm() async {
        let f = await makeFixture()
        f.navigator.select(.server(f.servers[2].id))
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        try? await f.ssh.delete(f.servers[2].id)
        f.navigator.reconcile()
        XCTAssertEqual(f.navigator.route, .profileEditor)
        XCTAssertEqual(f.navigator.profileEditor?.draft.name, "Yarım")
        // Formdan çıkınca silinen öğeye değil, ana sayfaya dönülür.
        f.navigator.profileEditor?.draft.name = ""
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .home)
    }

    // MARK: Sunucu anahtarı değişimi

    func testHostKeyChangeDoesNotSplitBusyPanel() async {
        let f = await makeFixture()
        XCTAssertFalse(f.navigator.isEngaged, "boş panel işin ortasında değil")

        f.navigator.showProfileEditor(for: nil)
        XCTAssertFalse(f.navigator.isEngaged, "temiz form işin ortasında değil")
        f.navigator.profileEditor?.draft.name = "Yarım"
        XCTAssertTrue(f.navigator.isEngaged, "yazı varken bölünmez")
        f.navigator.profileEditor?.draft.name = ""
        f.navigator.back()

        f.navigator.askDeleteServer(f.servers[0].id)
        XCTAssertTrue(f.navigator.isEngaged, "soru açıkken bölünmez")
        f.navigator.dismissQuestion()

        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.step = .fingerprint
        XCTAssertTrue(f.navigator.isEngaged, "parmak izi adımı bölünmez")
        f.navigator.serverEditor?.step = .result
        XCTAssertTrue(f.navigator.isEngaged, "sonuç adımı bölünmez")
    }

    func testHostKeyChangeOpensFormWithScanWhenIdle() async {
        let f = await makeFixture()
        XCTAssertFalse(f.navigator.isEngaged)
        f.navigator.showServerEditor(for: f.servers[0].id, scanHostKey: true)
        XCTAssertEqual(f.navigator.route, .serverEditor)
        XCTAssertEqual(f.navigator.serverEditor?.id, f.servers[0].id)
        XCTAssertEqual(f.navigator.serverEditor?.step, .fingerprint, "tarama parmak izi adımıyla başlar")
        f.navigator.serverEditor?.cancelScan()
    }

    // MARK: Açılış ekranı

    func testReopeningStartsOnHome() async {
        let f = await makeFixture()
        f.navigator.select(.server(f.servers[1].id))
        f.navigator.requestClose()
        XCTAssertEqual(f.closed.value, 1)
        f.navigator.panelDidClose()
        f.navigator.panelWillOpen()
        XCTAssertEqual(f.navigator.route, .home)

        f.navigator.showSettings()
        f.navigator.panelDidClose()
        f.navigator.panelWillOpen()
        XCTAssertEqual(f.navigator.route, .home)
    }

    func testReopeningKeepsUnsavedForm() async {
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        let model = f.navigator.profileEditor
        f.navigator.panelDidClose()
        f.navigator.panelWillOpen()
        XCTAssertEqual(f.navigator.route, .profileEditor)
        XCTAssertTrue(f.navigator.profileEditor === model)
        XCTAssertEqual(f.navigator.profileEditor?.draft.name, "Yarım")
    }

    func testReopeningKeepsResultStepAndOpenQuestion() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: f.servers[0].id)
        f.navigator.serverEditor?.step = .result
        f.navigator.panelDidClose()
        f.navigator.panelWillOpen()
        XCTAssertEqual(f.navigator.route, .serverEditor, "sonuç adımında kalır")
        f.navigator.serverEditor?.step = .form
        f.navigator.back()
        XCTAssertEqual(f.navigator.route, .server(f.servers[0].id), "var olan sunucunun formundan Geri o sunucunun ayrıntısına döner")

        f.navigator.select(.vpn(f.profiles[0].id))
        f.navigator.askDeleteProfile(f.profiles[0].id)
        f.navigator.panelWillOpen()
        XCTAssertNotNil(f.navigator.question)
        XCTAssertEqual(f.navigator.route, .vpn(f.profiles[0].id), "açık soru varken ekran değişmez")
    }

    func testReopeningAfterDiscardedCloseGoesHome() async {
        // "Kaydetmeden kapat": form kayıttan taze kurulur ama temizdir; yeniden açılışta ana sayfadan başlanır.
        let f = await makeFixture()
        f.navigator.showProfileEditor(for: nil)
        f.navigator.profileEditor?.draft.name = "Yarım"
        f.navigator.requestClose()
        await f.navigator.confirmQuestion()
        f.navigator.panelDidClose()
        f.navigator.panelWillOpen()
        XCTAssertEqual(f.navigator.route, .home)
        XCTAssertNil(f.navigator.profileEditor)
    }

    func testResultStepKeepsTryResultsAfterClose() async {
        let f = await makeFixture()
        f.navigator.showServerEditor(for: nil)
        XCTAssertTrue(f.navigator.resultIDsToKeep.isEmpty)
        let importer = SSHImportModel(
            ssh: f.ssh, step: .result,
            rows: [{
                var row = SSHImportModel.Row(
                    candidate: SSHImportCandidate(name: "sunucu1", host: "sunucu1.example.com", user: "deneme"),
                    availability: .added, alias: "sunucu1"
                )
                row.addedID = f.servers[0].id
                return row
            }()]
        )
        f.navigator.showPreparedImporter(importer)
        XCTAssertEqual(f.navigator.resultIDsToKeep, [f.servers[0].id])
    }

    // MARK: Yerleşim

    func testPanelPlacementCentersUnderIconAndClamps() {
        let visible = NSRect(x: 0, y: 59, width: 1920, height: 990)
        let icon = NSRect(x: 1106, y: 1050, width: 34, height: 30)
        let normal = PanelController.frame(anchor: icon, visible: visible)
        XCTAssertEqual(normal.size, Metrics.panelSize)
        XCTAssertEqual(normal.midX, icon.midX, accuracy: 0.5)
        XCTAssertLessThanOrEqual(normal.maxY, icon.minY)

        let edge = PanelController.frame(anchor: NSRect(x: 1890, y: 1050, width: 34, height: 30), visible: visible)
        XCTAssertLessThanOrEqual(edge.maxX, visible.maxX - 8 + 0.5)

        let left = PanelController.frame(anchor: NSRect(x: -5, y: 1050, width: 34, height: 30), visible: visible)
        XCTAssertGreaterThanOrEqual(left.minX, visible.minX + 8 - 0.5)
    }

    func testPanelShrinksOnSmallScreen() {
        let visible = NSRect(x: 0, y: 0, width: 700, height: 480)
        let frame = PanelController.frame(anchor: nil, visible: visible)
        XCTAssertLessThanOrEqual(frame.width, 700 - 16)
        XCTAssertLessThanOrEqual(frame.height, 480 - 16)
        XCTAssertTrue(visible.contains(frame))
    }
}
