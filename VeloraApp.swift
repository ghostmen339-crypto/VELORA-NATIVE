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
    func enableAI(_ enabled: Bool) {
        analysisQueue.async { self.analysisEnabled = enabled }
        if !enabled { target = nil; balanced = false }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastAnalysis > 0.5, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysis = now
        var bins = Array(repeating: 0.0, count: 16)
        if CVPixelBufferIsPlanar(buffer) {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let p = base.assumingMemoryBound(to: UInt8.self)
                let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0), stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                for y in Swift.stride(from: 0, to: h, by: 12) {
                    for x in Swift.stride(from: 0, to: w, by: 12) { bins[Int(p[y * stride + x]) / 16] += 1 }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        let total = max(1, bins.reduce(0,+)), peak = max(1, bins.max() ?? 1)
        let normalized = bins.map { $0 / peak }
        DispatchQueue.main.async { self.histogram = normalized }
        guard analysisEnabled else { return }
        let face = VNDetectFaceRectanglesRequest()
        let salient = VNGenerateAttentionBasedSaliencyImageRequest()
        let horizon = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        do { try handler.perform([face, salient, horizon]) } catch { return }
        let rect = face.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })?.boundingBox ?? salient.results?.first?.salientObjects?.first?.boundingBox
        var hint = "Ищем главный объект", symbol = "viewfinder", good = false
        var point: CGPoint? = nil
        if let r = rect {
            let x = r.midX, y = 1 - r.midY
            let tx: CGFloat = x < 0.5 ? 1.0/3.0 : 2.0/3.0
            let ty: CGFloat = 1.0/3.0
            point = CGPoint(x: tx, y: ty)
            if abs(x-tx) > 0.08 { hint = x > tx ? "Поверни камеру вправо" : "Поверни камеру влево"; symbol = x > tx ? "arrow.right" : "arrow.left" }
            else if abs(y-ty) > 0.12 { hint = y > ty ? "Опусти камеру" : "Подними камеру"; symbol = y > ty ? "arrow.down" : "arrow.up" }
            else if r.width < 0.15 { hint = "Попробуй приблизить объект"; symbol = "plus.magnifyingglass" }
            else if r.width > 0.85 { hint = "Попробуй уменьшить зум"; symbol = "minus.magnifyingglass" }
            else { hint = "Композиция сбалансирована"; symbol = "checkmark.circle"; good = true }
        }
        if let a = horizon.results?.first?.angle, abs(a) > 0.07 { hint = "Выровняй горизонт"; symbol = "rotate.right"; good = false }
        if bins[15] / total > 0.18 { hint = "Яркие области: попробуй снизить EV"; symbol = "sun.max"; good = false }
        DispatchQueue.main.async {
            self.advice = hint; self.arrow = symbol; self.target = point; self.balanced = good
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
                self.analysisOutput.alwaysDiscardsLateVideoFrames = true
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
            return true
        } catch { report(error.localizedDescription); return false }
    }
    func select(_ lens: Lens) { queue.async { self.change(lens) } }
    func flip() { let target = !front; queue.async { self.discover(front: target) } }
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
        queue.async {
            guard self.session.isRunning, self.input != nil else { DispatchQueue.main.async { self.busy = false }; return }
            if let c = self.output.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirrorPhoto && self.input?.device.position == .front
            }
            let settings = AVCapturePhotoSettings()
            settings.maxPhotoDimensions = self.output.maxPhotoDimensions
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
        if let c = v.preview.connection, c.isVideoOrientationSupported { c.videoOrientation = .portrait }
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
    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let g = m?.gravity else { return }
            self?.valid = hypot(g.x,g.y) > 0.25
            self?.angle = atan2(g.x,-g.y) * 180 / .pi
        }
    }
    func stop() { motion.stopDeviceMotionUpdates() }
}
struct ContentView: View {
    @StateObject private var camera = Camera()
    @StateObject private var level = LevelSensor()
    @State private var showLevel = true
    @State private var ai = false
    @State private var pro = false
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
                    Button { pro = true } label: { Text("PRO").font(.caption.bold()).foregroundStyle(mint) }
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
                            if let p = camera.target { Circle().stroke(camera.balanced ? mint : .white,lineWidth: 2).frame(width: 28,height: 28).position(x:p.x*geo.size.width,y:p.y*geo.size.height).allowsHitTesting(false) }
                            VStack { HStack { Image(systemName:camera.arrow); Text(camera.advice).font(.caption) }.padding(10).background(.black.opacity(0.75),in: Capsule()).foregroundStyle(camera.balanced ? mint : .white); Spacer() }.padding(12).allowsHitTesting(false)
                        }
                        if let focus { RoundedRectangle(cornerRadius: 6).stroke(mint,lineWidth: 1.5).frame(width: 64,height:64).position(focus).allowsHitTesting(false) }
                        if !camera.ready { ProgressView().tint(mint) }
                    }.clipShape(RoundedRectangle(cornerRadius: 18))
                }.padding(.horizontal, 8)
                HStack(spacing: 12) {
                    ForEach(camera.lenses) { lens in
                        Button { camera.select(lens) } label: { Text(lens.title).font(.system(size: 15,weight: .semibold)).frame(width: 48,height:48).background(camera.selected == lens.id ? mint : Color.white.opacity(0.12),in: Circle()).foregroundStyle(camera.selected == lens.id ? .black : .white) }.disabled(camera.busy)
                    }
                }
                if settings {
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
        .sheet(isPresented: $pro) {
            NavigationStack {
                Form {
                    Section("Профессиональная камера") {
                        Toggle("Электронный горизонт",isOn:$showLevel)
                        Toggle("Зеркальное селфи",isOn:$camera.mirror)
                        Button("Вернуть автоматические настройки") { camera.resetAuto() }
                    }
                    if camera.canWB {
                        Section("Баланс белого") {
                            Text("Температура: \(Int(camera.temperature)) K")
                            Slider(value:$camera.temperature,in:2500...9000,onEditingChanged:{ if !$0 { camera.setWhiteBalance() } })
                            Text("Оттенок: \(Int(camera.tint))")
                            Slider(value:$camera.tint,in:-100...100,onEditingChanged:{ if !$0 { camera.setWhiteBalance() } })
                        }
                    }
                    if camera.canISO {
                        Section("Ручная экспозиция") {
                            Text("ISO \(Int(camera.iso))")
                            Slider(value:$camera.iso,in:camera.isoLow...camera.isoHigh,onEditingChanged:{ if !$0 { camera.setManualExposure() } })
                            Text("Выдержка: \(pow(2.0,-camera.shutter),specifier:"%.4f") с")
                            Slider(value:$camera.shutter,in:camera.shutterLow...camera.shutterHigh,onEditingChanged:{ if !$0 { camera.setManualExposure() } })
                        }
                    }
                    if camera.canFocus {
                        Section("Ручной фокус") {
                            Slider(value:$camera.manualFocus,in:0...1,onEditingChanged:{ if !$0 { camera.setManualFocus() } })
                        }
                    }
                    Section("Гистограмма яркости") {
                        HStack(alignment:.bottom,spacing:3) { ForEach(0..<camera.histogram.count,id:\.self) { i in Rectangle().fill(mint).frame(height:max(1,CGFloat(camera.histogram[i])*65)) } }.frame(height:70,alignment:.bottom)
                    }
                }.navigationTitle("VELORA PRO").toolbar { ToolbarItem(placement:.confirmationAction) { Button("Готово") { pro = false } } }
            }.preferredColorScheme(.dark)
        }
        .alert("VELORA",isPresented:Binding(get:{ !camera.message.isEmpty },set:{ if !$0 { camera.message = "" } })) { Button("OK") { camera.message = "" } } message: { Text(camera.message) }
    }
}
