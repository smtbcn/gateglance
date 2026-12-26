import GateGlanceCore
import SwiftUI

/// Ana sayfa (sağ bölme, kaydırılabilir, tek sütun): VPN özeti ve canlı trafik, sunucular, son hareketler.
/// Açma anahtarı burada yoktur; tek anahtar soldaki listededir. Hiç VPN ve sunucu yokken ilk açılış içeriği görünür.
struct HomeView: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    @ObservedObject var activity: ActivityModel

    /// Hiç VPN ve sunucu yok, gösterilecek sorun da yok.
    private var isFirstRun: Bool {
        vpn.entries.isEmpty && ssh.entries.isEmpty && ssh.loadError == nil && ssh.sessionError == nil
            && vpn.notice == nil && vpn.displayStatus.state == .off
    }

    var body: some View {
        if isFirstRun {
            VStack {
                Spacer(minLength: 0)
                FirstRunView(actions: navigator.actions)
                    .padding(Space.xl)
                Spacer(minLength: 0)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    HomeVPNBlock(navigator: navigator, vpn: vpn)
                    HomeServersBlock(navigator: navigator, vpn: vpn, ssh: ssh, activity: activity)
                    HomeActivityBlock(vpn: vpn, ssh: ssh, activity: activity)
                }
                .padding(Space.l)
            }
        }
    }
}

// MARK: Satır kabuğu

/// Ana sayfadaki tıklanabilir satır: üzerine gelince hafif zemin, klavye odağında ton, sağda ok.
private struct HomeNavRow<Content: View>: View {
    let name: String
    let status: String
    let action: () -> Void
    @ViewBuilder var content: Content

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                content
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Space.m)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.05 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardFocusTone(cornerRadius: Radius.m)
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .accessibilityLabel(name)
        .accessibilityValue(status)
    }
}

// MARK: VPN

private struct HomeVPNBlock: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel

    private var isHelperMissing: Bool {
        if case .failed(.helperMissing) = vpn.displayStatus.state { return true }
        return false
    }

    var body: some View {
        if let entry = vpn.cardEntry {
            profile(entry)
        } else {
            noProfile
        }
    }

    // MARK: Profil var

    private func profile(_ entry: ProfileEntry) -> some View {
        let shown = vpn.displayStatus
        let isExternal = shown.state == .external
        let tone = vpn.cardTone(for: shown, noResponse: vpn.noResponse)
        let name = isExternal ? "Başka VPN açık" : entry.profile.name
        let status = statusText(entry, shown)
        return VStack(alignment: .leading, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 0) {
                HomeNavRow(name: name, status: status, action: { navigator.select(.vpn(entry.id)) }) {
                    StatusDot(tone: tone, size: 10).frame(width: 12)
                    Text(name)
                        .font(.headline15)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Space.s)
                    Text(status)
                        .font(.caption12)
                        .foregroundStyle(tone == .good ? Color.toneGood : Color.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help("VPN ayrıntısını aç")
                if shown.state.isOn {
                    HomeTraffic(vpn: vpn)
                        .padding(.horizontal, Space.m)
                        .padding(.bottom, Space.m)
                        .padding(.top, Space.xs)
                } else if shown.state == .off, entry.hasPassword {
                    Text("Açmak için soldaki anahtarı kullanın.")
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                        .padding(.horizontal, Space.m)
                        .padding(.bottom, Space.m)
                        .padding(.leading, 12 + Space.s)
                }
            }
            .padding(.top, Space.xxs)
            .groupSurface()
            .accessibilityElement(children: .contain)
            // Bağlanıyor, koptu, hata, dışarıdan açık, geçiş onayı ve bildirimler: kartın metni ve eylemleri.
            StatusCard(model: vpn, actions: navigator.actions, subject: entry.id, compact: true)
        }
    }

    private func statusText(_ entry: ProfileEntry, _ shown: TunnelStatus) -> String {
        switch shown.state {
        case .off:
            return entry.hasPassword ? "Kapalı" : "Şifre kayıtlı değil"
        case .on(let since):
            return vpn.noResponse ? "Açık · yanıt yok" : "Açık · " + TrafficFormat.duration(since: since, now: vpn.now)
        case .external:
            return "GateGlance dışında"
        default:
            return vpn.cardText.title
        }
    }

    // MARK: Profil yok

    @ViewBuilder
    private var noProfile: some View {
        if vpn.notice != nil || isHelperMissing {
            StatusCard(model: vpn, actions: navigator.actions, compact: true)
        } else {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("VPN")
                    .font(.headline15)
                    .accessibilityAddTraits(.isHeader)
                Text("Henüz VPN profili yok. Ekleyince soldaki anahtarla açıp kapatırsınız.")
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                SecondaryButton(title: "VPN ekle", systemImage: "plus", size: .regular) { navigator.showProfileEditor(for: nil) }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupSurface()
            .accessibilityElement(children: .contain)
        }
    }
}

// MARK: Trafik

/// Bağlıyken anlık indirme ve yükleme hızı, son bir dakikanın grafiği ve toplam. İlk örnek gelene dek "Ölçülüyor…";
/// sayaç okunamıyorsa tek satır "Trafik okunamadı".
private struct HomeTraffic: View {
    @ObservedObject var vpn: VPNModel

    private var current: TrafficHistory.Point? { vpn.trafficHistory.current }

    var body: some View {
        if vpn.trafficUnreadable {
            Text("Trafik okunamadı")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .top, spacing: Space.l) {
                    speed(.download, value: current?.download)
                    speed(.upload, value: current?.upload)
                }
                if vpn.trafficHistory.points.count >= 2 {
                    TrafficChart(history: vpn.trafficHistory)
                        .frame(height: 52)
                }
                if let traffic = vpn.traffic { totals(traffic) }
            }
        }
    }

    private func speed(_ series: TrafficSeries, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                SeriesMark(series: series)
                Text(series.title)
                    .font(.caption11)
                    .foregroundStyle(Color.secondaryText)
            }
            if let value {
                Text(TrafficFormat.rate(value))
                    .font(.statValue)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text("Ölçülüyor…")
                    .font(.body13)
                    .foregroundStyle(Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.title)
        .accessibilityValue(value.map { TrafficFormat.rate($0) } ?? "Ölçülüyor")
    }

    private func totals(_ traffic: TrafficReading) -> some View {
        HStack(spacing: Space.s) {
            if vpn.trafficHistory.points.count >= 2 {
                Text("Son 1 dk")
                    .accessibilityHidden(true)
            }
            Spacer(minLength: Space.s)
            Text("Toplam")
            Text("↓ \(TrafficFormat.bytes(traffic.received))")
            Text("↑ \(TrafficFormat.bytes(traffic.sent))")
        }
        .font(.caption12.monospacedDigit())
        .foregroundStyle(Color.secondaryText)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Toplam")
        .accessibilityValue("İndirilen \(TrafficFormat.bytes(traffic.received)), yüklenen \(TrafficFormat.bytes(traffic.sent))")
    }
}

/// Grafikteki iki seri: ton dışında çizgi biçimi (dolgulu düz çizgi, kesik çizgi) ve etiketle de ayrılır.
private enum TrafficSeries {
    case download, upload

    var title: String { self == .download ? "İndirme" : "Yükleme" }
    var color: Color { self == .download ? .toneProgress : .secondaryText }
}

/// Etiketin yanındaki küçük çizgi örneği: grafikteki çizginin aynısı.
private struct SeriesMark: View {
    let series: TrafficSeries

    var body: some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 0, y: size.height / 2))
            line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            if series == .download {
                context.fill(Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)), with: .color(series.color.opacity(0.25)))
                context.stroke(line, with: .color(series.color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            } else {
                context.stroke(line, with: .color(series.color), style: StrokeStyle(lineWidth: 2, lineCap: .butt, dash: [3, 2]))
            }
        }
        .frame(width: 14, height: 8)
        .accessibilityHidden(true)
    }
}

/// Son bir dakikanın hız grafiği (basit çizim; Swift Charts yok). Yatay eksen sabit 60 sn, sağ uç en son örnek;
/// dikey eksen iki yönün en yüksek hızına göre ölçeklenir. İndirme dolgulu çizgi, yükleme kesik çizgidir.
struct TrafficChart: View {
    let history: TrafficHistory

    var body: some View {
        Canvas { context, size in
            guard let end = history.points.last?.time else { return }
            let height = size.height
            let top: CGFloat = 3, bottom = height - 1.5
            let scale = max(history.peak, 1024) * 1.1
            func point(_ time: Date, _ value: Double) -> CGPoint {
                let x = size.width * (1 - end.timeIntervalSince(time) / TrafficHistory.window)
                let y = bottom - (bottom - top) * CGFloat(value / scale)
                return CGPoint(x: x, y: y)
            }
            var base = Path()
            base.move(to: CGPoint(x: 0, y: bottom))
            base.addLine(to: CGPoint(x: size.width, y: bottom))
            context.stroke(base, with: .color(Color.hairline), lineWidth: 1)

            let down = history.points.map { point($0.time, $0.download) }
            let up = history.points.map { point($0.time, $0.upload) }
            guard let first = down.first, let last = down.last else { return }

            var area = Path()
            area.move(to: CGPoint(x: first.x, y: bottom))
            for p in down { area.addLine(to: p) }
            area.addLine(to: CGPoint(x: last.x, y: bottom))
            area.closeSubpath()
            context.fill(area, with: .color(TrafficSeries.download.color.opacity(0.18)))

            var downLine = Path()
            downLine.addLines(down)
            context.stroke(downLine, with: .color(TrafficSeries.download.color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))

            var upLine = Path()
            upLine.addLines(up)
            context.stroke(upLine, with: .color(TrafficSeries.upload.color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: [4, 3]))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Son bir dakikanın trafik grafiği")
        .accessibilityValue(summary)
    }

    private var summary: String {
        guard let current = history.current else { return "Ölçülüyor" }
        return "İndirme \(TrafficFormat.rate(current.download)), yükleme \(TrafficFormat.rate(current.upload)). "
            + "En yüksek \(TrafficFormat.rate(history.peak))."
    }
}

// MARK: Sunucular

private struct HomeServersBlock: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    @ObservedObject var activity: ActivityModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs + 2) {
            SectionHeader(title: "Sunucular")
            if let message = ssh.sessionError { problem(message, retry: nil) }
            if let message = ssh.loadError { problem(message, retry: { ssh.retryLoad() }) }
            if ssh.entries.isEmpty {
                if ssh.loadError == nil, ssh.sessionError == nil { empty }
            } else {
                GroupCard {
                    ForEach(Array(ssh.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { RowDivider() }
                        row(entry)
                    }
                }
            }
        }
    }

    private func row(_ entry: SSHServerEntry) -> some View {
        let line = ServerLine(entry: entry, ssh: ssh, vpn: vpn)
        let usage = ssh.usage[entry.id]
        let status = line.homeText(usage: usage, lastEntry: activity.lastEntry(for: entry.id))
        let programs = SSHPresentation.homePrograms(usage)
        let tone = line.status.tone
        return HomeNavRow(name: entry.server.alias, status: status, action: { navigator.select(.server(entry.id)) }) {
            StatusDot(tone: line.dotTone, size: 9).frame(width: 12)
            Text(entry.server.alias)
                .font(.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)
            Text(status)
                .font(.caption12)
                .foregroundStyle(tone == .good && entry.server.accessEnabled ? ServerLine.color(tone) : Color.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Spacer(minLength: Space.s)
            if let programs {
                Text(programs)
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var empty: some View {
        HStack(spacing: Space.m) {
            Text("Henüz sunucu yok. Ekleyince terminalden kısa adla girersiniz.")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            SecondaryButton(title: "Sunucu ekle", systemImage: "plus", size: .regular) { navigator.showServerEditor(for: nil) }
                .fixedSize()
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }

    private func problem(_ message: String, retry: (() -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.toneWarning)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            if let retry { Button("Yeniden dene", action: retry).buttonStyle(.secondaryAction).fixedSize() }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }
}

// MARK: Son hareketler

private struct HomeActivityBlock: View {
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    @ObservedObject var activity: ActivityModel

    /// Ana sayfada gösterilen kayıt sayısı.
    private static let shown = 4

    var body: some View {
        let events = Array(activity.events.prefix(Self.shown))
        let now = Date()
        VStack(alignment: .leading, spacing: Space.xs + 2) {
            SectionHeader(
                title: "Son hareketler", actionTitle: events.isEmpty ? nil : "Temizle", actionSymbol: "trash",
                actionLabel: "Son hareketleri temizle", action: { activity.clear() }
            )
            if events.isEmpty {
                Text("Henüz hareket yok")
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .padding(Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .groupSurface()
            } else {
                // Saat sütunu en geniş saat metnine göre daralır; metin saatin hemen yanından başlar.
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.m, verticalSpacing: 0) {
                    ForEach(events) { event in
                        GridRow {
                            Text(ClockText.short(event.date, now: now))
                                .font(.caption12.monospacedDigit())
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(1)
                                .fixedSize()
                                .frame(minHeight: 26)
                            Text(ActivityPresentation.text(event, name: name(for: event)))
                                .font(.caption12)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .groupSurface()
            }
        }
    }

    /// Konunun şimdiki adı; kayıt silinmişse nil ("Silinmiş kayıt").
    private func name(for event: ActivityEvent) -> String? {
        event.kind.isVPN ? vpn.entry(event.subject)?.profile.name : ssh.entry(event.subject)?.server.alias
    }
}
