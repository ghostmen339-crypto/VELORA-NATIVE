import SwiftUI
import AVFoundation
import Photos
import UIKit
import Vision
import CoreMotion
import CoreImage
import ImageIO
import PhotosUI

@main struct VeloraApp: App {
    var body: some Scene { WindowGroup { ContentView().preferredColorScheme(.dark) } }
}

struct Lens: Identifiable {
    let device: AVCaptureDevice
    let title: String
    var id: String { device.uniqueID }
}

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let analysisOutput = AVCaptureVideoDataOutput()
    private let analysisQueue = DispatchQueue(label: "velora.analysis")
    private var lastAnalysis = 0.0
    private var lastHistogram = 0.0
    private var histogramEnabled = false
    private var aiUI = false
    private var histogramUI = false
    private var deliveryEnabled = false
    @Published var manualExposureUI = false
    private var tracker: VNTrackObjectRequest?
    private var sequence = VNSequenceRequestHandler()
    private var goalOffset = CGPoint.zero
    private var targetLost = false
    private var lastPoint: CGPoint?
    private var lastGood = false
    private var stableFrames = 0
    private var sceneKind = "Кадр"
    private var zoomHintFactor: Double = 1
    private var lockGeneration = 0
    @Published var aeafLocked = false
    @Published var lockPending = false
    @Published var canLock = false
    @Published var sceneLabel = "Поиск сцены"
    @Published var zoomHint = ""
    @Published var zoomSuggested = false
    @Published var darkWarning = false
    @Published var macro = false
    @Published var macroAvailable = false
    private var macroReturnID: String?
    @Published var frameAspect: CGFloat = 0.75
    @Published var steadyShot = true
    @Published var brightWarning = false
    private var lastControl = 0.0
    private var pendingControl: DispatchWorkItem?
    private var analysisEnabled = false
    @Published var aiAvailable = false
    @Published var advice = "Анализ кадра…"
    @Published var arrow = "viewfinder"
    @Published var target: CGPoint?
    @Published var balanced = false
    @Published var mirror = true
    @Published var temperature = 5500.0
    @Published var tint = 0.0
    @Published var iso = 100.0
    @Published var isoLow = 25.0
    @Published var isoHigh = 1600.0
    @Published var shutter = 7.0
    @Published var shutterLow = 1.0
    @Published var shutterHigh = 12.0
    @Published var manualFocus = 0.5
    @Published var canWB = false
    @Published var canISO = false
    @Published var canFocus = false
    @Published var histogram = Array(repeating: 0.0, count: 16)
    private var manualExposure = false
    private var manualLens = false
    private func resetTracking() {
        tracker = nil; sequence = VNSequenceRequestHandler(); targetLost = false
        lastPoint = nil; lastGood = false; stableFrames = 0; lastAnalysis = 0; sceneKind = "Кадр"
    }
    func enableAI(_ enabled: Bool) {
        aiUI = enabled; updateAnalysisDelivery()
        analysisQueue.async { self.analysisEnabled = enabled; self.resetTracking() }
        target = nil; balanced = false; advice = "Поиск композиции…"; arrow = "viewfinder"; sceneLabel = "Поиск сцены"; zoomHint = ""; zoomSuggested = false
    }
    func enableHistogram(_ enabled: Bool) {
        histogramUI = enabled; updateAnalysisDelivery()
        analysisQueue.async { self.histogramEnabled = enabled }
    }
    private func updateAnalysisDelivery() {
        let active = aiUI || histogramUI
        queue.async { self.deliveryEnabled = active; self.analysisOutput.connection(with:.video)?.isEnabled = active }
    }
    func newTarget() {
        target = nil; balanced = false; advice = "Поиск композиции…"; arrow = "viewfinder"; sceneLabel = "Поиск сцены"; zoomHint = ""; zoomSuggested = false
        analysisQueue.async { self.resetTracking() }
    }
    func applyLive(_ action: @escaping () -> Void) {
        pendingControl?.cancel()
        let now = CACurrentMediaTime()
        if now - lastControl >= 0.08 { lastControl = now; action(); return }
        let work = DispatchWorkItem { [weak self] in self?.lastControl = CACurrentMediaTime(); action() }
        pendingControl = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard analysisEnabled || histogramEnabled, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        guard now - lastAnalysis >= (analysisEnabled ? 0.16 : 0.55) else { return }
        lastAnalysis = now
        let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(max(1,CVPixelBufferGetHeight(buffer)))
        if now - lastHistogram >= 0.65 {
            lastHistogram = now
            var bins = Array(repeating: 0.0, count: 16)
            if CVPixelBufferIsPlanar(buffer) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                    let p = base.assumingMemoryBound(to: UInt8.self)
                    let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0), stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                    for y in Swift.stride(from: 0, to: h, by: 24) { for x in Swift.stride(from: 0, to: w, by: 24) { bins[Int(p[y * stride + x]) / 16] += 1 } }
                }
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            }
            let peak = max(1, bins.max() ?? 1), normalized = bins.map { $0 / peak }
            let count = max(1, bins.reduce(0,+))
            let bright = bins[15] / count > 0.16
            let dark = (bins[0] + bins[1] + bins[2]) / count > 0.65
            DispatchQueue.main.async { self.histogram = normalized; self.frameAspect = aspect; self.brightWarning = bright; self.darkWarning = dark }
        }
        guard analysisEnabled, !targetLost else { return }
        if tracker == nil {
            let face = VNDetectFaceRectanglesRequest()
            let salient = VNGenerateAttentionBasedSaliencyImageRequest()
            let classify = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
            do { try handler.perform([face, salient, classify]) } catch { loseTarget(); return }
            let faces = face.results ?? []
            let labels = (classify.results ?? []).prefix(8).filter { $0.confidence > 0.06 }.map { $0.identifier.lowercased() }.joined(separator: " ")
            let scenic = ["landscape", "mountain", "sky", "ocean", "lake", "beach", "forest", "field", "waterfall", "sunset", "nature"].contains { labels.contains($0) }
            let built = ["architecture", "building", "tower", "bridge", "church", "city", "street", "skyscraper"].contains { labels.contains($0) }
            let close = ["flower", "insect", "plant", "food", "macro"].contains { labels.contains($0) }
            sceneKind = !faces.isEmpty ? (faces.count > 1 ? "Группа" : "Портрет") : built ? "Архитектура" : scenic ? "Пейзаж" : close ? "Детали" : "Предмет / сцена"
            let faceRect = faces.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })?.boundingBox
            let salientRect = salient.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence })?.boundingBox
            guard let r = (faces.count == 1 ? faceRect : salientRect ?? faceRect), r.width > 0.025, r.height > 0.025 else { loseTarget(); return }
            // Choose a composition once; the anchor then follows the visual subject.
            let third: CGFloat = r.midX < 0.5 ? 1.0/3.0 : 2.0/3.0
            let centered = sceneKind == "Архитектура" || sceneKind == "Группа" || r.width > 0.65
            let desiredX: CGFloat = centered ? 0.5 : third
            let desiredY: CGFloat = sceneKind == "Портрет" ? 0.34 : sceneKind == "Пейзаж" ? (r.midY > 0.5 ? 0.34 : 0.66) : 0.5
            goalOffset = CGPoint(x: desiredX - 0.5, y: desiredY - 0.5)
            let label = sceneKind
            DispatchQueue.main.async { self.sceneLabel = label }
            let req = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: r))
            req.trackingLevel = .fast
            tracker = req
            do { try sequence.perform([req], on: buffer, orientation: .up) } catch { loseTarget(); return }
            publishTarget(r, aspect: aspect)
            return
        }
        guard let req = tracker else { return }
        do { try sequence.perform([req], on: buffer, orientation: .up) } catch { loseTarget(); return }
        guard let result = req.results?.first as? VNDetectedObjectObservation, result.confidence >= 0.45 else { loseTarget(); return }
        req.inputObservation = result
        publishTarget(result.boundingBox, aspect: aspect)
    }
    private func loseTarget() {
        targetLost = true; tracker = nil; lastPoint = nil; lastGood = false
        DispatchQueue.main.async { self.target = nil; self.balanced = false; self.arrow = "viewfinder"; self.advice = "Цель потеряна — нажми ↻"; self.zoomHint = ""; self.zoomSuggested = false }
    }
    private func publishTarget(_ r: CGRect, aspect: CGFloat) {
        let raw = CGPoint(x: r.midX - goalOffset.x, y: 1-r.midY - goalOffset.y)
        let point = lastPoint.map { CGPoint(x: $0.x + (raw.x-$0.x)*0.7, y: $0.y + (raw.y-$0.y)*0.7) } ?? raw
        lastPoint = point
        let dx = raw.x-0.5, dy = raw.y-0.5
        let closeEnough = abs(dx) < 0.048 && abs(dy) < 0.048
        stableFrames = closeEnough ? min(4, stableFrames+1) : 0
        let good = stableFrames >= 3 || (lastGood && abs(dx) < 0.075 && abs(dy) < 0.075)
        let buzz = good && !lastGood; lastGood = good
        var hint = "Композиция готова", symbol = "checkmark.circle"
        if !good {
            if closeEnough { hint = "Удерживай кадр"; symbol = "viewfinder" }
            else if abs(dx) > abs(dy) { hint = dx > 0 ? "Поверни вправо" : "Поверни влево"; symbol = dx > 0 ? "arrow.right" : "arrow.left" }
            else { hint = dy > 0 ? "Опусти камеру" : "Подними камеру"; symbol = dy > 0 ? "arrow.down" : "arrow.up" }
        }
        let idealWidth: CGFloat = sceneKind == "Портрет" ? 0.27 : sceneKind == "Пейзаж" ? 0.22 : sceneKind == "Архитектура" ? 0.52 : 0.38
        let factor = Double(max(0.65, min(1.8, idealWidth / max(0.05,r.width))))
        // Do not propose a crop for every landscape; preserve wide context.
        let suggest = sceneKind != "Группа" && (sceneKind == "Пейзаж" ? r.width < 0.10 && factor > 1.28 : (factor > 1.28 || factor < 0.78))
        let label = sceneKind
        DispatchQueue.main.async {
            self.frameAspect = aspect; self.target = point; self.advice = hint; self.arrow = symbol; self.balanced = good
            self.zoomSuggested = suggest && factor > 1 && self.zoom < self.maxZoom - 0.05
            self.zoomHintFactor = factor
            if suggest && factor > 1 && self.zoomSuggested { let physical:Double = self.lenses.first(where:{$0.id == self.selected})?.title == "0.5×" ? 0.5 : self.lenses.first(where:{$0.id == self.selected})?.title == "5×" ? 5 : 1
                self.zoomHint = "Приблизить до \(String(format: "%.1f", physical*min(self.maxZoom, self.zoom*factor)))×" }
            else if suggest && factor < 1 { self.zoomHint = "Отойди или выбери более широкий объектив" }
            else if label == "Пейзаж" { self.zoomHint = "Широкий план • 0,5× для пространства, 1× для деталей" }
            else if label == "Портрет" { self.zoomHint = "1× для естественной перспективы; 5× с расстояния" }
            else { self.zoomHint = "" }
            if buzz { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
    }
    func applySuggestedZoom() {
        guard zoomSuggested else { return }
        setZoom(min(maxZoom, max(1,zoom*zoomHintFactor)))
        newTarget()
    }
    func setWhiteBalance() {
        let t = Float(temperature), tintValue = Float(tint)
        queue.async {
            guard let d = self.input?.device, d.isWhiteBalanceModeSupported(.locked) else { return }
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                var g = d.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: t, tint: tintValue))
                g.redGain = max(1,min(g.redGain,d.maxWhiteBalanceGain)); g.greenGain = max(1,min(g.greenGain,d.maxWhiteBalanceGain)); g.blueGain = max(1,min(g.blueGain,d.maxWhiteBalanceGain))
                d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            } catch { self.report(error.localizedDescription) }
        }
    }
    func setManualExposure() {
        let wasLocked = aeafLocked || lockPending
        aeafLocked = false; lockPending = false; manualExposureUI = true
        let i = Float(iso), seconds = pow(2.0, -shutter)
        queue.async {
            guard let d = self.input?.device, d.isExposureModeSupported(.custom) else { return }
            self.lockGeneration += 1
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                if wasLocked && d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus; self.manualLens = false }
                let f = d.activeFormat
                let duration = max(f.minExposureDuration.seconds,min(seconds,f.maxExposureDuration.seconds))
                d.setExposureModeCustom(duration: CMTime(seconds: duration, preferredTimescale: 1000000), iso: max(f.minISO,min(i,f.maxISO)), completionHandler: nil)
                self.manualExposure = true
            } catch { self.report(error.localizedDescription) }
        }
    }
    func setManualFocus() {
        let wasLocked = aeafLocked || lockPending
        aeafLocked = false; lockPending = false
        let p = Float(manualFocus)
        queue.async {
            guard let d = self.input?.device, d.isFocusModeSupported(.locked), d.isLockingFocusWithCustomLensPositionSupported else { return }
            self.lockGeneration += 1
            do { try d.lockForConfiguration(); defer { d.unlockForConfiguration() }; if wasLocked && d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure; self.manualExposure = false }; d.setFocusModeLocked(lensPosition:p, completionHandler:nil); self.manualLens = true }
            catch { self.report(error.localizedDescription) }
        }
    }
    func resetAuto() {
        pendingControl?.cancel()
        aeafLocked = false; lockPending = false; manualExposureUI = false
        queue.async {
            self.lockGeneration += 1
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
                self.manualExposure = false; self.manualLens = false
            } catch { self.report(error.localizedDescription) }
        }
    }
    private let queue = DispatchQueue(label: "velora.capture")
    private var input: AVCaptureDeviceInput?
    private var configured = false
    @Published var lenses: [Lens] = []
    @Published var selected = ""
    @Published var front = false
    @Published var ready = false
    @Published var busy = false
    @Published var message = ""
    @Published var image: UIImage?
    @Published var data: Data?
    @Published var zoom = 1.0
    @Published var maxZoom = 5.0
    @Published var exposure = 0.0
    @Published var minEV = -2.0
    @Published var maxEV = 2.0
    @Published var hasEV = false
    func report(_ text: String) { DispatchQueue.main.async { self.message = text } }
    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: setup()
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in
            if ok { self.setup() } else { self.report("Разрешите доступ к камере в настройках") }
        }
        default: report("Разрешите доступ к камере в настройках")
        }
    }
    private func setup() {
        queue.async {
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                guard self.session.canAddOutput(self.output) else {
                    self.session.commitConfiguration(); self.report("Камера недоступна"); return
                }
                self.session.addOutput(self.output)
                self.output.maxPhotoQualityPrioritization = .quality
                self.analysisOutput.alwaysDiscardsLateVideoFrames = true
                self.analysisOutput.automaticallyConfiguresOutputBufferDimensions = true
                self.analysisOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                if self.session.canAddOutput(self.analysisOutput) {
                    self.session.addOutput(self.analysisOutput)
                    self.analysisOutput.setSampleBufferDelegate(self, queue: self.analysisQueue)
                    DispatchQueue.main.async { self.aiAvailable = true }
                }
                self.session.commitConfiguration()
                self.configured = true
                self.discover(front: false)
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
    private func discover(front: Bool) {
        let types: [(AVCaptureDevice.DeviceType, String)] = front ? [(.builtInWideAngleCamera,"1×")] : [(.builtInUltraWideCamera,"0.5×"),(.builtInWideAngleCamera,"1×"),(.builtInTelephotoCamera,"5×")]
        let found = types.compactMap { type, label -> Lens? in
            guard let d = AVCaptureDevice.default(type, for: .video, position: front ? .front : .back) else { return nil }
            return Lens(device: d, title: label)
        }
        guard let first = found.first(where: { $0.title == "1×" }) ?? found.first else { report("Камера не найдена"); return }
        if change(first) { DispatchQueue.main.async { self.lenses = found; self.front = front; self.macroAvailable = !front && found.contains { $0.device.deviceType == .builtInUltraWideCamera && $0.device.isFocusModeSupported(.continuousAutoFocus) } } }
    }
    @discardableResult private func change(_ lens: Lens) -> Bool {
        do {
            let next = try AVCaptureDeviceInput(device: lens.device)
            session.beginConfiguration()
            let old = input
            if let old { session.removeInput(old) }
            guard session.canAddInput(next) else {
                if let old, session.canAddInput(old) { session.addInput(old) }
                session.commitConfiguration(); report("Объектив недоступен"); return false
            }
            session.addInput(next); input = next
            if let dimension = lens.device.activeFormat.supportedMaxPhotoDimensions.max(by: { Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height) }) { output.maxPhotoDimensions = dimension }
            session.commitConfiguration()
            let d = lens.device
            try d.lockForConfiguration()
            d.videoZoomFactor = max(1,d.minAvailableVideoZoomFactor)
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
            if let c = output.connection(with: .video), c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            self.lockGeneration += 1
            self.manualExposure = false; self.manualLens = false
            if let c = analysisOutput.connection(with: .video) {
                if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = d.position == .front }
                c.isEnabled = self.deliveryEnabled
            }
            DispatchQueue.main.async {
                self.aeafLocked = false; self.lockPending = false; self.manualExposureUI = false
                self.canLock = d.isFocusModeSupported(.locked) && d.isExposureModeSupported(.locked)
                self.canWB = d.isWhiteBalanceModeSupported(.locked)
                self.canISO = d.isExposureModeSupported(.custom)
                self.canFocus = d.isFocusModeSupported(.locked) && d.isLockingFocusWithCustomLensPositionSupported
                self.isoLow = Double(d.activeFormat.minISO); self.isoHigh = max(self.isoLow+1,Double(d.activeFormat.maxISO)); self.iso = Double(d.iso)
                self.shutterLow = -log2(max(0.000001,d.activeFormat.maxExposureDuration.seconds)); self.shutterHigh = max(self.shutterLow+0.01,-log2(max(0.000001,d.activeFormat.minExposureDuration.seconds))); self.shutter = min(self.shutterHigh,max(self.shutterLow,-log2(max(0.000001,d.exposureDuration.seconds))))
                self.manualFocus = Double(d.lensPosition)
                let wb = d.temperatureAndTintValues(for:d.deviceWhiteBalanceGains)
                if wb.temperature.isFinite { self.temperature = max(2500,min(9000,Double(wb.temperature))) }
                if wb.tint.isFinite { self.tint = max(-100,min(100,Double(wb.tint))) }
                self.selected = lens.id; self.zoom = Double(d.videoZoomFactor)
                self.maxZoom = max(1,min(10,Double(d.maxAvailableVideoZoomFactor)))
                self.minEV = Double(d.minExposureTargetBias); self.maxEV = Double(d.maxExposureTargetBias)
                self.exposure = Double(d.exposureTargetBias); self.hasEV = self.maxEV > self.minEV
                self.ready = true
            }
            analysisQueue.async { self.resetTracking() }
            return true
        } catch { report(error.localizedDescription); return false }
    }
    func select(_ lens: Lens) { macro = false; macroReturnID = nil; aeafLocked = false; lockPending = false; newTarget(); queue.async { self.change(lens) } }
    func flip() { macro = false; macroReturnID = nil; aeafLocked = false; lockPending = false; newTarget(); let target = !front; queue.async { self.discover(front: target) } }
    func toggleMacro() {
        guard ready, !busy, macroAvailable else { return }
        if macro {
            let previous = macroReturnID
            if let lens = lenses.first(where: { $0.id == previous }) ?? lenses.first(where: { $0.title == "1×" }) { select(lens) }
            return
        }
        guard let lens = lenses.first(where: { $0.device.deviceType == .builtInUltraWideCamera }) else { return }
        macroReturnID = selected; newTarget()
        queue.async {
            let ok = self.change(lens)
            DispatchQueue.main.async { self.macro = ok }
        }
    }
    func setZoom(_ value: Double) {
        zoom = value
        queue.async {
            guard let d = self.input?.device else { return }
            do { try d.lockForConfiguration(); d.videoZoomFactor = max(d.minAvailableVideoZoomFactor,min(CGFloat(value),d.maxAvailableVideoZoomFactor)); d.unlockForConfiguration() }
            catch { self.report(error.localizedDescription) }
        }
    }
    func setEV(_ value: Double) {
        guard !manualExposureUI else { return }
        exposure = value
        queue.async {
            guard let d = self.input?.device else { return }
            do { try d.lockForConfiguration(); d.setExposureTargetBias(max(d.minExposureTargetBias,min(Float(value),d.maxExposureTargetBias)), completionHandler: nil); d.unlockForConfiguration() }
            catch { self.report(error.localizedDescription) }
        }
    }
    func focus(_ point: CGPoint, lock: Bool = false) {
        pendingControl?.cancel()
        aeafLocked = false; lockPending = lock && canLock
        if lock { manualExposureUI = false }
        queue.async {
            self.lockGeneration += 1
            let generation = self.lockGeneration
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration()
                if lock || !self.manualLens {
                    if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = point; d.focusMode = .autoFocus }
                }
                if lock || !self.manualExposure {
                    if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) { d.exposurePointOfInterest = point; d.exposureMode = .continuousAutoExposure }
                }
                if lock { self.manualLens = false; self.manualExposure = false }
                d.unlockForConfiguration()
                if lock && d.isFocusModeSupported(.locked) && d.isExposureModeSupported(.locked) {
                    self.queue.asyncAfter(deadline: .now()+0.25) { self.finishLock(device: d, generation: generation, remaining: 8) }
                } else { DispatchQueue.main.async { self.lockPending = false } }
            } catch { DispatchQueue.main.async { self.lockPending = false }; self.report(error.localizedDescription) }
        }
    }
    private func finishLock(device d: AVCaptureDevice, generation: Int, remaining: Int) {
        guard lockGeneration == generation, input?.device.uniqueID == d.uniqueID else { return }
        if remaining > 0 && (d.isAdjustingFocus || d.isAdjustingExposure) {
            queue.asyncAfter(deadline: .now()+0.12) { self.finishLock(device:d, generation:generation, remaining:remaining-1) }
            return
        }
        do {
            try d.lockForConfiguration()
            d.focusMode = .locked; d.exposureMode = .locked
            d.unlockForConfiguration()
            DispatchQueue.main.async {
                self.lockPending = false; self.aeafLocked = true
                UIImpactFeedbackGenerator(style:.medium).impactOccurred()
            }
        } catch { DispatchQueue.main.async { self.lockPending = false }; report(error.localizedDescription) }
    }
    func unlockAEAF() {
        aeafLocked = false; lockPending = false; manualExposureUI = false
        queue.async {
            self.lockGeneration += 1
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                self.manualLens = false; self.manualExposure = false
            } catch { self.report(error.localizedDescription) }
        }
    }
    func capture() {
        guard ready && !busy else { return }; busy = true
        let mirrorPhoto = mirror
        let preferQuality = steadyShot
        queue.async {
            guard self.session.isRunning, self.input != nil else { DispatchQueue.main.async { self.busy = false }; return }
            if let c = self.output.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirrorPhoto && self.input?.device.position == .front
            }
            let settings = AVCapturePhotoSettings()
            settings.maxPhotoDimensions = self.output.maxPhotoDimensions
            // Apple recommends .speed for faithful manually locked exposure.
            let mode = self.input?.device.exposureMode
            settings.photoQualityPrioritization = (mode == .locked || mode == .custom || !preferQuality) ? .speed : self.output.maxPhotoQualityPrioritization
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        DispatchQueue.main.async {
            self.busy = false
            if let error { self.message = error.localizedDescription; return }
            guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else { self.message = "Не удалось получить снимок"; return }
            self.data = data; self.image = image
        }
    }
    func save(edited: Data? = nil) {
        guard let data = edited ?? data else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { self.report("Нет разрешения на сохранение"); return }
            PHPhotoLibrary.shared().performChanges({ PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }) { success, error in
                self.report(success ? "Фото сохранено" : error?.localizedDescription ?? "Ошибка сохранения")
            }
        }
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
struct Preview: UIViewRepresentable {
    let camera: Camera
    let tap: (CGPoint, Bool) -> Void
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView(); v.preview.session = camera.session; v.preview.videoGravity = .resizeAspectFill
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hit(_:)))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.55
        tapGesture.require(toFail: hold)
        v.addGestureRecognizer(tapGesture); v.addGestureRecognizer(hold)
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) {
        context.coordinator.parent = self
        if let c = v.preview.connection {
            if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            // Keep preview geometry aligned with the unstabilized Vision stream. Optical stabilization is managed by the camera hardware.
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject {
        var parent: Preview
        init(_ parent: Preview) { self.parent = parent }
        @objc func hit(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? PreviewView else { return }
            let p = g.location(in: v); parent.camera.focus(v.preview.captureDevicePointConverted(fromLayerPoint: p)); parent.tap(p, false)
        }
        @objc func hold(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let v = g.view as? PreviewView else { return }
            let p = g.location(in: v); parent.camera.focus(v.preview.captureDevicePointConverted(fromLayerPoint:p),lock:true); parent.tap(p,true)
        }
    }
}
final class LevelSensor: ObservableObject {
    private let motion = CMMotionManager()
    @Published var angle = 0.0
    @Published var valid = false
    @Published var shaky = false
    private var filtered: Double?
    private var movement = 0.0
    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0/24.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let m else { return }
            let g = m.gravity, r = m.rotationRate, a = m.userAcceleration
            let valid = hypot(g.x,g.y) > 0.25
            if self.valid != valid { self.valid = valid }
            let raw = atan2(g.x,-g.y) * 180 / .pi
            if let prev = self.filtered {
                let delta = (raw-prev+540).truncatingRemainder(dividingBy:360)-180
                self.filtered = prev + delta*0.13
            } else { self.filtered = raw }
            if let f = self.filtered, abs(f-self.angle) > 0.22 { self.angle = f }
            let magnitude = sqrt(r.x*r.x+r.y*r.y+r.z*r.z) + 2*sqrt(a.x*a.x+a.y*a.y+a.z*a.z)
            self.movement = self.movement*0.82 + magnitude*0.18
            let shaky = self.shaky ? self.movement > 0.15 : self.movement > 0.28
            if self.shaky != shaky { self.shaky = shaky }
        }
    }
    func stop() { motion.stopDeviceMotionUpdates(); filtered = nil }
}
struct ContentView: View {
    @StateObject private var camera = Camera()
    @StateObject private var level = LevelSensor()
    @State private var showLevel = true
    @State private var ai = false
    @State private var pro = false
    @State private var parameter = "ISO"
    @State private var grid = false
    @State private var settings = false
    @State private var focus: CGPoint?
    @State private var evDragStart: Double?
    @State private var picked: PhotosPickerItem?
    @State private var timerSeconds = 0
    @State private var countdown = 0
    @State private var timerTask: Task<Void,Never>?
    @Environment(\.scenePhase) private var scenePhase
    private let mint = Color(red: 0.40, green: 0.88, blue: 0.72)
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    VStack(alignment:.leading,spacing:2) { Text("VELORA").font(.system(size: 17, weight: .light)).tracking(4); Text("NATIVE 0.5").font(.system(size:8,weight:.medium)).tracking(2).foregroundStyle(mint) }
                    Spacer()
                    Button { ai.toggle(); camera.enableAI(ai) } label: { Text("AI").font(.caption.bold()).foregroundStyle(ai ? mint : .white) }.disabled(!camera.aiAvailable)
                    Button { pro.toggle(); camera.enableHistogram(pro) } label: { Text("PRO").font(.caption.bold()).foregroundStyle(pro ? mint : .white) }
                    Button { grid.toggle() } label: { Image(systemName: "grid").foregroundStyle(grid ? mint : .white) }
                    Menu { ForEach([0,3,10],id:\.self) { seconds in Button(seconds == 0 ? "Без таймера" : "\(seconds) сек") { timerSeconds = seconds } } } label: { Image(systemName:"timer").foregroundStyle(timerSeconds > 0 ? mint : .white) }
                    Button { settings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                }.padding(.horizontal, 22).padding(.vertical, 10)
                GeometryReader { geo in
                    ZStack {
                        Preview(camera: camera) { p, _ in
                            withAnimation(.easeOut(duration:0.15)) { focus = p }
                        }
                        if grid {
                            Path { p in
                                for i in 1...2 { let x = geo.size.width * CGFloat(i)/3; let y = geo.size.height * CGFloat(i)/3; p.move(to: CGPoint(x:x,y:0)); p.addLine(to: CGPoint(x:x,y:geo.size.height)); p.move(to: CGPoint(x:0,y:y)); p.addLine(to: CGPoint(x:geo.size.width,y:y)) }
                            }.stroke(.white.opacity(0.35),lineWidth: 0.7).allowsHitTesting(false)
                        }
                        if showLevel && level.valid {
                            Rectangle().fill(abs(level.angle) < 2 ? mint : Color.white.opacity(0.65)).frame(width: 90,height: 2).rotationEffect(.degrees(-level.angle)).animation(.linear(duration:0.06),value:level.angle).position(x: geo.size.width/2,y:geo.size.height*0.52).allowsHitTesting(false)
                        }
                        if ai {
                            Image(systemName: "plus").font(.system(size: 22, weight: .light)).foregroundStyle(.white).position(x: geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false)
                            if let p = camera.target {
                                let w = max(geo.size.width, geo.size.height * camera.frameAspect)
                                let h = w / max(0.01,camera.frameAspect)
                                let x = geo.size.width/2 + (p.x-0.5)*w
                                let y = geo.size.height/2 + (p.y-0.5)*h
                                Circle().stroke(camera.balanced ? mint : .yellow,lineWidth: 2).frame(width: 32,height: 32).position(x:min(max(18,x),max(18,geo.size.width-18)),y:min(max(18,y),max(18,geo.size.height-18))).animation(.linear(duration:0.15),value:p).allowsHitTesting(false)
                            }
                            VStack(spacing:5) {
                                Text(camera.sceneLabel.uppercased()).font(.caption2.bold()).tracking(2).foregroundStyle(mint)
                                HStack { Image(systemName:camera.arrow); Text(camera.advice).font(.caption) }.foregroundStyle(camera.balanced ? mint : .white)
                                if !camera.zoomHint.isEmpty { Text(camera.zoomHint).font(.caption2).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.8)) }
                                if camera.brightWarning { Text("Света могут быть пересвечены • снизь EV").font(.caption2).foregroundStyle(.yellow) }
                                else if camera.darkWarning { Text("Мало света • удерживай телефон").font(.caption2).foregroundStyle(.yellow) }
                            }.padding(10).background(.black.opacity(0.73),in:RoundedRectangle(cornerRadius:14)).frame(maxHeight:.infinity,alignment:.top).padding(10).allowsHitTesting(false)
                        }
                        if ai { VStack { Spacer(); HStack { if camera.zoomSuggested { Button { camera.applySuggestedZoom() } label: { Label("Зум AI",systemImage:"plus.magnifyingglass").font(.caption.bold()).padding(10).background(.black.opacity(0.7),in:Capsule()) } }; Spacer(); Button { camera.newTarget() } label: { Image(systemName: "arrow.clockwise").padding(12).background(.black.opacity(0.7),in:Circle()) } } }.padding(10) }
                        if level.shaky && camera.steadyShot { VStack { Spacer(); Text("Удерживай телефон ровно").font(.caption2.bold()).padding(8).background(.black.opacity(0.7),in:Capsule()); }.padding(.bottom,12).allowsHitTesting(false) }
                        if let focus { focusOverlay(focus, size:geo.size) }
                        if camera.aeafLocked || camera.lockPending {
                            VStack { if ai { Spacer() }; Button { camera.unlockAEAF(); focus = nil } label: { Label(camera.lockPending ? "Фиксация…" : "БЛОК AE/AF",systemImage:"lock.fill").font(.caption2.bold()).padding(8).background(.yellow,in:Capsule()).foregroundStyle(.black) }; if !ai { Spacer() } }.padding(.vertical,10).frame(maxWidth:.infinity)
                        }
                        if countdown > 0 { Text("\(countdown)").font(.system(size:62,weight:.light,design:.rounded)).foregroundStyle(.white).shadow(radius:8).allowsHitTesting(false) }
                        if !camera.ready { ProgressView().tint(mint) }
                    }.clipShape(RoundedRectangle(cornerRadius: 18))
                }.padding(.horizontal, 8)
                HStack(spacing: 12) {
                    if camera.macroAvailable {
                        Button { camera.toggleMacro(); focus = nil } label: { Image(systemName:"leaf").font(.system(size:20)).frame(width:42,height:42).background(camera.macro ? mint : .white.opacity(0.10),in:Circle()).foregroundStyle(camera.macro ? .black : .white) }.disabled(camera.busy).accessibilityLabel("Макро")
                    }
                    ForEach(camera.lenses) { lens in
                        Button { focus = nil; camera.select(lens) } label: { Text(lens.title).font(.system(size: 15,weight: .semibold)).frame(width: 48,height:48).background(camera.selected == lens.id ? mint : Color.white.opacity(0.12),in: Circle()).foregroundStyle(camera.selected == lens.id ? .black : .white) }.disabled(camera.busy)
                    }
                }
                if pro { proPanel }
                if settings && !pro {
                    VStack(alignment: .leading, spacing: 6) {
                        if camera.maxZoom > 1 { Text("Приближение • \(camera.zoom, specifier: "%.1f")×").font(.caption); Slider(value: Binding(get:{camera.zoom},set:{camera.setZoom($0)}),in:1...camera.maxZoom).tint(mint) }
                        if camera.hasEV && !camera.manualExposureUI { Text("Экспозиция • \(camera.exposure, specifier: "%+.1f") EV").font(.caption); Slider(value: Binding(get:{camera.exposure},set:{camera.setEV($0)}),in:camera.minEV...camera.maxEV).tint(mint) }
                    }.padding(.horizontal,24)
                }
                Text(camera.macro ? "MACRO" : "PHOTO").font(.system(size: 11,weight:.semibold)).tracking(4).foregroundStyle(mint)
                ZStack {
                    Button { triggerCapture() } label: { ZStack { Circle().stroke(.white,lineWidth:2).frame(width:76,height:76); if countdown > 0 { RoundedRectangle(cornerRadius:6).fill(.white).frame(width:30,height:30) } else { Circle().fill(.white).frame(width:64,height:64) } } }.disabled(!camera.ready || camera.busy)
                    HStack { PhotosPicker(selection:$picked,matching:.images) { Image(systemName:"photo.on.rectangle").font(.system(size:22)).frame(width:48,height:48).background(.white.opacity(0.12),in:Circle()) }.disabled(camera.busy); Spacer(); Button { focus = nil; camera.flip() } label: { Image(systemName:"arrow.triangle.2.circlepath.camera").font(.system(size:23)).frame(width:48,height:48).background(.white.opacity(0.12),in:Circle()) }.disabled(camera.busy) }.padding(.horizontal,28)
                }.padding(.bottom,8)
            }.foregroundStyle(.white)
            if let image = camera.image, let data = camera.data {
                PhotoEditor(original:image, data:data, save:{ camera.save(edited:$0) }, close:{ camera.image = nil; camera.data = nil })
                    .transition(.opacity)
            }
        }.onAppear { camera.start(); level.start() }.onDisappear { cancelTimer(); camera.stop(); level.stop() }
        .onChange(of: camera.image != nil) { editing in
            if editing { cancelTimer(); camera.stop(); level.stop() }
            else if scenePhase == .active { camera.start(); level.start(); if ai { camera.newTarget() } }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active && camera.image == nil { camera.start(); level.start() }
            else { cancelTimer(); camera.stop(); level.stop() }
        }
        .onChange(of:picked) { item in
            guard let item else { return }
            Task { @MainActor in
                if let bytes = try? await item.loadTransferable(type:Data.self), let picture = UIImage(data:bytes) { camera.data = bytes; camera.image = picture }
                else { camera.report("Не удалось открыть фотографию") }
                picked = nil
            }
        }
        .alert("VELORA",isPresented:Binding(get:{ !camera.message.isEmpty },set:{ if !$0 { camera.message = "" } })) { Button("OK") { camera.message = "" } } message: { Text(camera.message) }
    }
    private func cancelTimer() { timerTask?.cancel(); timerTask = nil; countdown = 0 }
    private func triggerCapture() {
        if countdown > 0 { cancelTimer(); return }
        guard timerSeconds > 0 else { camera.capture(); return }
        countdown = timerSeconds
        timerTask = Task { @MainActor in
            while countdown > 0 {
                do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                countdown -= 1
            }
            timerTask = nil; camera.capture()
        }
    }
    private func focusOverlay(_ p:CGPoint, size:CGSize) -> some View {
        let x = min(max(35,p.x),max(35,size.width-35))
        let y = min(max(35,p.y),max(35,size.height-35))
        let sliderX = x + 60 < size.width - 24 ? x + 57 : x - 57
        let sliderY = min(max(65,y),max(65,size.height-65))
        return ZStack {
            RoundedRectangle(cornerRadius:7).stroke(camera.aeafLocked ? Color.yellow : mint,lineWidth:1.6).frame(width:65,height:65).position(x:x,y:y).allowsHitTesting(false)
            if camera.hasEV && !camera.manualExposureUI && camera.maxEV > camera.minEV {
                let fraction = max(0,min(1,(camera.exposure-camera.minEV)/(camera.maxEV-camera.minEV)))
                ZStack {
                    Capsule().fill(.black.opacity(0.45)).frame(width:36,height:116)
                    Capsule().fill(.white.opacity(0.6)).frame(width:2,height:92)
                    Image(systemName:"sun.max.fill").font(.system(size:20)).foregroundStyle(.yellow).offset(y:CGFloat(0.5-fraction)*82)
                }.frame(width:44,height:120).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                        if evDragStart == nil { evDragStart = camera.exposure }
                        let value = (evDragStart ?? camera.exposure) - Double(drag.translation.height)/45
                        let next = min(camera.maxEV,max(camera.minEV,value))
                        camera.exposure = next; camera.applyLive { camera.setEV(next) }
                    }.onEnded { _ in evDragStart = nil; camera.setEV(camera.exposure) })
                    .position(x:sliderX,y:sliderY).accessibilityLabel("Экспозиция")
                Text(String(format:"%+.1f EV",camera.exposure)).font(.caption2.monospacedDigit()).padding(4).background(.black.opacity(0.65),in:Capsule()).position(x:sliderX,y:min(size.height-10,sliderY+72)).allowsHitTesting(false)
            }
        }
    }
    private var proPanel: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                ForEach(["ISO","S","WB","TINT","MF","MORE"],id: \.self) { name in
                    Button { parameter = name } label: { Text(name).font(.caption2.bold()).frame(maxWidth:.infinity).padding(.vertical,8).background(parameter == name ? mint.opacity(0.22) : Color.white.opacity(0.06),in:RoundedRectangle(cornerRadius:7)).foregroundStyle(parameter == name ? mint : .white) }
                }
            }
            switch parameter {
            case "ISO":
                if camera.canISO { liveSlider("ISO \(Int(camera.iso))",value:$camera.iso,range:camera.isoLow...camera.isoHigh,action:camera.setManualExposure) } else { Text("ISO недоступно").font(.caption) }
            case "S":
                if camera.canISO { liveSlider("Выдержка \(String(format:"%.4f",pow(2.0,-camera.shutter))) с",value:$camera.shutter,range:camera.shutterLow...camera.shutterHigh,action:camera.setManualExposure) } else { Text("Выдержка недоступна").font(.caption) }
            case "WB":
                if camera.canWB { liveSlider("Баланс белого \(Int(camera.temperature)) K",value:$camera.temperature,range:2500...9000,action:camera.setWhiteBalance) } else { Text("WB недоступен").font(.caption) }
            case "TINT":
                if camera.canWB { liveSlider("Оттенок \(Int(camera.tint))",value:$camera.tint,range:-100...100,action:camera.setWhiteBalance) } else { Text("Оттенок недоступен").font(.caption) }
            case "MF":
                if camera.canFocus { liveSlider("Фокус \(String(format:"%.2f",camera.manualFocus))",value:$camera.manualFocus,range:0...1,action:camera.setManualFocus) } else { Text("Ручной фокус недоступен").font(.caption) }
            default:
                HStack { Button(showLevel ? "Уровень ✓" : "Уровень") { showLevel.toggle() }; Spacer(); Button(camera.mirror ? "Зеркало ✓" : "Зеркало") { camera.mirror.toggle() }; Spacer(); Button(camera.steadyShot ? "Качество ✓" : "Качество") { camera.steadyShot.toggle() } }.font(.caption2).padding(.vertical,8)
            }
            HStack {
                Button("AUTO") { camera.resetAuto(); focus = nil }.font(.caption.bold()).foregroundStyle(mint)
                Spacer()
                HStack(alignment:.bottom,spacing:2) { ForEach(0..<camera.histogram.count,id:\.self) { i in Rectangle().fill(mint.opacity(0.8)).frame(width:4,height:max(1,CGFloat(camera.histogram[i])*22)) } }.frame(height:22,alignment:.bottom)
                Spacer(); Button("Закрыть") { pro = false; camera.enableHistogram(false) }.font(.caption)
            }
        }.padding(8).background(Color.white.opacity(0.06),in:RoundedRectangle(cornerRadius:12)).padding(.horizontal,12)
    }
    private func liveSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, action: @escaping () -> Void) -> some View {
        VStack(spacing:2) {
            Text(title).font(.caption.monospacedDigit())
            Slider(value:Binding(get:{value.wrappedValue},set:{ value.wrappedValue = $0; camera.applyLive(action) }),in:range).tint(mint)
        }
    }

}

// MARK: - Non-destructive photo editor
private struct EditRecipe: Equatable {
    var filter = "Оригинал"
    var strength = 0.8
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var warmth = 0.0
    var sharpness = 0.0
    var vignette = 0.0
    var rotation = 0
    var crop = "Исходный"
    var auto = false
    var unchanged: Bool {
        filter == "Оригинал" && brightness == 0 && contrast == 1 && saturation == 1 && warmth == 0 && sharpness == 0 && vignette == 0 && rotation == 0 && crop == "Исходный" && !auto
    }
}

private final class EditEngine {
    static let shared = EditEngine()
    let queue = DispatchQueue(label:"velora.editor",qos:.userInitiated)
    private let context = CIContext(options:[.cacheIntermediates:false])
    private var cachedPreview: CIImage?
    private var cachedData: Data?
    private func previewSource(_ data:Data) -> CIImage? {
        if cachedData == data, let cachedPreview { return cachedPreview }
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1200] as CFDictionary) else { return nil }
        let image = CIImage(cgImage:cg); cachedData = data; cachedPreview = image; return image
    }
    func clear() { queue.async { self.cachedData = nil; self.cachedPreview = nil; self.context.clearCaches() } }
    func render(_ data:Data, recipe r:EditRecipe, full:Bool) -> UIImage? {
        guard var img = full ? CIImage(data:data,options:[.applyOrientationProperty:true]) : previewSource(data) else { return nil }
        if r.auto {
            for f in img.autoAdjustmentFilters(options:[.enhance:true,.redEye:false,.crop:false,.level:false]) {
                f.setValue(img,forKey:kCIInputImageKey); if let result = f.outputImage { img = result }
            }
        }
        let base = img
        let filterName: String? = ["Кино":"CIPhotoEffectProcess", "Плёнка":"CIPhotoEffectTransfer", "Винтаж":"CIPhotoEffectInstant", "Моно":"CIPhotoEffectNoir", "Мягкий":"CIPhotoEffectFade", "Контраст":"CIPhotoEffectChrome"][r.filter]
        if let filterName, r.strength > 0 {
            let filtered = img.applyingFilter(filterName)
            img = base.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:filtered,kCIInputTimeKey:r.strength]).cropped(to:base.extent)
        }
        img = img.applyingFilter("CIColorControls",parameters:[kCIInputBrightnessKey:r.brightness,kCIInputContrastKey:r.contrast,kCIInputSaturationKey:r.saturation])
        if r.warmth != 0 {
            img = img.applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:6500-r.warmth*2200,y:0)])
        }
        if r.sharpness > 0 { img = img.applyingFilter("CISharpenLuminance",parameters:[kCIInputSharpnessKey:r.sharpness]) }
        if r.vignette > 0 { img = img.applyingFilter("CIVignette",parameters:[kCIInputIntensityKey:r.vignette,kCIInputRadiusKey:1.5]) }
        if r.rotation != 0 { img = img.transformed(by:CGAffineTransform(rotationAngle:-CGFloat(r.rotation)*CGFloat.pi/2)) }
        let extent = img.extent
        if let ratio:CGFloat = ["1:1":1,"4:5":0.8,"3:4":0.75,"16:9":16.0/9.0][r.crop] {
            let w = min(extent.width,extent.height*ratio), h = w/ratio
            img = img.cropped(to:CGRect(x:extent.midX-w/2,y:extent.midY-h/2,width:w,height:h))
        }
        let rect = img.extent.integral
        guard !rect.isInfinite, !rect.isEmpty, let cg = context.createCGImage(img,from:rect) else { return nil }
        return UIImage(cgImage:cg)
    }
}

private struct PhotoEditor: View {
    let original:UIImage
    let data:Data
    let save:(Data?) -> Void
    let close:() -> Void
    @State private var recipe = EditRecipe()
    @State private var rendered:UIImage?
    @State private var originalPreview:UIImage?
    @State private var before = false
    @State private var exporting = false
    @State private var showError = false
    @State private var tool = "Фильтры"
    @State private var pending:DispatchWorkItem?
    @State private var revision = UUID()
    private let mint = Color(red:0.40,green:0.88,blue:0.72)
    private let filters = ["Оригинал","Кино","Плёнка","Винтаж","Моно","Мягкий","Контраст"]
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing:12) {
                HStack {
                    Button(action:close) { Image(systemName:"xmark").font(.system(size:17,weight:.medium)).frame(width:40,height:40).background(.white.opacity(0.08),in:Circle()) }.disabled(exporting)
                    Spacer(); VStack(spacing:3) { Text("VELORA").tracking(4).font(.system(size:16,weight:.light)); Text("STUDIO").font(.system(size:9,weight:.medium)).tracking(3).foregroundStyle(mint) }; Spacer()
                    Button(action:export) { if exporting { ProgressView().tint(.black).padding(.horizontal,14).padding(.vertical,10) } else { Text("Сохранить").font(.caption.bold()).padding(.horizontal,13).padding(.vertical,10) } }.background(mint,in:Capsule()).foregroundStyle(.black).disabled(exporting)
                }.padding(.horizontal,16)
                GeometryReader { geo in
                    ZStack(alignment:.bottomTrailing) {
                        Color(white:0.05)
                        Image(uiImage:before ? (originalPreview ?? original) : (rendered ?? originalPreview ?? original)).resizable().scaledToFit().frame(width:geo.size.width,height:geo.size.height)
                        Button { before.toggle() } label: { Label(before ? "Оригинал" : "До / после",systemImage:"circle.lefthalf.filled").font(.caption2.bold()).padding(9).background(.black.opacity(0.75),in:Capsule()) }.padding(10)
                    }.clipShape(RoundedRectangle(cornerRadius:15))
                }.padding(.horizontal,8)
                HStack(spacing:7) {
                    Button { recipe.auto.toggle() } label: { Label("Авто",systemImage:"wand.and.stars").font(.caption.bold()).padding(10).background(recipe.auto ? mint.opacity(0.25) : .white.opacity(0.08),in:Capsule()).foregroundStyle(recipe.auto ? mint : .white) }
                    Spacer()
                    Button { recipe = EditRecipe(); before = false } label: { Label("Сброс",systemImage:"arrow.counterclockwise").font(.caption).padding(8) }
                }.padding(.horizontal,16)
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:6) { ForEach(["Фильтры","Свет","Цвет","Детали","Кадр"],id:\.self) { t in Button { tool = t } label: { Text(t).font(.caption.bold()).padding(.horizontal,13).padding(.vertical,10).background(tool == t ? mint : .white.opacity(0.08),in:Capsule()).foregroundStyle(tool == t ? .black : .white) } } }.padding(.horizontal,12)
                }
                editorControls
                Text("Оригинал не изменяется • обработка на устройстве").font(.system(size:10)).foregroundStyle(.secondary).padding(.bottom,6)
            }.foregroundStyle(.white)
        }.onAppear { schedulePreview(initial:true) }
        .onChange(of:recipe) { _ in schedulePreview() }
        .onDisappear { pending?.cancel(); EditEngine.shared.clear() }
        .alert("Не удалось обработать снимок",isPresented:$showError) { Button("OK",role:.cancel) {} }
    }
    @ViewBuilder private var editorControls: some View {
                Group {
                    switch tool {
                    case "Свет": VStack(spacing:6) { editSlider("Яркость",value:$recipe.brightness,range:-0.3...0.3); editSlider("Контраст",value:$recipe.contrast,range:0.5...1.6) }
                    case "Цвет": VStack(spacing:6) { editSlider("Насыщенность",value:$recipe.saturation,range:0...2); editSlider("Теплота",value:$recipe.warmth,range:-1...1) }
                    case "Детали": VStack(spacing:6) { editSlider("Резкость",value:$recipe.sharpness,range:0...1); editSlider("Виньетка",value:$recipe.vignette,range:0...2) }
                    case "Кадр": VStack(spacing:10) {
                        ScrollView(.horizontal,showsIndicators:false) { HStack { ForEach(["Исходный","1:1","4:5","3:4","16:9"],id:\.self) { ratio in Button { recipe.crop = ratio } label: { Text(ratio).font(.caption.bold()).padding(9).background(recipe.crop == ratio ? mint.opacity(0.25) : .white.opacity(0.08),in:RoundedRectangle(cornerRadius:8)) } } } }
                        Button { recipe.rotation = (recipe.rotation+1)%4 } label: { Label("Повернуть на 90°",systemImage:"rotate.right").font(.caption.bold()).padding(7) }
                    }
                    default: VStack(spacing:6) {
                        ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:7) { ForEach(filters,id:\.self) { f in Button { recipe.filter = f } label: { VStack(spacing:5) { Image(systemName:f == "Оригинал" ? "circle" : "camera.filters").font(.system(size:20)).frame(width:55,height:40).background(recipe.filter == f ? mint.opacity(0.22) : .white.opacity(0.07),in:RoundedRectangle(cornerRadius:9)); Text(f).font(.system(size:10)) }.foregroundStyle(recipe.filter == f ? mint : .white) } } } }
                        editSlider("Интенсивность",value:$recipe.strength,range:0...1).disabled(recipe.filter == "Оригинал")
                    }
                    }
                }.padding(.horizontal,18).frame(height:126,alignment:.top)
    }
    private func editSlider(_ title:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        VStack(spacing:0) {
            HStack { Text(title); Spacer(); Text(String(format:"%.2f",value.wrappedValue)).monospacedDigit() }.font(.caption2)
            Slider(value:value,in:range).tint(mint)
        }
    }
    private func schedulePreview(initial:Bool = false) {
        pending?.cancel()
        let token = UUID(); revision = token; let snapshot = recipe
        let bytes = data
        let work = DispatchWorkItem {
            let engine = EditEngine.shared
            let base = initial ? engine.render(bytes,recipe:EditRecipe(),full:false) : nil
            let image = engine.render(bytes,recipe:snapshot,full:false)
            DispatchQueue.main.async {
                if let base { originalPreview = base }
                if revision == token { rendered = image }
            }
        }
        pending = work
        EditEngine.shared.queue.asyncAfter(deadline:.now()+(initial ? 0 : 0.12),execute:work)
    }
    private func export() {
        guard !exporting else { return }
        if recipe.unchanged { save(nil); return }
        exporting = true
        let bytes = data, snapshot = recipe
        EditEngine.shared.queue.async {
            let result = autoreleasepool { EditEngine.shared.render(bytes,recipe:snapshot,full:true)?.jpegData(compressionQuality:0.96) }
            DispatchQueue.main.async {
                exporting = false
                if let result { save(result) } else { showError = true }
            }
        }
    }
}
