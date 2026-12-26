import AppKit
import GateGlanceCore

/// "Geçit" işareti: tünel kemeri ve içini dolduran sunucu katmanları.
///
/// Izgara 18×18, y aşağı doğru. Düz kenarlar tam sayıdadır ki 1x ve 2x'te keskin çıksın. Yol çift-tek kuralıyla
/// doldurulur: iç içe alt yollar delik açar, bu yüzden parçalar birbirinin üstüne binmemeli.
enum GateIcon {
    static let grid: CGFloat = 18

    /// `frame` 0 ya da 1: açılıyor ve kapanıyor durumlarının iki karesi; diğer durumlarda etkisizdir.
    static func path(for kind: StatusIconKind, frame: Int = 0) -> CGPath {
        let path = CGMutablePath()
        switch kind {
        case .off:
            addArch(to: path, closed: true)
        case .noProfile:
            addSketchedArch(to: path)
        case .connecting:
            // Raflar alttan yukarı dolar.
            addArch(to: path)
            path.addRect(lowerRack)
            if frame != 0 { path.addRect(middleRack) }
        case .disconnecting:
            // Raflar alttan boşalır; ışık sönük.
            addArch(to: path)
            addDome(to: path, light: false)
            if frame == 0 { path.addRect(middleRack) }
        case .on:
            addArch(to: path)
            addDome(to: path, light: true)
            path.addRect(middleRack)
            path.addRect(lowerRack)
        case .noResponse:
            // Kemer açık, içeriden yanıt bekleniyor.
            addArch(to: path)
            for x in [5, 8, 11] { path.addRect(CGRect(x: x, y: 9, width: 2, height: 2)) }
        case .dropped:
            addArch(to: path)
            path.addRect(CGRect(x: 8, y: 5, width: 2, height: 7))
            path.addRect(CGRect(x: 8, y: 14, width: 2, height: 2))
        case .failed:
            addArch(to: path, closed: true)
            addCross(to: path, center: CGPoint(x: 9, y: 9), reach: 3, thickness: 1)
        case .external:
            // Dolu kemere dışarıdan giren ok: tünel açık ama GateGlance'in değil.
            addArchOutline(to: path, inset: 0, bottom: 17)
            path.addLines(between: [
                CGPoint(x: 2, y: 9), CGPoint(x: 8, y: 9), CGPoint(x: 8, y: 6), CGPoint(x: 12, y: 10),
                CGPoint(x: 8, y: 14), CGPoint(x: 8, y: 11), CGPoint(x: 2, y: 11),
            ])
            path.closeSubpath()
        }
        return path
    }

    /// Menü çubuğu görseli: 18×18 pt, şablon (rengi sistem verir), her ölçekte vektörden çizilir.
    static func image(for kind: StatusIconKind, frame: Int = 0) -> NSImage {
        let image = NSImage(size: NSSize(width: grid, height: grid), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path(for: kind, frame: frame))
            context.setFillColor(.black)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: Parçalar

    private static let middleRack = CGRect(x: 5, y: 10, width: 8, height: 3)
    private static let lowerRack = CGRect(x: 5, y: 14, width: 8, height: 3)

    /// 2 pt kalınlıkta kemer. `closed`: zemini de çizilir, boş geçit kapalı görünür.
    private static func addArch(to path: CGMutablePath, closed: Bool = false) {
        if closed {
            addArchOutline(to: path, inset: 0, bottom: 17)
            addArchOutline(to: path, inset: 2, bottom: 15)
            return
        }
        path.move(to: CGPoint(x: 2, y: 17))
        path.addLine(to: CGPoint(x: 2, y: 8))
        path.addArc(center: CGPoint(x: 9, y: 8), radius: 7, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: 16, y: 17))
        path.addLine(to: CGPoint(x: 14, y: 17))
        path.addLine(to: CGPoint(x: 14, y: 8))
        path.addArc(center: CGPoint(x: 9, y: 8), radius: 5, startAngle: 0, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: 4, y: 17))
        path.closeSubpath()
    }

    private static func addArchOutline(to path: CGMutablePath, inset: CGFloat, bottom: CGFloat) {
        path.move(to: CGPoint(x: 2 + inset, y: bottom))
        path.addLine(to: CGPoint(x: 2 + inset, y: 8))
        path.addArc(center: CGPoint(x: 9, y: 8), radius: 7 - inset, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: 16 - inset, y: bottom))
        path.closeSubpath()
    }

    /// Kesik çizgili kemer: henüz kurulmamış geçit.
    private static func addSketchedArch(to path: CGMutablePath) {
        let center = CGPoint(x: 9, y: 8)
        for (start, end) in [(CGFloat(180), CGFloat(222)), (246, 294), (318, 360)] {
            let from = start * .pi / 180, to = end * .pi / 180
            path.move(to: CGPoint(x: center.x + 7 * cos(from), y: center.y + 7 * sin(from)))
            path.addArc(center: center, radius: 7, startAngle: from, endAngle: to, clockwise: false)
            path.addArc(center: center, radius: 5, startAngle: to, endAngle: from, clockwise: true)
            path.closeSubpath()
        }
        for x in [2, 14] {
            path.addRect(CGRect(x: x, y: 10, width: 2, height: 3))
            path.addRect(CGRect(x: x, y: 15, width: 2, height: 2))
        }
        path.addRect(CGRect(x: 7, y: 15, width: 4, height: 2))
    }

    private static func addDome(to path: CGMutablePath, light: Bool) {
        path.move(to: CGPoint(x: 5, y: 9))
        path.addLine(to: CGPoint(x: 5, y: 8))
        path.addArc(center: CGPoint(x: 9, y: 8), radius: 4, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: 13, y: 9))
        path.closeSubpath()
        if light { path.addRect(CGRect(x: 8, y: 6, width: 2, height: 2)) }
    }

    /// Tek parça çarpı (iki çizgi üst üste binseydi ortası çift-tek kuralında delinirdi).
    private static func addCross(to path: CGMutablePath, center: CGPoint, reach: CGFloat, thickness t: CGFloat) {
        let r = reach
        let points: [(CGFloat, CGFloat)] = [
            (0, -t), (r - t, -r), (r, -r + t), (t, 0), (r, r - t), (r - t, r),
            (0, t), (-r + t, r), (-r, r - t), (-t, 0), (-r, -r + t), (-r + t, -r),
        ]
        path.addLines(between: points.map { CGPoint(x: center.x + $0.0, y: center.y + $0.1) })
        path.closeSubpath()
    }
}
