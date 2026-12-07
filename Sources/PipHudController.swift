import Foundation
import UIKit
import AVFoundation
import CoreMedia
import CoreVideo

final class PipHudController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published var isPipActive: Bool = false
    @Published var backgroundImage: UIImage? = nil

    let sampleLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var displayLink: CADisplayLink?
    private var sampleTimer1s: Timer?
    private var chartTimer05s: Timer?
    private var audioPlayer: AVAudioPlayer?

    private let monitor: SystemMonitor
    private let speed: SpeedEngine

    private let width = 640
    private let height = 320
    private let historyCount = 120

    private var hUp: [Double]
    private var hDn: [Double]
    private var hSum: [Double]
    private var hTot: [Double]
    private var hE: [Double]
    private var hP: [Double]

    private var prevSample = (up: 0.0, dn: 0.0, sum: 0.0, tot: 0.0, e: 0.0, p: 0.0)
    private var currSample = (up: 0.0, dn: 0.0, sum: 0.0, tot: 0.0, e: 0.0, p: 0.0)
    private var halfToggle = false
    private var last1sTime = CACurrentMediaTime()

    private var frameTimestamps: [CFTimeInterval] = []
    private var currentFPS: Int = 60
    private var dotBlink: Bool = false
    private var startTime = CACurrentMediaTime()

    init(monitor: SystemMonitor, speed: SpeedEngine) {
        self.monitor = monitor
        self.speed = speed
        self.hUp = Array(repeating: 0, count: historyCount)
        self.hDn = Array(repeating: 0, count: historyCount)
        self.hSum = Array(repeating: 0, count: historyCount)
        self.hTot = Array(repeating: 0, count: historyCount)
        self.hE = Array(repeating: 0, count: historyCount)
        self.hP = Array(repeating: 0, count: historyCount)
        super.init()

        setupAudioSession()
        sampleLayer.videoGravity = .resizeAspect
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: sampleLayer,
                playbackDelegate: self
            )
            let pip = AVPictureInPictureController(contentSource: source)
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            self.pipController = pip
        }
        startLoops()
    }

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    func togglePip() {
        setupAudioSession()
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }

    private func startLoops() {
        sampleTimer1s = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let now = CACurrentMediaTime()
            let dt = now - self.last1sTime
            self.last1sTime = now

            self.monitor.sampleOnce()
            self.speed.flushRates(elapsedSec: dt)

            self.prevSample = self.currSample
            self.currSample = (
                up: self.speed.upRateMBs,
                dn: self.speed.dnRateMBs,
                sum: self.speed.sumRateMBs,
                tot: self.monitor.totalCPU,
                e: self.monitor.eCoreCPU,
                p: self.monitor.pCoreCPU
            )
            self.halfToggle = false
        }

        chartTimer05s = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let v = self.halfToggle ? (
                up: (self.prevSample.up + self.currSample.up) * 0.5,
                dn: (self.prevSample.dn + self.currSample.dn) * 0.5,
                sum: (self.prevSample.sum + self.currSample.sum) * 0.5,
                tot: (self.prevSample.tot + self.currSample.tot) * 0.5,
                e: (self.prevSample.e + self.currSample.e) * 0.5,
                p: (self.prevSample.p + self.currSample.p) * 0.5
            ) : self.currSample
            self.halfToggle.toggle()

            self.hUp.append(v.up); self.hUp.removeFirst()
            self.hDn.append(v.dn); self.hDn.removeFirst()
            self.hSum.append(v.sum); self.hSum.removeFirst()
            self.hTot.append(v.tot); self.hTot.removeFirst()
            self.hE.append(v.e); self.hE.removeFirst()
            self.hP.append(v.p); self.hP.removeFirst()
        }

        let link = CADisplayLink(target: self, selector: #selector(onDisplayTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func onDisplayTick(_ link: CADisplayLink) {
        let now = link.timestamp
        frameTimestamps.append(now)
        while let first = frameTimestamps.first, first <= now - 1.0 {
            frameTimestamps.removeFirst()
        }
        currentFPS = frameTimestamps.count
        dotBlink.toggle()

        if let sb = renderSampleBuffer(now: now) {
            if sampleLayer.status == .failed {
                sampleLayer.flush()
            }
            sampleLayer.enqueue(sb)
        }
    }

    private func renderSampleBuffer(now: CFTimeInterval) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer)
        guard let pb = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pb),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        drawHUD(in: ctx, now: now)

        var formatDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc)
        guard let fmt = formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: CMTime(seconds: now - startTime, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescription: fmt,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        return sampleBuffer
    }

    private func drawHUD(in ctx: CGContext, now: CFTimeInterval) {
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        let outerPath = UIBezierPath(roundedRect: fullRect, cornerRadius: 48).cgPath
        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()

        if let bg = backgroundImage?.cgImage {
            let iw = CGFloat(bg.width), ih = CGFloat(bg.height)
            let sc = max(CGFloat(width) / iw, CGFloat(height) / ih)
            let dw = iw * sc, dh = ih * sc
            ctx.draw(bg, in: CGRect(x: (CGFloat(width) - dw) / 2, y: (CGFloat(height) - dh) / 2, width: dw, height: dh))
            ctx.setFillColor(UIColor(white: 0.96, alpha: 0.28).cgColor)
            ctx.fill(fullRect)
        } else {
            let colors = [
                UIColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1).cgColor,
                UIColor(red: 0.89, green: 0.91, blue: 0.93, alpha: 1).cgColor,
                UIColor(red: 0.81, green: 0.83, blue: 0.87, alpha: 1).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1]) {
                let shift = CGFloat(sin(now * 0.6) * 40)
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: CGFloat(width) + shift, y: CGFloat(height)), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }

        let thermalColor: UIColor = {
            switch monitor.thermalLevel {
            case 1: return UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1)
            case 2: return UIColor(red: 0.85, green: 0.47, blue: 0.02, alpha: 1)
            default: return UIColor(red: 0.88, green: 0.11, blue: 0.28, alpha: 1)
            }
        }()

        let cards: [(x: CGFloat, w: CGFloat, r: CGFloat, title: String, tag: String?, titleColor: UIColor, val: String, valFont: CGFloat, sub: String, subColor: UIColor, dot: Bool)] = [
            (14, 132, 24, "RAM", nil, UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1), "\(monitor.memPercent)%", 34, monitor.memText, .darkGray, false),
            (152, 180, 14, "ネットワーク", nil, UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1), String(format: "↑%.1f ↓%.1f", speed.upRateMBs, speed.dnRateMBs), 21, String(format: "∑ %.1f MB/s", speed.sumRateMBs), UIColor(red: 0.85, green: 0.47, blue: 0.02, alpha: 1), false),
            (338, 174, 14, "CPU", "(系統讀取)", UIColor(red: 0.85, green: 0.47, blue: 0.02, alpha: 1), "\(Int(round(monitor.totalCPU)))%", 34, "E:\(Int(round(monitor.eCoreCPU)))% P:\(Int(round(monitor.pCoreCPU)))%", UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1), false),
            (518, 108, 24, "fps", nil, UIColor(red: 0.54, green: 0.27, blue: 0.67, alpha: 1), "\(currentFPS)", 34, "溫度:\(monitor.thermalLabel)", thermalColor, true)
        ]

        for c in cards {
            let rect = CGRect(x: c.x, y: 14, width: c.w, height: 104)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: c.r).cgPath
            ctx.setFillColor(UIColor(white: 1.0, alpha: 0.84).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(UIColor(white: 1.0, alpha: 0.95).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(path)
            ctx.strokePath()

            drawText(c.title, at: CGPoint(x: c.x + 10, y: 20), size: 16, weight: .bold, color: c.titleColor)
            if let tag = c.tag {
                drawText(tag, at: CGPoint(x: c.x + 48, y: 22), size: 13, weight: .bold, color: UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1))
            }
            if c.dot {
                ctx.setFillColor((dotBlink ? UIColor.systemPink : UIColor(white: 0.1, alpha: 0.16)).cgColor)
                ctx.fillEllipse(in: CGRect(x: c.x + 42, y: 24, width: 10, height: 10))
            }
            drawText(c.val, at: CGPoint(x: c.x + 10, y: 46), size: c.valFont, weight: .bold, color: UIColor(white: 0.11, alpha: 1))
            drawText(c.sub, at: CGPoint(x: c.x + 10, y: 88), size: 14, weight: .bold, color: c.subColor)
        }

        drawChartCard(in: ctx, rect: CGRect(x: 14, y: 124, width: 302, height: 182), title: "60秒 ネットワーク", tag: nil, rightLabel: nil, legends: [("↑上傳", UIColor.systemBlue), ("↓下載", UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1)), ("∑加總", UIColor.orange)])
        let netMax = max(1.0, (hSum.max() ?? 1.0) * 1.15)
        drawSeries(in: ctx, values: hUp, x: 26, y: 176, w: 278, h: 118, maxV: netMax, color: UIColor.systemBlue, lw: 2.4)
        drawSeries(in: ctx, values: hDn, x: 26, y: 176, w: 278, h: 118, maxV: netMax, color: UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1), lw: 2.4)
        drawSeries(in: ctx, values: hSum, x: 26, y: 176, w: 278, h: 118, maxV: netMax, color: UIColor.orange, lw: 3.0)

        drawChartCard(in: ctx, rect: CGRect(x: 324, y: 124, width: 302, height: 182), title: "60秒 CPU", tag: "(系統讀取)", rightLabel: "0~100%", legends: [("●全部", UIColor.orange), ("●4節能", UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1)), ("●2效能", UIColor.systemPink)])
        drawSeries(in: ctx, values: hE, x: 336, y: 176, w: 278, h: 118, maxV: 100, color: UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1), lw: 2.4)
        drawSeries(in: ctx, values: hP, x: 336, y: 176, w: 278, h: 118, maxV: 100, color: UIColor.systemPink, lw: 2.4)
        drawSeries(in: ctx, values: hTot, x: 336, y: 176, w: 278, h: 118, maxV: 100, color: UIColor.orange, lw: 3.0)

        drawRainbowHalo(in: ctx, now: now)
        ctx.restoreGState()
    }

    private func drawChartCard(in ctx: CGContext, rect: CGRect, title: String, tag: String?, rightLabel: String?, legends: [(String, UIColor)]) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 24).cgPath
        ctx.setFillColor(UIColor(white: 1.0, alpha: 0.84).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(white: 1.0, alpha: 0.95).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()

        drawText(title, at: CGPoint(x: rect.minX + 12, y: rect.minY + 8), size: 15, weight: .bold, color: .darkGray)
        if let tag = tag {
            drawText(tag, at: CGPoint(x: rect.minX + 86, y: rect.minY + 10), size: 13, weight: .bold, color: UIColor(red: 0.12, green: 0.62, blue: 0.24, alpha: 1))
        }
        if let r = rightLabel {
            drawText(r, at: CGPoint(x: rect.maxX - 72, y: rect.minY + 9), size: 14, weight: .bold, color: .gray)
        }
        var lx = rect.minX + 12
        for (label, col) in legends {
            drawText(label, at: CGPoint(x: lx, y: rect.minY + 28), size: 14, weight: .bold, color: col)
            lx += 64
        }
    }

    private func drawSeries(in ctx: CGContext, values: [Double], x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, maxV: Double, color: UIColor, lw: CGFloat) {
        guard values.count > 1 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lw)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        for i in 0..<values.count {
            let px = x + (CGFloat(i) / CGFloat(values.count - 1)) * w
            let ratio = min(1.0, max(0.0, values[i] / maxV))
            let py = y + h - CGFloat(ratio) * h
            if i == 0 { ctx.move(to: CGPoint(x: px, y: py)) }
            else { ctx.addLine(to: CGPoint(x: px, y: py)) }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRainbowHalo(in ctx: CGContext, now: CFTimeInterval) {
        let palette: [UIColor] = [
            UIColor(red: 1.0, green: 0.18, blue: 0.33, alpha: 1),
            UIColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1),
            UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1),
            UIColor(red: 0.35, green: 0.78, blue: 0.98, alpha: 1),
            UIColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1),
            UIColor(red: 1.0, green: 0.84, blue: 0.04, alpha: 1)
        ]
        let phase = Int(now * 3.0) % palette.count
        let c1 = palette[phase]
        let c2 = palette[(phase + 2) % palette.count]
        let c3 = palette[(phase + 4) % palette.count]

        let rings: [(ins: CGFloat, lw: CGFloat, r: CGFloat, alpha: CGFloat)] = [
            (6, 13, 44, 0.92),
            (15, 11, 36, 0.50),
            (24, 10, 29, 0.24),
            (33, 9, 22, 0.10),
            (41, 8, 16, 0.04)
        ]

        for ring in rings {
            let rect = CGRect(x: ring.ins, y: ring.ins, width: CGFloat(width) - ring.ins * 2, height: CGFloat(height) - ring.ins * 2)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: ring.r).cgPath
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setLineWidth(ring.lw)
            ctx.replacePathWithStrokedPath()
            ctx.clip()

            let gradColors = [c1.withAlphaComponent(ring.alpha).cgColor, c2.withAlphaComponent(ring.alpha).cgColor, c3.withAlphaComponent(ring.alpha).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0, 0.5, 1]) {
                let angle = CGFloat(now * 2.4)
                let cx = CGFloat(width) * 0.5, cy = CGFloat(height) * 0.5
                let dx = cos(angle) * 340, dy = sin(angle) * 200
                ctx.drawLinearGradient(grad, start: CGPoint(x: cx - dx, y: cy - dy), end: CGPoint(x: cx + dx, y: cy + dy), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
    }

    private func drawText(_ text: String, at point: CGPoint, size: CGFloat, weight: UIFont.Weight, color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ]
        NSAttributedString(string: text, attributes: attrs).draw(at: point)
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}
    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: 86400, preferredTimescale: 600))
    }
    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) { completionHandler() }
}
