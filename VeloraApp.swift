import SwiftUI
import AVFoundation
import Photos
import UIKit

@main struct VeloraApp: App {
    var body: some Scene { WindowGroup { ContentView().preferredColorScheme(.dark) } }
}

struct Lens: Identifiable {
    let device: AVCaptureDevice
    let title: String
    var id: String { device.uniqueID }
}

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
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
            DispatchQueue.main.async {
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
                if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = point; d.focusMode = .autoFocus }
                if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) { d.exposurePointOfInterest = point; d.exposureMode = .continuousAutoExposure }
                d.unlockForConfiguration()
            } catch { self.report(error.localizedDescription) }
        }
    }
    func capture() {
        guard ready && !busy else { return }; busy = true
        queue.async {
            guard self.session.isRunning, self.input != nil else { DispatchQueue.main.async { self.busy = false }; return }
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
struct ContentView: View {
    @StateObject private var camera = Camera()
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
        }.onAppear { camera.start() }.onDisappear { camera.stop() }
        .alert("VELORA",isPresented:Binding(get:{ !camera.message.isEmpty },set:{ if !$0 { camera.message = "" } })) { Button("OK") { camera.message = "" } } message: { Text(camera.message) }
    }
}
