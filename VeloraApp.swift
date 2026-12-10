import SwiftUI
import AVFoundation
import Photos
import UIKit
import Vision
import CoreMotion
import CoreImage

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
    private var tracker: VNTrackObjectRequest?
    private var sequence = VNSequenceRequestHandler()
    private var goalOffset = CGPoint.zero
    private var targetLost = false
    private var lastPoint: CGPoint?
    private var lastGood = false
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
        lastPoint = nil; lastGood = false; lastAnalysis = 0
    }
    func enableAI(_ enabled: Bool) {
        analysisQueue.async { self.analysisEnabled = enabled; self.resetTracking() }
        target = nil; balanced = false; advice = "Поиск композиции…"; arrow = "viewfinder"
    }
    func enableHistogram(_ enabled: Bool) { analysisQueue.async { self.histogramEnabled = enabled } }
    func newTarget() {
        target = nil; balanced = false; advice = "Поиск композиции…"; arrow = "viewfinder"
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
        guard now - lastAnalysis >= 0.18 else { return }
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
            let bright = bins[15] / max(1, bins.reduce(0,+)) > 0.18
            DispatchQueue.main.async { self.histogram = normalized; self.frameAspect = aspect; self.brightWarning = bright }
        }
        guard analysisEnabled, !targetLost else { return }
        if tracker == nil {
            let face = VNDetectFaceRectanglesRequest()
            let salient = VNGenerateAttentionBasedSaliencyImageRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
            do { try handler.perform([face, salient]) } catch { loseTarget(); return }
            let rect = face.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })?.boundingBox ?? salient.results?.first?.salientObjects?.first?.boundingBox
            guard let r = rect, r.width > 0.025, r.height > 0.025 else { loseTarget(); return }
            // Keep the initial composition offset; do not choose a new third every frame.
            let third: CGFloat = r.midX < 0.5 ? 1.0/3.0 : 2.0/3.0
            goalOffset = CGPoint(x: third - 0.5, y: -1.0/6.0)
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
        DispatchQueue.main.async { self.target = nil; self.balanced = false; self.arrow = "viewfinder"; self.advice = "Цель потеряна — нажми ↻" }
    }
    private func publishTarget(_ r: CGRect, aspect: CGFloat) {
        let raw = CGPoint(x: r.midX - goalOffset.x, y: 1-r.midY - goalOffset.y)
        let point = lastPoint.map { CGPoint(x: $0.x + (raw.x-$0.x)*0.7, y: $0.y + (raw.y-$0.y)*0.7) } ?? raw
        lastPoint = point
        let dx = raw.x-0.5, dy = raw.y-0.5
        let good = abs(dx) < 0.045 && abs(dy) < 0.045
        let buzz = good && !lastGood; lastGood = good
        var hint = "Композиция готова", symbol = "checkmark.circle"
        if !good {
            if abs(dx) > abs(dy) { hint = dx > 0 ? "Поверни вправо" : "Поверни влево"; symbol = dx > 0 ? "arrow.right" : "arrow.left" }
            else { hint = dy > 0 ? "Опусти камеру" : "Подними камеру"; symbol = dy > 0 ? "arrow.down" : "arrow.up" }
        } else if r.width < 0.12 { hint = "Можно попробовать приблизить"; symbol = "plus.magnifyingglass" }
        else if r.width > 0.85 { hint = "Можно попробовать отойти"; symbol = "minus.magnifyingglass" }
        DispatchQueue.main.async {
            self.frameAspect = aspect; self.target = point; self.advice = hint; self.arrow = symbol; self.balanced = good
            if buzz { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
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
        let i = Float(iso), seconds = pow(2.0, -shutter)
        queue.async {
            guard let d = self.input?.device, d.isExposureModeSupported(.custom) else { return }
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                let f = d.activeFormat
                let duration = max(f.minExposureDuration.seconds,min(seconds,f.maxExposureDuration.seconds))
                d.setExposureModeCustom(duration: CMTime(seconds: duration, preferredTimescale: 1000000), iso: max(f.minISO,min(i,f.maxISO)), completionHandler: nil)
                self.manualExposure = true
            } catch { self.report(error.localizedDescription) }
        }
    }
    func setManualFocus() {
        let p = Float(manualFocus)
        queue.async {
            guard let d = self.input?.device, d.isFocusModeSupported(.locked), d.isLockingFocusWithCustomLensPositionSupported else { return }
            do { try d.lockForConfiguration(); defer { d.unlockForConfiguration() }; d.setFocusModeLocked(lensPosition:p, completionHandler:nil); self.manualLens = true }
            catch { self.report(error.localizedDescription) }
        }
    }
    func resetAuto() {
        pendingControl?.cancel()
        queue.async {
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
        if change(first) { DispatchQueue.main.async { self.lenses = found; self.front = front } }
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
            self.manualExposure = false; self.manualLens = false
            if let c = analysisOutput.connection(with: .video) {
                if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = d.position == .front }
            }
            DispatchQueue.main.async {
                self.canWB = d.isWhiteBalanceModeSupported(.locked)
                self.canISO = d.isExposureModeSupported(.custom)
                self.canFocus = d.isFocusModeSupported(.locked) && d.isLockingFocusWithCustomLensPositionSupported
                self.isoLow = Double(d.activeFormat.minISO); self.isoHigh = max(self.isoLow+1,Double(d.activeFormat.maxISO)); self.iso = Double(d.iso)
                self.shutterLow = -log2(max(0.000001,d.activeFormat.maxExposureDuration.seconds)); self.shutterHigh = max(self.shutterLow+0.01,-log2(max(0.000001,d.activeFormat.minExposureDuration.seconds))); self.shutter = min(self.shutterHigh,max(self.shutterLow,-log2(max(0.000001,d.exposureDuration.seconds))))
                self.manualFocus = Double(d.lensPosition)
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
    func select(_ lens: Lens) { newTarget(); queue.async { self.change(lens) } }
    func flip() { newTarget(); let target = !front; queue.async { self.discover(front: target) } }
    func setZoom(_ value: Double) {
        zoom = value
        queue.async {
            guard let d = self.input?.device else { return }
            do { try d.lockForConfiguration(); d.videoZoomFactor = max(d.minAvailableVideoZoomFactor,min(CGFloat(value),d.maxAvailableVideoZoomFactor)); d.unlockForConfiguration() }
            catch { self.report(error.localizedDescription) }
        }
    }
    func setEV(_ value: Double) {
        exposure = value
        queue.async {
            guard let d = self.input?.device else { return }
            do { try d.lockForConfiguration(); d.setExposureTargetBias(max(d.minExposureTargetBias,min(Float(value),d.maxExposureTargetBias)), completionHandler: nil); d.unlockForConfiguration() }
            catch { self.report(error.localizedDescription) }
        }
    }
    func focus(_ point: CGPoint) {
        queue.async {
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration()
                if !self.manualLens && d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = point; d.focusMode = .autoFocus }
                if !self.manualExposure && d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) { d.exposurePointOfInterest = point; d.exposureMode = .continuousAutoExposure }
                d.unlockForConfiguration()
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
            settings.photoQualityPrioritization = preferQuality ? self.output.maxPhotoQualityPrioritization : .speed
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
    func save() {
        guard let data else { return }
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
    let tap: (CGPoint) -> Void
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView(); v.preview.session = camera.session; v.preview.videoGravity = .resizeAspectFill
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hit(_:))))
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) {
        context.coordinator.parent = self
        if let c = v.preview.connection {
            if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            if c.isVideoStabilizationSupported && c.preferredVideoStabilizationMode != .standard { c.preferredVideoStabilizationMode = .standard }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject {
        var parent: Preview
        init(_ parent: Preview) { self.parent = parent }
        @objc func hit(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? PreviewView else { return }
            let p = g.location(in: v); parent.camera.focus(v.preview.captureDevicePointConverted(fromLayerPoint: p)); parent.tap(p)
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
        motion.deviceMotionUpdateInterval = 1.0/30.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let m else { return }
            let g = m.gravity, r = m.rotationRate, a = m.userAcceleration
            let valid = hypot(g.x,g.y) > 0.25
            if self.valid != valid { self.valid = valid }
            let raw = atan2(g.x,-g.y) * 180 / .pi
            if let prev = self.filtered {
                let delta = (raw-prev+540).truncatingRemainder(dividingBy:360)-180
                self.filtered = prev + delta*0.16
            } else { self.filtered = raw }
            if let f = self.filtered, abs(f-self.angle) > 0.12 { self.angle = f }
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
    @State private var focusToken = UUID()
    private let mint = Color(red: 0.40, green: 0.88, blue: 0.72)
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text("VELORA").font(.system(size: 19, weight: .light)).tracking(5)
                    Spacer()
                    Button { ai.toggle(); camera.enableAI(ai) } label: { Text("AI").font(.caption.bold()).foregroundStyle(ai ? mint : .white) }.disabled(!camera.aiAvailable)
                    Button { pro.toggle(); camera.enableHistogram(pro) } label: { Text("PRO").font(.caption.bold()).foregroundStyle(pro ? mint : .white) }
                    Button { grid.toggle() } label: { Image(systemName: "grid").foregroundStyle(grid ? mint : .white) }
                    Button { settings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                }.padding(.horizontal, 22).padding(.vertical, 10)
                GeometryReader { geo in
                    ZStack {
                        Preview(camera: camera) { p in
                            let token = UUID(); focusToken = token; withAnimation { focus = p }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if focusToken == token { withAnimation { focus = nil } } }
                        }
                        if grid {
                            Path { p in
                                for i in 1...2 { let x = geo.size.width * CGFloat(i)/3; let y = geo.size.height * CGFloat(i)/3; p.move(to: CGPoint(x:x,y:0)); p.addLine(to: CGPoint(x:x,y:geo.size.height)); p.move(to: CGPoint(x:0,y:y)); p.addLine(to: CGPoint(x:geo.size.width,y:y)) }
                            }.stroke(.white.opacity(0.35),lineWidth: 0.7).allowsHitTesting(false)
                        }
                        if showLevel && level.valid {
                            Rectangle().fill(abs(level.angle) < 2 ? mint : Color.white.opacity(0.65)).frame(width: 90,height: 2).rotationEffect(.degrees(-level.angle)).position(x: geo.size.width/2,y:geo.size.height*0.52).allowsHitTesting(false)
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
                            VStack(spacing:4) { HStack { Image(systemName:camera.arrow); Text(camera.advice).font(.caption) }.padding(10).background(.black.opacity(0.75),in: Capsule()).foregroundStyle(camera.balanced ? mint : .white); if camera.brightWarning { Text("Яркие области — проверь EV").font(.caption2).padding(5).background(.black.opacity(0.65),in:Capsule()) }; Spacer() }.padding(12).allowsHitTesting(false)
                        }
                        if ai { VStack { Spacer(); HStack { Spacer(); Button { camera.newTarget() } label: { Image(systemName: "arrow.clockwise").padding(12).background(.black.opacity(0.7),in:Circle()) } } }.padding(10) }
                        if level.shaky && camera.steadyShot { VStack { Spacer(); Text("Удерживай телефон ровно").font(.caption2.bold()).padding(8).background(.black.opacity(0.7),in:Capsule()); }.padding(.bottom,12).allowsHitTesting(false) }
                        if let focus { RoundedRectangle(cornerRadius: 6).stroke(mint,lineWidth: 1.5).frame(width: 64,height:64).position(focus).allowsHitTesting(false) }
                        if !camera.ready { ProgressView().tint(mint) }
                    }.clipShape(RoundedRectangle(cornerRadius: 18))
                }.padding(.horizontal, 8)
                HStack(spacing: 12) {
                    ForEach(camera.lenses) { lens in
                        Button { camera.select(lens) } label: { Text(lens.title).font(.system(size: 15,weight: .semibold)).frame(width: 48,height:48).background(camera.selected == lens.id ? mint : Color.white.opacity(0.12),in: Circle()).foregroundStyle(camera.selected == lens.id ? .black : .white) }.disabled(camera.busy)
                    }
                }
                if pro { proPanel }
                if settings && !pro {
                    VStack(alignment: .leading, spacing: 6) {
                        if camera.maxZoom > 1 { Text("Приближение • \(camera.zoom, specifier: "%.1f")×").font(.caption); Slider(value: Binding(get:{camera.zoom},set:{camera.setZoom($0)}),in:1...camera.maxZoom).tint(mint) }
                        if camera.hasEV { Text("Экспозиция • \(camera.exposure, specifier: "%+.1f") EV").font(.caption); Slider(value: Binding(get:{camera.exposure},set:{camera.setEV($0)}),in:camera.minEV...camera.maxEV).tint(mint) }
                    }.padding(.horizontal,24)
                }
                Text("PHOTO").font(.system(size: 11,weight:.semibold)).tracking(4).foregroundStyle(mint)
                ZStack {
                    Button { camera.capture() } label: { ZStack { Circle().stroke(.white,lineWidth:2).frame(width:76,height:76); Circle().fill(.white).frame(width:64,height:64) } }.disabled(!camera.ready || camera.busy)
                    HStack { Spacer(); Button { camera.flip() } label: { Image(systemName:"arrow.triangle.2.circlepath.camera").font(.system(size:23)).frame(width:48,height:48).background(.white.opacity(0.12),in:Circle()) }.disabled(camera.busy) }.padding(.horizontal,28)
                }.padding(.bottom,8)
            }.foregroundStyle(.white)
            if let image = camera.image {
                Color.black.ignoresSafeArea()
                VStack(spacing: 16) {
                    HStack { Button("Закрыть") { camera.image = nil; camera.data = nil }; Spacer(); Text("СНИМОК").tracking(3); Spacer(); Button("Сохранить") { camera.save() }.foregroundStyle(mint) }.padding()
                    Image(uiImage:image).resizable().scaledToFit()
                    Spacer(minLength: 0)
                }
            }
        }.onAppear { camera.start(); level.start() }.onDisappear { camera.stop(); level.stop() }
        .alert("VELORA",isPresented:Binding(get:{ !camera.message.isEmpty },set:{ if !$0 { camera.message = "" } })) { Button("OK") { camera.message = "" } } message: { Text(camera.message) }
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
                Button("AUTO") { camera.resetAuto() }.font(.caption.bold()).foregroundStyle(mint)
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
