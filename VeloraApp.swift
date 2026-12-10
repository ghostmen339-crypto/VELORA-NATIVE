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
    var baseZoom: CGFloat = 1
    var id: String { device.uniqueID + title }
    var displayZoom: Double { Double(title.replacingOccurrences(of: "×", with: "")) ?? 1 }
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
    private var referenceAnchor: CGRect?
    private var winningCrop: CGRect?
    private var trackedAnchor: CGRect?
    private var searchGeneration = 0
    private var searchTask: Task<Void,Never>?
    private var searchInFlight = false
    private var retryDelay = 0.0
    private let visionContext = CIContext(options:[.cacheIntermediates:false])
    private var styleWorker = "Auto"
    private var poseWorker = false
    private var poseLast = 0.0
    @Published var poseEnabled = false
    @Published var capturedFilm = "Оригинал"
    @Published var switching = false
    func setPose(_ enabled:Bool) { poseEnabled = enabled; if !enabled { posePoints = []; poseAdvice = "" }; analysisQueue.async { self.poseWorker = enabled } }

    private var toolsWorker = false
    private var zebraWorker = false
    private var peakingWorker = false
    private var filmWorker = "Оригинал"
    private var toolsLast = 0.0
    private var filmLast = 0.0
    private var currentLensBase: CGFloat = 1
    private var subjectObserver: NSObjectProtocol?
    private var photoDimensions: [CMVideoDimensions] = []
    private var rawTypes: [OSType] = []
    private var burstLeft = 0
    private var burstMirror = true
    private var burstResults: [(Data, UIImage, Double)] = []
    private var bestShotActive = false
    @Published var style = "Auto"
    @Published var cropGuide: CGRect?
    @Published var aiScore: Double?
    @Published var aiModel = false
    @Published var searching = false
    @Published var guideCount = 0
    @Published var alternatives: [CropPreview] = []
    @Published var posePoints: [CGPoint] = []
    @Published var poseAdvice = ""
    @Published var assistImage: UIImage?
    @Published var filmImage: UIImage?
    @Published var zebra = false
    @Published var peaking = false
    @Published var film = "Оригинал"
    @Published var rawAvailable = false
    @Published var rawMode = false
    @Published var proRawAvailable = false
    @Published var highResAvailable = false
    @Published var highRes = false
    @Published var megapixels = 12
    @Published var physicalNote = ""
    @Published var physicalOptics = false
    private var physicalWorker = false
    func togglePhysicalOptics() {
        guard !front,!busy,!switching else { return }
        physicalOptics.toggle(); switching=true; newTarget(); macro=false; macroReturnID=nil
        let physical=physicalOptics, desired=activeDisplayZoom
        queue.async { self.physicalWorker=physical; self.discover(front:false,preferred:desired); DispatchQueue.main.async { self.switching=false } }
    }
    @Published var bestShot = false
    @Published var bestShotNote = ""
    @Published var burstProgress = ""
    @Published var imageIsRaw = false
    @Published var actualPhotoSize = ""
    @Published var desiredZoom: Double = 1
    @Published var activeDisplayZoom: Double = 1
    @Published var minZoom = 1.0
    @Published var fullZoom = 1.0
    @Published var guideReason = ""
    @Published var capturePulse = 0
    @Published var flashOn = false
    @Published var flashAvailable = false
    @Published var liveFilmEnabled = false
    private var selectedLensBase: Double = 1
    private var maxNativeZoom: CGFloat = 1
    private var minNativeZoom: CGFloat = 1
    private var targetLost = false
    private var lastPoint: CGPoint?
    private var lastGood = false
    private var stableFrames = 0
    private var sceneKind = "Кадр"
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
        searchGeneration += 1; searchTask?.cancel(); searchTask = nil; searchInFlight = false
        tracker = nil; sequence = VNSequenceRequestHandler(); targetLost = false
        referenceAnchor = nil; trackedAnchor = nil; winningCrop = nil
        lastPoint = nil; lastGood = false; stableFrames = 0; lastAnalysis = 0; sceneKind = "Кадр"; retryDelay = 0
    }
    func setStyle(_ value: String) {
        style = value; analysisQueue.async { self.styleWorker = value; self.resetTracking() }; clearGuide()
    }
    private func clearGuide() {
        target = nil; cropGuide = nil; balanced = false; aiScore = nil; aiModel = false; guideCount = 0; alternatives = []; posePoints = []; poseAdvice = ""; guideReason = ""; searching = false
        advice = "Поиск композиции…"; arrow = "viewfinder"; sceneLabel = "Поиск сцены"; zoomHint = ""; zoomSuggested = false
    }
    func setTools() {
        let z = zebra, p = peaking, f = film
        liveFilmEnabled = f != "Оригинал"
        if !z && !p { assistImage = nil }; if f == "Оригинал" { filmImage = nil }
        analysisQueue.async { self.zebraWorker = z; self.peakingWorker = p; self.filmWorker = f; self.toolsWorker = z || p || f != "Оригинал" }
        updateAnalysisDelivery()
    }
    func enableAI(_ enabled: Bool) {
        aiUI = enabled; updateAnalysisDelivery()
        analysisQueue.async { self.analysisEnabled = enabled; self.resetTracking() }
        clearGuide()
    }
    func enableHistogram(_ enabled: Bool) {
        histogramUI = enabled; updateAnalysisDelivery()
        analysisQueue.async { self.histogramEnabled = enabled }
    }
    private func updateAnalysisDelivery() {
        let active = aiUI || histogramUI || zebra || peaking || film != "Оригинал"
        queue.async { self.deliveryEnabled = active; self.analysisOutput.connection(with:.video)?.isEnabled = active }
    }
    func newTarget() {
        clearGuide()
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
        guard analysisEnabled || histogramEnabled || toolsWorker, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        let interval = analysisEnabled ? 0.20 : toolsWorker ? 0.12 : 0.55
        guard now - lastAnalysis >= interval else { return }; lastAnalysis = now
        let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(max(1,CVPixelBufferGetHeight(buffer)))
        if now - lastHistogram >= 0.55 || toolsWorker {
            if let pixels = LumaFrame(buffer) {
                if now-lastHistogram >= 0.55 {
                    lastHistogram = now; let bins = pixels.histogram()
                    let peak = max(1,bins.max() ?? 1), count = max(1,bins.reduce(0,+))
                    let normalized = bins.map { $0/peak }; let bright = bins[15]/count > 0.16; let dark = (bins[0]+bins[1]+bins[2])/count > 0.65
                    DispatchQueue.main.async { self.histogram = normalized; self.frameAspect = aspect; self.brightWarning = bright; self.darkWarning = dark }
                }
                if toolsWorker && now-toolsLast > 0.16 {
                    toolsLast = now
                    let overlay = (zebraWorker || peakingWorker) ? pixels.overlay(zebra:zebraWorker, peaking:peakingWorker) : nil
                    DispatchQueue.main.async { if self.zebra || self.peaking { self.assistImage = overlay } }
                }
            }
        }
        if filmWorker != "Оригинал" && now-filmLast > (searchInFlight ? 0.40:0.16) {
            filmLast = now
            if let cg = smallImage(buffer, limit:540) {
                let img = CIImage(cgImage:cg), filtered = FilmLook.apply(img,name:filmWorker)
                if let rendered = visionContext.createCGImage(filtered,from:img.extent) {
                    let picture = UIImage(cgImage:rendered)
                    DispatchQueue.main.async { if self.film != "Оригинал" { self.filmImage = picture } }
                }
            }
        }
        guard analysisEnabled else { return }
        if poseWorker && now-poseLast>0.9, let small = smallImage(buffer,limit:480) {
            poseLast = now
            let request = VNDetectHumanBodyPoseRequest()
            if (try? VNImageRequestHandler(cgImage:small,orientation:.up,options:[:]).perform([request])) != nil {
                let result = CompositionEngine.pose(request.results?.first)
                DispatchQueue.main.async { if self.poseEnabled && self.aiUI { self.posePoints = result.0; self.poseAdvice = result.1 } }
            }
        }
        if targetLost && now < retryDelay { return }
        if targetLost { resetTracking() }
        if let req = tracker {
            do { try sequence.perform([req], on:buffer, orientation:.up) } catch { loseTarget(); return }
            guard let result = req.results?.first as? VNDetectedObjectObservation, result.confidence >= 0.42 else { loseTarget(); return }
            req.inputObservation = result; trackedAnchor = result.boundingBox
            if winningCrop != nil { publishTracked(aspect:aspect) }
            return
        }
        guard !searchInFlight, let pixels = LumaFrame(buffer), let cg = smallImage(buffer,limit:640) else { return }
        if pixels.contrast < 0.045 { loseTarget("Мало деталей — наведи на выразительный объект"); return }
        let faces = VNDetectFaceRectanglesRequest(), attention = VNGenerateAttentionBasedSaliencyImageRequest(), objects = VNGenerateObjectnessBasedSaliencyImageRequest(), classify = VNClassifyImageRequest(), people = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage:cg,orientation:.up,options:[:])
        do { try handler.perform([faces,attention,objects,classify,people]) } catch { loseTarget("Не удалось распознать сцену"); return }
        let faceRects = (faces.results ?? []).map { $0.boundingBox }
        let objectRects = (objects.results?.first?.salientObjects ?? []).map { $0.boundingBox }
        let attentionRects = (attention.results?.first?.salientObjects ?? []).map { $0.boundingBox }
        let labels = (classify.results ?? []).prefix(10).filter{$0.confidence > 0.08}.map{$0.identifier.lowercased()}.joined(separator:" ")
        let scene = CompositionEngine.scene(labels:labels, faces:faceRects.count, people:people.results?.count ?? 0)
        sceneKind = scene
        let subjectRects = !faceRects.isEmpty ? faceRects : (!objectRects.isEmpty ? objectRects : attentionRects)
        let pose = CompositionEngine.pose(people.results?.first)
        let anchor = CompositionEngine.anchor(subjects:subjectRects, pixels:pixels)
        guard let anchor else { loseTarget("Не вижу устойчивой цели — немного измени ракурс"); return }
        referenceAnchor = anchor; trackedAnchor = anchor
        let req = VNTrackObjectRequest(detectedObjectObservation:VNDetectedObjectObservation(boundingBox:anchor)); req.trackingLevel = .fast
        tracker = req
        do { try sequence.perform([req],on:buffer,orientation:.up) } catch { loseTarget(); return }
        searchInFlight = true; let token = searchGeneration; let style = styleWorker
        let candidates = CompositionEngine.candidates(pixels:pixels,subjects:subjectRects,faces:faceRects,scene:scene,style:style)
        DispatchQueue.main.async { guard self.aiUI else { return }; self.searching = true; self.sceneLabel = scene; self.advice = "Сравниваю варианты кадра…"; if !self.poseEnabled { self.posePoints = []; self.poseAdvice = "" } else { self.poseAdvice = pose.1 } }
        searchTask = Task.detached(priority:.utility) { [weak self] in
            let result = await CompositionEngine.choose(image:cg,candidates:candidates)
            guard !Task.isCancelled, let self else { return }
            self.analysisQueue.async {
                guard token == self.searchGeneration, self.analysisEnabled else { return }
                self.searchInFlight = false; self.winningCrop = result.rect
                DispatchQueue.main.async { guard self.aiUI else { return }; self.searching = false; self.aiScore = result.modelScore; self.aiModel = result.modelScore != nil; self.guideCount = result.count; self.guideReason = result.reason; self.alternatives = result.previews }
                self.publishTracked(aspect:aspect)
            }
        }
    }
    func chooseAlternative(_ choice:CropPreview) {
        guard aiUI else{return}
        analysisQueue.async {
            guard self.referenceAnchor != nil,self.trackedAnchor != nil,!self.targetLost else{return}
            self.winningCrop=choice.rect;self.lastPoint=nil;self.lastGood=false;self.stableFrames=0
            DispatchQueue.main.async { self.aiScore=choice.model;self.guideReason=choice.reason;self.balanced=false }
        }
    }
    private func smallImage(_ buffer:CVPixelBuffer,limit:CGFloat) -> CGImage? {
        let src = CIImage(cvPixelBuffer:buffer), scale = min(1,limit/max(src.extent.width,src.extent.height))
        let img = src.transformed(by:CGAffineTransform(scaleX:scale,y:scale)); return visionContext.createCGImage(img,from:img.extent)
    }
    private func loseTarget(_ message:String = "Цель потеряна — ищу новую") {
        searchGeneration += 1; searchTask?.cancel(); searchTask = nil; searchInFlight = false; targetLost = true; tracker = nil; winningCrop = nil; referenceAnchor = nil; trackedAnchor = nil; lastPoint = nil; lastGood = false; retryDelay = CACurrentMediaTime()+1.2
        DispatchQueue.main.async { guard self.aiUI else { return }; self.target = nil; self.cropGuide = nil; self.alternatives=[]; self.balanced = false; self.arrow = "viewfinder"; self.advice = message; self.zoomHint = ""; self.zoomSuggested = false; self.searching = false }
    }
    private func publishTracked(aspect:CGFloat) {
        guard let reference = referenceAnchor, let tracked = trackedAnchor, let crop = winningCrop else { return }
        // Vision uses bottom-left coordinates; crop and preview use top-left.
        let sx = min(1.8,max(0.55,tracked.width/max(0.015,reference.width)))
        let sy = min(1.8,max(0.55,tracked.height/max(0.015,reference.height)))
        let scale = (sx+sy)/2
        let raw = CGPoint(x:tracked.midX+(crop.midX-reference.midX)*scale,y:1-tracked.midY+(crop.midY-(1-reference.midY))*scale)
        let point = lastPoint.map { CGPoint(x:$0.x+(raw.x-$0.x)*0.56,y:$0.y+(raw.y-$0.y)*0.56) } ?? raw
        lastPoint = point
        let width = crop.width*scale, height = crop.height*scale
        let rect = CGRect(x:point.x-width/2,y:point.y-height/2,width:width,height:height)
        let dx = raw.x-0.5, dy = raw.y-0.5, factor = Double(1/max(0.35,width))
        let centered = abs(dx)<0.055 && abs(dy)<0.055
        let closeEnough = centered && abs(log(factor)) < 0.16
        stableFrames = closeEnough ? min(5,stableFrames+1) : 0
        let good = stableFrames >= 3 || (lastGood && abs(dx)<0.08 && abs(dy)<0.08 && abs(log(factor))<0.21)
        let buzz = good && !lastGood; lastGood = good
        var hint = "Композиция готова", symbol = "checkmark.circle"
        if !good {
            if !centered { if abs(dx)>abs(dy) { hint = dx>0 ? "Поверни вправо" : "Поверни влево"; symbol = dx>0 ? "arrow.right" : "arrow.left" } else { hint = dy>0 ? "Опусти камеру" : "Подними камеру"; symbol = dy>0 ? "arrow.down" : "arrow.up" } }
            else if factor > 1.17 { hint = "Приблизь выбранный кадр"; symbol = "plus.magnifyingglass" }
            else if factor < 0.85 { hint = "Немного отдались"; symbol = "minus.magnifyingglass" }
            else { hint = "Удерживай кадр"; symbol = "viewfinder" }
        }
        DispatchQueue.main.async {
            guard self.aiUI else { return }
            let lowQuality = (self.aiScore ?? 0) < -0.30 && crop.width>0.99
            self.frameAspect = aspect; self.target = lowQuality ? nil:point; self.cropGuide = lowQuality ? nil:rect; self.advice = lowQuality ? "Попробуй другой ракурс или свет":hint; self.arrow = lowQuality ? "viewfinder":symbol; self.balanced = good && !lowQuality
            let wanted = min(self.fullZoom,max(self.minZoom,self.activeDisplayZoom*factor))
            self.desiredZoom = wanted
            self.zoomSuggested = centered && abs(log(factor))>0.16 && abs(wanted-self.activeDisplayZoom)>0.05
            if factor > 1.17 { self.zoomHint = wanted > self.activeDisplayZoom+0.05 ? String(format:"Приблизь до %.1f×",wanted) : "Подойди ближе, если возможно" }
            else if factor < 0.85 { self.zoomHint = wanted < self.activeDisplayZoom-0.05 ? String(format:"Уменьши до %.1f×",wanted) : "Отойди немного назад" }
            else { self.zoomHint = "Масштаб подходит" }
            if buzz && !lowQuality { UIImpactFeedbackGenerator(style:.light).impactOccurred() }
        }
    }
    func applySuggestedZoom() {
        guard zoomSuggested else { return }
        // Preserve the scene anchor during zoom. Tracker will update its scale.
        setDisplayZoom(desiredZoom, resetGuide:false)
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
                d.isSubjectAreaChangeMonitoringEnabled = true; self.manualExposure = false; self.manualLens = false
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
    func stop() { analysisQueue.async { self.resetTracking() }; queue.async { if self.session.isRunning { self.session.stopRunning() } } }
    private func discover(front: Bool, preferred:Double = 1) {
        var found: [Lens] = []
        if !front && !physicalWorker, let triple = AVCaptureDevice.default(.builtInTripleCamera,for:.video,position:.back) {
            let switches = triple.virtualDeviceSwitchOverVideoZoomFactors.map{CGFloat($0.doubleValue)}
            if let wide = switches.first, let tele = switches.last, switches.count >= 2 {
                found = [Lens(device:triple,title:"0.5×",baseZoom:1),Lens(device:triple,title:"1×",baseZoom:wide),Lens(device:triple,title:"2×",baseZoom:wide*2),Lens(device:triple,title:"5×",baseZoom:tele)]
            }
        }
        if found.isEmpty {
            let types: [(AVCaptureDevice.DeviceType,String)] = front ? [(.builtInWideAngleCamera,"1×")] : [(.builtInUltraWideCamera,"0.5×"),(.builtInWideAngleCamera,"1×"),(.builtInTelephotoCamera,"5×")]
            found = types.compactMap { type,label in AVCaptureDevice.default(type,for:.video,position:front ? .front : .back).map{Lens(device:$0,title:label)} }
            if !front,let wide=found.first(where:{$0.title=="1×"}) {found.insert(Lens(device:wide.device,title:"2×",baseZoom:2),at:min(2,found.count))}
        }
        let result = found
        guard let first = result.min(by:{abs($0.displayZoom-preferred)<abs($1.displayZoom-preferred)}) else { report("Камера не найдена"); return }
        if change(first) { DispatchQueue.main.async {
            self.lenses = result; self.front = front
            self.macroAvailable = !front && (AVCaptureDevice.default(.builtInUltraWideCamera,for:.video,position:.back)?.isFocusModeSupported(.continuousAutoFocus) ?? false)
        } }
    }
    @discardableResult private func change(_ lens: Lens) -> Bool {
        do {
            let d = lens.device
            if input?.device.uniqueID != d.uniqueID {
                let next = try AVCaptureDeviceInput(device:d)
                session.beginConfiguration()
                let old = input; if output.isAppleProRAWEnabled { output.isAppleProRAWEnabled = false }; if let old { session.removeInput(old) }
                guard session.canAddInput(next) else {
                    if let old, session.canAddInput(old) { session.addInput(old) }
                    session.commitConfiguration(); report("Объектив недоступен"); return false
                }
                session.addInput(next); input = next
                session.commitConfiguration()
                // The active format may change at commit; query the actual configured format.
                if output.isAppleProRAWSupported && !output.isAppleProRAWEnabled {
                    session.beginConfiguration(); output.isAppleProRAWEnabled = true; session.commitConfiguration()
                }
                photoDimensions = d.activeFormat.supportedMaxPhotoDimensions.sorted { Int64($0.width)*Int64($0.height) < Int64($1.width)*Int64($1.height) }
                if let dimension = photoDimensions.last {
                    session.beginConfiguration(); output.maxPhotoDimensions = dimension; session.commitConfiguration()
                }
                rawTypes = output.availableRawPhotoPixelFormatTypes
            }
            try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
            if d.isVirtualDevice && d.primaryConstituentDeviceSwitchingBehavior != .unsupported { d.setPrimaryConstituentDeviceSwitchingBehavior(.auto,restrictedSwitchingBehaviorConditions:[]) }
            d.cancelVideoZoomRamp()
            d.videoZoomFactor = max(d.minAvailableVideoZoomFactor,min(lens.baseZoom,d.maxAvailableVideoZoomFactor))
            if d.isAutoFocusRangeRestrictionSupported { d.autoFocusRangeRestriction = .none }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x:0.5,y:0.5) }
            if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = CGPoint(x:0.5,y:0.5) }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
            d.isSubjectAreaChangeMonitoringEnabled = true
            if let observer = subjectObserver { NotificationCenter.default.removeObserver(observer) }
            subjectObserver = NotificationCenter.default.addObserver(forName:AVCaptureDevice.subjectAreaDidChangeNotification,object:d,queue:nil) { [weak self] _ in
                guard let self else { return }; self.queue.async { self.refreshAutoFocus(device:d) }
            }
            currentLensBase = lens.baseZoom
            let multiplier = CGFloat(lens.displayZoom)/max(0.01,lens.baseZoom)
            minNativeZoom = d.minAvailableVideoZoomFactor; maxNativeZoom = min(d.maxAvailableVideoZoomFactor,CGFloat(25)/multiplier)
            if let c = output.connection(with:.video), c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            lockGeneration += 1; manualExposure = false; manualLens = false
            if let c = analysisOutput.connection(with:.video) {
                if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = d.position == .front }
                c.isEnabled = deliveryEnabled
            }
            let dims = photoDimensions, formats = rawTypes
            let mp = dims.map{Int((Double($0.width)*Double($0.height)/1_000_000).rounded())}.max() ?? 12
            let baseMP = dims.first.map{Int((Double($0.width)*Double($0.height)/1_000_000).rounded())} ?? mp
            let raw = !formats.isEmpty, proRaw = formats.contains{AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)}
            let nativeMin = minNativeZoom, nativeMax = maxNativeZoom
            DispatchQueue.main.async {
                self.aeafLocked = false; self.lockPending = false; self.manualExposureUI = false
                self.canLock = d.isFocusModeSupported(.locked) && d.isExposureModeSupported(.locked)
                self.canWB = d.isWhiteBalanceModeSupported(.locked); self.canISO = d.isExposureModeSupported(.custom)
                self.canFocus = d.isFocusModeSupported(.locked) && d.isLockingFocusWithCustomLensPositionSupported
                self.isoLow = Double(d.activeFormat.minISO); self.isoHigh = max(self.isoLow+1,Double(d.activeFormat.maxISO)); self.iso = Double(d.iso)
                self.shutterLow = -log2(max(0.000001,d.activeFormat.maxExposureDuration.seconds)); self.shutterHigh = max(self.shutterLow+0.01,-log2(max(0.000001,d.activeFormat.minExposureDuration.seconds))); self.shutter = min(self.shutterHigh,max(self.shutterLow,-log2(max(0.000001,d.exposureDuration.seconds))))
                self.manualFocus = Double(d.lensPosition)
                let wb = d.temperatureAndTintValues(for:d.deviceWhiteBalanceGains)
                if wb.temperature.isFinite { self.temperature = max(2500,min(9000,Double(wb.temperature))) }; if wb.tint.isFinite { self.tint = max(-100,min(100,Double(wb.tint))) }
                self.selected = lens.id; self.selectedLensBase = lens.displayZoom; self.zoom = Double(d.videoZoomFactor/lens.baseZoom)
                self.activeDisplayZoom = Double(d.videoZoomFactor*multiplier); self.minZoom = Double(nativeMin*multiplier); self.fullZoom = Double(nativeMax*multiplier); self.maxZoom = max(1,Double(nativeMax/lens.baseZoom))
                self.minEV = Double(d.minExposureTargetBias); self.maxEV = Double(d.maxExposureTargetBias); self.exposure = Double(d.exposureTargetBias); self.hasEV = self.maxEV > self.minEV
                self.rawAvailable = raw; self.proRawAvailable = proRaw; if !raw { self.rawMode = false }
                self.highResAvailable = mp >= 40 && mp > baseMP; if !self.highResAvailable { self.highRes = false }; self.megapixels = self.highRes ? mp : baseMP
                self.flashAvailable = d.hasFlash; if !d.hasFlash { self.flashOn = false }
                let focusMM = d.minimumFocusDistance
                self.physicalNote = lens.title == "5×" ? (d.isVirtualDevice ? "5× • автоматический выбор оптики" : focusMM>0 ? "5× • фокус от ~\(Int(ceil(Double(focusMM)/10))) см; при слабом свете отойди" : "5× • телеобъектив, отойди от близкого объекта") : ""
                self.assistImage = nil; self.filmImage = nil; self.ready = true
            }
            analysisQueue.async { self.resetTracking() }; return true
        } catch { report(error.localizedDescription); return false }
    }
    private func refreshAutoFocus(device d:AVCaptureDevice) {
        guard input?.device.uniqueID == d.uniqueID, !manualLens, !manualExposure, d.focusMode != .locked else { return }
        do {
            try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x:0.5,y:0.5) }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        } catch { }
    }
    func select(_ lens: Lens) {
        guard !busy, !switching else { return }; switching = true
        pendingControl?.cancel(); macro = false; macroReturnID = nil; aeafLocked = false; lockPending = false; assistImage=nil;filmImage=nil;newTarget()
        queue.async { _ = self.change(lens); DispatchQueue.main.async { self.switching = false } }
    }
    func flip() { guard !busy,!switching else { return }; switching = true; pendingControl?.cancel(); macro = false; macroReturnID = nil; aeafLocked = false; lockPending = false; newTarget(); let target = !front; queue.async { self.discover(front:target); DispatchQueue.main.async { self.switching = false } } }
    func toggleMacro() {
        guard ready, !busy, !switching, macroAvailable else { return }
        if macro {
            let previous = macroReturnID
            if let lens = lenses.first(where: { $0.id == previous }) ?? lenses.first(where: { $0.title == "1×" }) { select(lens) }
            return
        }
        guard let d = AVCaptureDevice.default(.builtInUltraWideCamera,for:.video,position:.back) else { return }; let lens = Lens(device:d,title:"0.5×")
        macroReturnID = selected; newTarget(); switching = true
        queue.async {
            let ok = self.change(lens)
            DispatchQueue.main.async { self.macro = ok; self.switching = false }
        }
    }
    func setZoom(_ value: Double) { setDisplayZoom(value*selectedLensBase,resetGuide:true) }
    func setDisplayZoom(_ value:Double,resetGuide:Bool = true) {
        guard ready, !busy, !switching else { return }
        let wanted = min(fullZoom,max(minZoom,value)); activeDisplayZoom = wanted; zoom = wanted/selectedLensBase
        let base = selectedLensBase
        queue.async {
            guard let d = self.input?.device else { return }
            do {
                try d.lockForConfiguration(); defer { d.unlockForConfiguration() }
                let factor = max(d.minAvailableVideoZoomFactor,min(CGFloat(wanted/base)*self.currentLensBase,d.maxAvailableVideoZoomFactor))
                d.cancelVideoZoomRamp(); d.ramp(toVideoZoomFactor:factor,withRate:8)
            } catch { self.report(error.localizedDescription) }
        }
        if resetGuide && aiUI { newTarget() }
    }
    func refreshGuideAfterManualZoom() { if aiUI { newTarget() } }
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
                    if d.isAutoFocusRangeRestrictionSupported { d.autoFocusRangeRestriction = .none }
                    if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x:min(1,max(0,point.x)),y:min(1,max(0,point.y))) }
                    if lock && d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
                    else if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    else if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
                    d.isSubjectAreaChangeMonitoringEnabled = !lock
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
            guard d.isFocusModeSupported(.locked), d.isExposureModeSupported(.locked) else { d.unlockForConfiguration(); DispatchQueue.main.async { self.lockPending = false }; return }; d.focusMode = .locked; d.exposureMode = .locked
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
                d.isSubjectAreaChangeMonitoringEnabled = true; self.manualLens = false; self.manualExposure = false
            } catch { self.report(error.localizedDescription) }
        }
    }
    func setResolution(_ high:Bool) {
        highRes = high && highResAvailable
        queue.async { let dims = self.photoDimensions; let dim = high ? dims.last : dims.first; if let dim { let mp = Int((Double(dim.width)*Double(dim.height)/1_000_000).rounded()); DispatchQueue.main.async { self.megapixels = mp } } }
    }
    func capture() {
        guard ready && !busy && !lockPending && !switching else { return }; busy = true; capturePulse += 1; bestShotNote = ""
        let mirrorPhoto = mirror, quality = steadyShot, raw = rawMode, high = highRes, burst = bestShot && !rawMode && !highRes, flash = flashOn
        capturedFilm = film
        if burst { burstProgress = "1 / 3" }
        queue.async {
            guard self.session.isRunning, self.input != nil else { DispatchQueue.main.async { self.busy = false }; return }
            self.burstMirror = mirrorPhoto; self.bestShotActive = burst; self.burstLeft = burst ? 3 : 1; self.burstResults = []
            self.takeOne(mirror:mirrorPhoto,quality:quality,raw:raw,high:high,flash:flash)
        }
    }
    private func takeOne(mirror:Bool,quality:Bool,raw:Bool,high:Bool,flash:Bool) {
        guard session.isRunning, let device = input?.device else { finishCapture(error:"Камера остановлена"); return }
        if let c = output.connection(with:.video), c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = mirror && device.position == .front }
        let settings:AVCapturePhotoSettings
        if raw {
            guard let type = rawTypes.first(where:{AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)}) ?? rawTypes.first else { finishCapture(error:"RAW недоступен на этой камере"); return }
            settings = AVCapturePhotoSettings(rawPixelFormatType:type)
        } else if output.availablePhotoCodecTypes.contains(.hevc) { settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:AVVideoCodecType.hevc]) }
        else { settings = AVCapturePhotoSettings() }
        if let dim = high ? photoDimensions.last : photoDimensions.first { settings.maxPhotoDimensions = dim }
        let mode = device.exposureMode
        if !raw {settings.photoQualityPrioritization = (mode == .locked || mode == .custom || !quality || bestShotActive) ? .speed : output.maxPhotoQualityPrioritization}
        if flash && !raw && !bestShotActive && output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
        output.capturePhoto(with:settings,delegate:self)
    }
    private func finishCapture(error:String) {
        burstLeft = 0; burstResults = []; bestShotActive = false
        DispatchQueue.main.async { self.busy = false; self.burstProgress = ""; self.message = error }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        // One result per capture: processed OR RAW, not both.
        let bytes = photo.fileDataRepresentation(), isRaw = photo.isRawPhoto
        let errorMessage = error?.localizedDescription
        queue.async {
            if let errorMessage { self.finishCapture(error:errorMessage); return }
            guard let bytes, let image = PhotoQuality.thumbnail(bytes,limit:1500) ?? UIImage(data:bytes) else { self.finishCapture(error:"Не удалось прочитать снимок"); return }
            let score = self.bestShotActive ? PhotoQuality.sharpness(image) : 0
            self.burstResults.append((bytes,image,score)); self.burstLeft -= 1
            // Wait for the completion callback before scheduling the next shot.
            if self.burstLeft > 0 { return }
            let candidates = self.burstResults, best = self.bestShotActive
            self.burstResults = []; self.bestShotActive = false
            if best {
                Task.detached(priority:.userInitiated) {
                    var winner = candidates[0], bestScore = -Double.infinity
                    for candidate in candidates {
                        var quality = candidate.2
                        if #available(iOS 18.0,*), let cg = candidate.1.cgImage, let result = try? await CalculateImageAestheticsScoresRequest().perform(on:cg) { quality += 0.35*Double(result.overallScore) }
                        if quality > bestScore { winner = candidate; bestScore = quality }
                    }
                    await MainActor.run { self.busy = false; self.burstProgress = ""; self.bestShotNote = "Лучший из \(candidates.count) снимков"; self.imageIsRaw = false; self.actualPhotoSize=PhotoQuality.dimensions(winner.0); self.data = winner.0; self.image = winner.1 }
                }
            } else if let winner = candidates.first {
                DispatchQueue.main.async { self.busy = false; self.burstProgress = ""; self.imageIsRaw = isRaw; self.actualPhotoSize=PhotoQuality.dimensions(winner.0); self.data = winner.0; self.image = winner.1 }
            }
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCaptureFor resolvedSettings:AVCaptureResolvedPhotoSettings,error:Error?) {
        queue.async {
            if let error, self.burstLeft > 0 { self.finishCapture(error:error.localizedDescription); return }
            guard self.bestShotActive, self.burstLeft > 0 else { return }
            let index = 4-self.burstLeft
            DispatchQueue.main.async { self.burstProgress = "\(index) / 3"; self.capturePulse += 1 }
            self.queue.asyncAfter(deadline:.now()+0.18) { self.takeOne(mirror:self.burstMirror,quality:false,raw:false,high:false,flash:false) }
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
        let v = PreviewView(); v.preview.session = camera.session; v.preview.videoGravity = .resizeAspect
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hit(_:)))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.55
        tapGesture.require(toFail: hold)
        v.addGestureRecognizer(tapGesture); v.addGestureRecognizer(hold)
        v.addGestureRecognizer(UIPinchGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.pinch(_:))))
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) {
        context.coordinator.parent = self
        if let c = v.preview.connection {
            if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = camera.front }
            // Keep preview geometry aligned with the unstabilized Vision stream. Optical stabilization is managed by the camera hardware.
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject {
        var parent: Preview
        var pinchStart = 1.0
        init(_ parent: Preview) { self.parent = parent }
        @objc func pinch(_ g:UIPinchGestureRecognizer) {
            if g.state == .began { pinchStart = parent.camera.activeDisplayZoom }
            if g.state == .began || g.state == .changed { parent.camera.setDisplayZoom(pinchStart*Double(g.scale),resetGuide:false) }
            if g.state == .ended || g.state == .cancelled { if parent.camera.style != "" { parent.camera.refreshGuideAfterManualZoom() } }
        }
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
        motion.deviceMotionUpdateInterval = 1.0/30.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let m else { return }
            let g = m.gravity, r = m.rotationRate, a = m.userAcceleration
            let valid = hypot(g.x,g.y) > 0.25
            if self.valid != valid { self.valid = valid }
            let raw = atan2(g.x,-g.y) * 180 / .pi
            if let prev = self.filtered {
                let delta = (raw-prev+540).truncatingRemainder(dividingBy:360)-180
                self.filtered = prev + delta*0.20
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
private struct LiveLevel:View {
    @ObservedObject var sensor:LevelSensor
    let mint:Color
    var body:some View {
        HStack(spacing:4) {
            Capsule().fill(.white.opacity(0.45)).frame(width:14,height:1)
            Capsule().fill(abs(sensor.angle)<1.8 ? mint:.white.opacity(0.8)).frame(width:64,height:2).rotationEffect(.degrees(-sensor.angle)).animation(.linear(duration:0.05),value:sensor.angle)
            Capsule().fill(.white.opacity(0.45)).frame(width:14,height:1)
        }.opacity(sensor.valid ? 1:0)
    }
}
private struct ShakeNotice:View {
    @ObservedObject var sensor:LevelSensor
    let waiting:Bool
    var body:some View {
        VStack {Spacer();if sensor.shaky || waiting {Label("Удерживай телефон",systemImage:"hand.raised").font(.caption2).padding(7).background(.black.opacity(0.72),in:Capsule())}}.padding(.bottom,8)
    }
}
struct ContentView: View {
    @StateObject private var camera = Camera()
    @State private var level = LevelSensor()
    @State private var showLevel = true
    @State private var flashOpacity = 0.0
    @State private var recentThumb: UIImage?
    @State private var lastShotData: Data?
    @State private var lastShotFilm = "Оригинал"
    @State private var lastShotRaw = false
    @State private var showInfo = false
    @State private var showAlternatives = false
    @State private var showQuick = false
    @State private var showZoom = false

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
    @State private var waitingSteady = false
    @Environment(\.scenePhase) private var scenePhase
    private let mint = Color(red: 0.40, green: 0.88, blue: 0.72)
    var body: some View {
        ZStack {
            Color(red:0.035,green:0.043,blue:0.042).ignoresSafeArea()
            VStack(spacing:8) {
                topBar
                GeometryReader { geo in
                    let a = camera.frameAspect > 0.05 ? camera.frameAspect : 0.75
                    let w = min(geo.size.width,geo.size.height*a), h = w/a
                    let origin = CGPoint(x:(geo.size.width-w)/2,y:(geo.size.height-h)/2)
                    ZStack {
                        Color.black
                        Preview(camera:camera) { p,_ in withAnimation(.spring(response:0.24,dampingFraction:0.8)) { focus = p } }
                        if let film = camera.filmImage, camera.liveFilmEnabled {
                            Image(uiImage:film).resizable().aspectRatio(contentMode:.fit).frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false)
                        }
                        if let assist = camera.assistImage, camera.zebra || camera.peaking {
                            Image(uiImage:assist).resizable().interpolation(.none).frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false)
                        }
                        if grid { gridOverlay.frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false) }
                        if showLevel { LiveLevel(sensor:level,mint:mint).position(x:geo.size.width/2,y:geo.size.height*0.52).allowsHitTesting(false) }
                        if ai { aiOverlay(size:geo.size,origin:origin,w:w,h:h) }
                        if camera.poseEnabled && ai { ForEach(camera.posePoints.indices,id:\.self) { i in Circle().fill(mint).frame(width:6,height:6).position(x:origin.x+camera.posePoints[i].x*w,y:origin.y+camera.posePoints[i].y*h).allowsHitTesting(false) } }
                        if camera.steadyShot && !ai { ShakeNotice(sensor:level,waiting:waitingSteady).allowsHitTesting(false) }
                        if let focus { focusOverlay(focus,size:geo.size) }
                        if camera.aeafLocked || camera.lockPending {
                            VStack { Spacer(); Button { camera.unlockAEAF(); focus = nil } label: { Label(camera.lockPending ? "Фиксация…" : "AE / AF LOCK",systemImage:"lock.fill").font(.caption2.bold()).padding(8).background(.yellow,in:Capsule()).foregroundStyle(.black) } }.padding(.bottom,ai ? 52:10)
                        }
                        if countdown>0 { Text("\(countdown)").font(.system(size:64,weight:.thin,design:.rounded)).contentTransition(.numericText()).shadow(radius:8).allowsHitTesting(false) }
                        if !camera.burstProgress.isEmpty { Text(camera.burstProgress).font(.title.monospacedDigit()).padding(12).background(.black.opacity(0.7),in:Capsule()).allowsHitTesting(false) }
                        if !camera.ready || camera.switching { ProgressView().tint(mint).padding(12).background(.black.opacity(0.55),in:Circle()).allowsHitTesting(false) }
                        Color.black.opacity(flashOpacity).allowsHitTesting(false)
                    }.clipShape(RoundedRectangle(cornerRadius:20)).overlay { RoundedRectangle(cornerRadius:20).strokeBorder(.white.opacity(0.10),lineWidth:1).allowsHitTesting(false) }
                }.padding(.horizontal,8)
                lensStrip
                if showZoom { zoomPanel.transition(.opacity.combined(with:.move(edge:.bottom))) }
                if pro { proPanel.transition(.move(edge:.bottom).combined(with:.opacity)) }
                if settings && !pro { quickPanel.transition(.opacity.combined(with:.move(edge:.bottom))) }
                modeStrip
                shutterBar
            }.foregroundStyle(.white).padding(.bottom,3)
            if let image = camera.image, let bytes = camera.data {
                PhotoEditor(original:image,data:bytes,initialFilm:camera.capturedFilm,isRaw:camera.imageIsRaw,note:[camera.bestShotNote,camera.actualPhotoSize].filter{!$0.isEmpty}.joined(separator:" • "),save:{camera.save(edited:$0)},close:{ camera.image = nil; camera.data = nil })
                    .transition(.opacity.combined(with:.scale(scale:0.985))).zIndex(10)
            }
        }.animation(.spring(response:0.32,dampingFraction:0.88),value:pro)
        .animation(.spring(response:0.32,dampingFraction:0.88),value:settings)
        .animation(.easeInOut(duration:0.24),value:camera.image != nil)
        .onAppear { camera.start(); level.start() }.onDisappear { cancelTimer(); camera.stop(); level.stop() }
        .onChange(of:camera.capturePulse) { _ in
            flashOpacity = 0.86; UIImpactFeedbackGenerator(style:.soft).impactOccurred()
            withAnimation(.easeOut(duration:0.22)) { flashOpacity = 0 }
        }
        .onChange(of:camera.image != nil) { editing in
            if editing { cancelTimer(); camera.stop(); level.stop(); if let img=camera.image { recentThumb=img }; lastShotData=camera.data; lastShotFilm=camera.capturedFilm; lastShotRaw=camera.imageIsRaw }
            else if scenePhase == .active { camera.start(); level.start(); if ai { camera.newTarget() } }
        }
        .onChange(of:scenePhase) { phase in
            if phase == .active && camera.image == nil { camera.start(); level.start() }
            else { cancelTimer(); camera.stop(); level.stop() }
        }
        .onChange(of:picked) { item in
            guard let item else { return }
            Task { @MainActor in
                if let bytes=try? await item.loadTransferable(type:Data.self),let picture=PhotoQuality.thumbnail(bytes,limit:1500) ?? UIImage(data:bytes) {
                    camera.capturedFilm="Оригинал"; camera.bestShotNote=""; camera.imageIsRaw=false; camera.actualPhotoSize=PhotoQuality.dimensions(bytes); camera.data=bytes; camera.image=picture
                } else { camera.report("Не удалось открыть фотографию") }; picked=nil
            }
        }
        .alert("VELORA",isPresented:Binding(get:{!camera.message.isEmpty},set:{if !$0 {camera.message=""}})) { Button("OK") {camera.message=""} } message:{Text(camera.message)}
        .sheet(isPresented:$showInfo) { infoSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showAlternatives) { alternativesSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible) }
    }
    private var topBar: some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:3) {
                Text("VELORA").font(.system(size:19,weight:.light,design:.monospaced)).tracking(4)
                Text("NATIVE / 1.0 RC").font(.system(size:8,weight:.semibold,design:.monospaced)).tracking(1.6).foregroundStyle(mint)
            }
            Spacer()
            Button { grid.toggle(); tick() } label:{ Image(systemName:"grid").foregroundStyle(grid ? mint:.white.opacity(0.9)) }.accessibilityLabel("Сетка")
            Menu { ForEach([0,3,10],id:\.self) { n in Button(n==0 ? "Без таймера":"\(n) сек") { timerSeconds=n } } } label:{ Image(systemName:"timer").foregroundStyle(timerSeconds>0 ? mint:.white.opacity(0.9)) }
            Button {withAnimation(.spring(response:0.3,dampingFraction:0.85)){settings.toggle();if settings && pro {pro=false;camera.enableHistogram(false)}};tick()} label:{Image(systemName:"slider.horizontal.3").foregroundStyle(settings ? mint:.white.opacity(0.85))}.accessibilityLabel("Инструменты")
            Menu {
                Button(camera.flashOn ? "Вспышка выкл.":"Вспышка вкл.") { camera.flashOn.toggle() }.disabled(!camera.flashAvailable || camera.rawMode || camera.bestShot)
                Button(camera.rawMode ? "HEIF / JPEG":"RAW / ProRAW") { camera.rawMode.toggle(); if camera.rawMode { camera.bestShot=false; camera.flashOn=false } }.disabled(!camera.rawAvailable || camera.busy)
                Button(camera.physicalOptics ? "Автоматический выбор оптики":"Физические объективы (PRO)") {camera.togglePhysicalOptics();focus=nil}.disabled(camera.front || camera.busy || camera.switching)
                Button(camera.highRes ? "Стандартное разрешение":"Максимальное разрешение") { camera.setResolution(!camera.highRes); if camera.highRes {camera.bestShot=false} }.disabled(!camera.highResAvailable || camera.busy)
                Button(showLevel ? "Скрыть горизонт":"Показать горизонт") {showLevel.toggle()}
                Button(camera.mirror ? "Селфи без зеркала":"Зеркальное селфи") {camera.mirror.toggle()}
                Button("О VELORA") {showInfo=true}
            } label:{ Image(systemName:"ellipsis.circle").font(.system(size:23,weight:.light)) }.accessibilityLabel("Настройки")
        }.font(.system(size:18,weight:.light)).padding(.horizontal,18).padding(.vertical,7)
    }
    private var gridOverlay: some View {
        GeometryReader { g in Path { p in
            for i in 1...2 { let x=g.size.width*CGFloat(i)/3,y=g.size.height*CGFloat(i)/3; p.move(to:CGPoint(x:x,y:0));p.addLine(to:CGPoint(x:x,y:g.size.height));p.move(to:CGPoint(x:0,y:y));p.addLine(to:CGPoint(x:g.size.width,y:y)) }
        }.stroke(.white.opacity(0.32),lineWidth:0.65) }
    }
    private func aiOverlay(size:CGSize,origin:CGPoint,w:CGFloat,h:CGFloat)->some View {
        ZStack {
            if let rect=camera.cropGuide, let target=camera.target {
                let x=origin.x+target.x*w,y=origin.y+target.y*h
                let color=camera.balanced ? mint:Color.white.opacity(0.92)
                let frame=CGRect(x:origin.x+rect.minX*w,y:origin.y+rect.minY*h,width:rect.width*w,height:rect.height*h)
                if rect.width<0.96 || !camera.balanced {
                    Path { p in
                        let len=min(23,min(frame.width,frame.height)*0.18)
                        for (corner,sx,sy) in [(CGPoint(x:frame.minX,y:frame.minY),1.0,1.0),(CGPoint(x:frame.maxX,y:frame.minY),-1.0,1.0),(CGPoint(x:frame.minX,y:frame.maxY),1.0,-1.0),(CGPoint(x:frame.maxX,y:frame.maxY),-1.0,-1.0)] {
                            p.move(to:CGPoint(x:corner.x+len*CGFloat(sx),y:corner.y)); p.addLine(to:corner);p.addLine(to:CGPoint(x:corner.x,y:corner.y+len*CGFloat(sy)))
                        }
                    }.stroke(color,style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round)).allowsHitTesting(false)
                }
                Circle().stroke(camera.balanced ? mint:.yellow,lineWidth:1.7).frame(width:34,height:34).position(x:min(max(17,x),max(17,size.width-17)),y:min(max(17,y),max(17,size.height-17))).animation(.easeOut(duration:0.17),value:target).allowsHitTesting(false)
                Image(systemName:"plus").font(.system(size:19,weight:.ultraLight)).foregroundStyle(.white).position(x:size.width/2,y:size.height/2).allowsHitTesting(false)
            }
            VStack(spacing:6) {
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:5) { Circle().fill(camera.balanced ? mint:.yellow).frame(width:5,height:5); Text(camera.sceneLabel.uppercased()).font(.system(size:10,weight:.semibold)).tracking(1.4); if camera.searching { ProgressView().controlSize(.mini) } }
                        Label(camera.advice,systemImage:camera.arrow).font(.system(size:14,weight:.medium)).foregroundStyle(camera.balanced ? mint:.white)
                        if !camera.zoomHint.isEmpty { Text(camera.zoomHint).font(.caption2).foregroundStyle(.white.opacity(0.8)) }
                        if !camera.guideReason.isEmpty { Text(camera.guideReason).font(.system(size:10)).foregroundStyle(.white.opacity(0.64)) }
                        if camera.brightWarning { Text("Пересвет • попробуй снизить EV").font(.system(size:10)).foregroundStyle(.yellow) }
                        else if camera.darkWarning { Text("Мало света • держи телефон ровно").font(.system(size:10)).foregroundStyle(.yellow) }
                        if camera.poseEnabled && !camera.poseAdvice.isEmpty {Text(camera.poseAdvice).font(.system(size:10)).foregroundStyle(mint)}
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(.black.opacity(0.76),in:RoundedRectangle(cornerRadius:13)).allowsHitTesting(false)
                    Button { camera.newTarget(); tick() } label:{ Image(systemName:"arrow.clockwise").font(.system(size:17,weight:.medium)).frame(width:42,height:42).background(.black.opacity(0.72),in:Circle()) }.accessibilityLabel("Найти другой кадр")
                }
                HStack {
                    if camera.guideCount>0 { Text("\(camera.guideCount) вариантов · \(camera.aiModel ? "Vision AI":"Композиция")").font(.system(size:9,weight:.medium,design:.monospaced)).foregroundStyle(.white.opacity(0.85)).padding(6).background(.black.opacity(0.62),in:Capsule()) }
                    Spacer()
                    if let score=camera.aiScore {Text(String(format:"AI %+.2f",score)).font(.system(size:9,weight:.medium,design:.monospaced)).padding(6).background(.black.opacity(0.62),in:Capsule())}
                }.allowsHitTesting(false)
                Spacer()
                HStack {
                    Menu { ForEach(["Auto","Editorial","Cinematic","Minimal","Natural","Landscape","Analog"],id:\.self) { style in Button(style) {camera.setStyle(style)} } } label:{Label(camera.style,systemImage:"sparkles").font(.caption2.bold()).padding(8).background(.black.opacity(0.74),in:Capsule())}
                    if !camera.alternatives.isEmpty { Button {showAlternatives=true} label:{Image(systemName:"square.grid.2x2").font(.caption.bold()).padding(10).background(.black.opacity(0.74),in:Circle())}.accessibilityLabel("Варианты композиции") }
                    Spacer()
                    if camera.zoomSuggested { Button { camera.applySuggestedZoom(); tick() } label:{ Text(String(format:"Применить %.1f×",camera.desiredZoom)).font(.caption.bold()).padding(10).background(mint,in:Capsule()).foregroundStyle(.black) } }
                }
            }.padding(10)
        }
    }
    private var lensStrip:some View {
        HStack(spacing:8) {
            if camera.macroAvailable { Button {camera.toggleMacro();focus=nil;tick()} label:{Image(systemName:"leaf").font(.system(size:17)).frame(width:37,height:37).foregroundStyle(camera.macro ? .black:mint).background(camera.macro ? mint:Color.white.opacity(0.07),in:Circle())}.disabled(camera.busy || camera.switching || countdown>0 || waitingSteady).accessibilityLabel("Макро") }
            ForEach(camera.lenses) { lens in
                let current=abs(camera.activeDisplayZoom-lens.displayZoom)<0.07 && !camera.macro
                Button {camera.select(lens);focus=nil;tick()} label:{Text(lens.title).font(.system(size:13,weight:.semibold,design:.rounded)).frame(width:40,height:40).foregroundStyle(current ? .black:.white).background(current ? mint:Color.white.opacity(0.07),in:Circle())}.disabled(camera.busy || camera.switching || countdown>0 || waitingSteady)
            }
            Button {withAnimation(.spring(response:0.3,dampingFraction:0.84)){showZoom.toggle()};tick()} label:{Text(String(format:"%.1f×",camera.activeDisplayZoom)).font(.system(size:12,weight:.medium,design:.monospaced)).foregroundStyle(mint).frame(minWidth:50).padding(.vertical,9).background(.white.opacity(0.08),in:Capsule())}.accessibilityLabel("Точный зум")
        }.padding(.horizontal,6).animation(.easeInOut(duration:0.18),value:camera.activeDisplayZoom)
    }
    private var zoomPanel:some View {
        VStack(spacing:3) {
            if camera.fullZoom>camera.minZoom { Slider(value:Binding(get:{min(camera.fullZoom,max(camera.minZoom,camera.activeDisplayZoom))},set:{camera.setDisplayZoom($0,resetGuide:false)}),in:camera.minZoom...camera.fullZoom,onEditingChanged:{ active in if !active {camera.refreshGuideAfterManualZoom()} }).tint(mint) }
            if !camera.physicalNote.isEmpty { Text(camera.physicalNote).font(.system(size:10)).foregroundStyle(.secondary) }
        }.padding(.horizontal,24)
    }
    private var quickPanel:some View {
        VStack(spacing:7) {
            HStack(spacing:6) {
                toolButton("ZEBRA",icon:"sun.max",enabled:camera.zebra){camera.zebra.toggle();camera.setTools()}
                toolButton("PEAK",icon:"scope",enabled:camera.peaking){camera.peaking.toggle();camera.setTools()}
                toolButton("BEST 3",icon:"square.stack",enabled:camera.bestShot){camera.bestShot.toggle();if camera.bestShot {camera.rawMode=false;camera.setResolution(false);camera.flashOn=false}}
                toolButton("POSE",icon:"figure.stand",enabled:camera.poseEnabled){camera.setPose(!camera.poseEnabled);if camera.poseEnabled && !ai {changeMode("AI")}}
            }
            HStack {
                Menu { ForEach(FilmLook.names,id:\.self){f in Button(f){camera.film=f;camera.setTools()}} } label:{ Label(camera.film=="Оригинал" ? "Film Look":camera.film,systemImage:"camera.filters").font(.caption.bold()).foregroundStyle(mint) }
                Spacer(); Text(camera.liveFilmEnabled ? "Live • фото с пресетом":"Без обработки").font(.caption2).foregroundStyle(.secondary)
            }.padding(.horizontal,4)
        }.padding(9).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14)).padding(.horizontal,12)
    }
    private func toolButton(_ text:String,icon:String,enabled:Bool,action:@escaping ()->Void)->some View {
        Button {action();tick()} label:{VStack(spacing:4){Image(systemName:icon).font(.system(size:15));Text(text).font(.system(size:9,weight:.semibold,design:.monospaced))}.frame(maxWidth:.infinity).padding(.vertical,7).foregroundStyle(enabled ? mint:.white.opacity(0.8)).background(enabled ? mint.opacity(0.15):.white.opacity(0.045),in:RoundedRectangle(cornerRadius:9))}
    }
    private var modeStrip:some View {
        HStack(spacing:23) {
            ForEach(["PHOTO","AI","PRO"],id:\.self) { mode in
                let active=mode == (ai ? "AI":pro ? "PRO":"PHOTO")
                Button {changeMode(mode)} label:{VStack(spacing:4){Text(mode).font(.system(size:11,weight:.semibold,design:.monospaced)).tracking(1.5).foregroundStyle(active ? mint:.white.opacity(0.42));Circle().fill(active ? mint:.clear).frame(width:4,height:4)} }.disabled(mode=="AI" && !camera.aiAvailable)
            }
        }.padding(.top,2)
    }
    private func changeMode(_ mode:String) {
        withAnimation(.spring(response:0.32,dampingFraction:0.85)) { ai=mode=="AI";pro=mode=="PRO";settings=false;showZoom=false }
        camera.enableAI(ai);camera.enableHistogram(pro);tick()
    }
    private var shutterBar:some View {
        ZStack {
            HStack {
                Menu {
                    if let lastShotData { Button("Последний кадр"){if let thumb=recentThumb {camera.capturedFilm=lastShotFilm;camera.imageIsRaw=lastShotRaw;camera.data=lastShotData;camera.image=thumb}} }
                    Button("Импорт из Фото"){showQuick=true}
                } label:{ Group {if let recentThumb {Image(uiImage:recentThumb).resizable().scaledToFill()} else {Image(systemName:"photo.on.rectangle").font(.system(size:21)).frame(maxWidth:.infinity,maxHeight:.infinity)}}.frame(width:45,height:45).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:13)).clipShape(RoundedRectangle(cornerRadius:13)) }.disabled(camera.busy)
                Spacer()
                VStack(spacing:6) {
                    Button {camera.flip();focus=nil;tick()} label:{Image(systemName:"arrow.triangle.2.circlepath.camera").font(.system(size:20,weight:.light)).frame(width:42,height:42).background(.white.opacity(0.08),in:Circle())}.disabled(camera.busy || camera.switching || countdown>0 || waitingSteady)
                }
            }.padding(.horizontal,27)
            VStack(spacing:4) {
                Button {triggerCapture()} label:{ ZStack {Circle().strokeBorder(.white.opacity(0.9),lineWidth:1.8).frame(width:73,height:73); if countdown>0 || waitingSteady {RoundedRectangle(cornerRadius:7).fill(.white).frame(width:31,height:31)} else {Circle().fill(camera.busy ? .white.opacity(0.45):.white).frame(width:61,height:61)} } }.buttonStyle(ShutterStyle()).disabled(!camera.ready || camera.busy || camera.switching || camera.lockPending)
                Text(camera.rawMode ? (camera.proRawAvailable ? "PRO RAW":"RAW") : camera.bestShot ? "BEST ×3": "\(camera.megapixels) MP · \(camera.macro ? "MACRO":"PHOTO")").font(.system(size:8,weight:.medium,design:.monospaced)).tracking(1.2).foregroundStyle(.white.opacity(0.52))
            }
        }.padding(.bottom,1).photosPicker(isPresented:$showQuick,selection:$picked,matching:.images)
    }
    private var alternativesSheet:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:13) {
                Text("Композиции").font(.title2.weight(.light));Text("Реальные варианты из видимой сцены. Выбери понравившийся — камера подскажет, как его повторить.").font(.caption).foregroundStyle(.secondary)
                if camera.alternatives.isEmpty { Text("Цель потеряна. Вернись к камере и повтори анализ.").font(.caption).foregroundStyle(mint) }
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                    ForEach(camera.alternatives) { item in
                        Button {camera.chooseAlternative(item);showAlternatives=false} label:{VStack(alignment:.leading,spacing:5){Image(uiImage:item.image).resizable().scaledToFit().frame(maxWidth:.infinity).clipShape(RoundedRectangle(cornerRadius:10));HStack{Text(item.rect.width>0.99 ? "Исходный":"×\(String(format:"%.2f",1/item.rect.width))");Spacer();if let score=item.model {Text(String(format:"%+.2f",score)).foregroundStyle(mint)}}.font(.caption.monospacedDigit());Text(item.reason).font(.system(size:9)).foregroundStyle(.secondary).lineLimit(2)}.padding(7).background(.white.opacity(0.05),in:RoundedRectangle(cornerRadius:13))}.buttonStyle(.plain)
                    }
                }
            }.padding(20)
        }.preferredColorScheme(.dark)
    }
    private var infoSheet:some View {
        ScrollView {VStack(alignment:.leading,spacing:15){Text("VELORA 1.0 RC").font(.title2.weight(.light)).tracking(3);Text("Локальная камера и студия").foregroundStyle(mint);Text("AI оценивает только видимую сцену. В iOS 18+ Vision сравнивает эстетику нескольких кадрирований; при отсутствии модели используются правила композиции. Нажми ↻, если хочешь новый ракурс. 5× — автоматический выбор камеры, когда телеобъектив не может сфокусироваться. RAW и максимальные мегапиксели зависят от активного формата. Film Look использует уменьшенное живое превью, исходный файл не изменяется.").font(.subheadline).foregroundStyle(.secondary);Text("Версия для тестирования • без серверов и подписок").font(.caption).foregroundStyle(.secondary)}.padding(25)}.preferredColorScheme(.dark)
    }
    private func tick(){UISelectionFeedbackGenerator().selectionChanged()}
    private func cancelTimer() { timerTask?.cancel(); timerTask = nil; countdown = 0; waitingSteady=false }
    private func triggerCapture() {
        if countdown > 0 || waitingSteady { cancelTimer(); return }
        guard timerSeconds > 0 else { captureWhenSteady(); return }
        countdown = timerSeconds
        timerTask = Task { @MainActor in
            while countdown > 0 {
                do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                countdown -= 1
            }
            timerTask = nil; captureWhenSteady()
        }
    }
    private func captureWhenSteady() {
        guard camera.steadyShot,level.shaky,!camera.rawMode else {camera.capture();return}
        waitingSteady=true
        timerTask=Task { @MainActor in
            for _ in 0..<7 {
                if !level.shaky {break};do {try await Task.sleep(nanoseconds:120_000_000)}catch{return}
            }
            guard !Task.isCancelled else{return};waitingSteady=false;timerTask=nil;camera.capture()
        }
    }
    private func focusOverlay(_ p:CGPoint, size:CGSize) -> some View {
        let x = min(max(35,p.x),max(35,size.width-35))
        let y = min(max(35,p.y),max(35,size.height-35))
        let sliderX = x + 60 < size.width - 24 ? x + 57 : x - 57
        let sliderY = min(max(65,y),max(65,size.height-65))
        return ZStack {
            RoundedRectangle(cornerRadius:7).stroke((camera.aeafLocked || camera.lockPending) ? Color.yellow : mint,lineWidth:1.6).frame(width:65,height:65).position(x:x,y:y).allowsHitTesting(false)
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

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration:Configuration)->some View { configuration.label.scaleEffect(configuration.isPressed ? 0.89:1).animation(.spring(response:0.20,dampingFraction:0.72),value:configuration.isPressed) }
}

// MARK: - Non-destructive photo editor
private struct EditRecipe: Equatable {
    var filter = "Оригинал"
    var strength = 0.8
    var exposure = 0.0
    var shadows = 0.0
    var highlights = 1.0
    var grain = 0.0
    var backgroundBlur = false
    var smartCrop = false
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
        filter == "Оригинал" && brightness == 0 && contrast == 1 && saturation == 1 && warmth == 0 && sharpness == 0 && vignette == 0 && rotation == 0 && crop == "Исходный" && !auto && exposure == 0 && shadows == 0 && highlights == 1 && grain == 0 && !backgroundBlur && !smartCrop
    }
}

private final class EditEngine {
    static let shared = EditEngine()
    let queue = DispatchQueue(label:"velora.editor",qos:.userInitiated)
    private let context = CIContext(options:[.cacheIntermediates:false])
    private var cachedPreview: CIImage?
    func thumbnails(_ data:Data,names:[String])->[String:UIImage] {
        guard let base=PhotoQuality.thumbnail(data,limit:150)?.cgImage else{return [:]}
        let img=CIImage(cgImage:base), namesMap=["Кино":"CIPhotoEffectProcess","Плёнка":"CIPhotoEffectTransfer","Винтаж":"CIPhotoEffectInstant","Моно":"CIPhotoEffectNoir","Мягкий":"CIPhotoEffectFade","Контраст":"CIPhotoEffectChrome"]
        var result:[String:UIImage]=[:]
        for name in names {
            let filtered=namesMap[name].map{img.applyingFilter($0)} ?? FilmLook.apply(img,name:name)
            if let cg=context.createCGImage(filtered,from:img.extent){result[name]=UIImage(cgImage:cg)}
        };return result
    }
    private var cachedData: Data?
    private var cachedMask: CIImage?
    private var cachedMaskData: Data?
    private var cachedCropData: Data?
    private var cachedCrop: CGRect?
    private func previewSource(_ data:Data) -> CIImage? {
        if cachedData == data, let cachedPreview { return cachedPreview }
        guard let picture=PhotoQuality.thumbnail(data,limit:1200),let cg=picture.cgImage else{return nil}
        let image = CIImage(cgImage:cg); cachedData = data; cachedPreview = image; return image
    }
    func clear() { queue.async { self.cachedData = nil; self.cachedPreview = nil; self.cachedMask = nil; self.cachedMaskData = nil; self.cachedCrop = nil; self.cachedCropData = nil; self.context.clearCaches() } }
    private func personMask(data:Data,source:CIImage)->CIImage? {
        if cachedMaskData == data {return cachedMask}
        let scale=min(1,800/max(source.extent.width,source.extent.height)), small=source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        guard let cg=context.createCGImage(small,from:small.extent) else{return nil}
        let request=VNGeneratePersonSegmentationRequest();request.qualityLevel = .balanced
        let humans=VNDetectHumanRectanglesRequest();humans.upperBodyOnly=false
        do {try VNImageRequestHandler(cgImage:cg,orientation:.up,options:[:]).perform([humans,request])} catch{return nil}
        guard !(humans.results ?? []).isEmpty else {cachedMaskData=data;cachedMask=nil;return nil}
        cachedMaskData=data;cachedMask=nil
        guard let mask=request.results?.first?.pixelBuffer else{return nil}
        let image=CIImage(cvPixelBuffer:mask);cachedMask=image;return image
    }
    private func smartCrop(data:Data,source:CIImage)->CGRect? {
        if cachedCropData == data {return cachedCrop}
        let scale=min(1,640/max(source.extent.width,source.extent.height)), small=source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        guard let cg=context.createCGImage(small,from:small.extent) else{return nil}
        let face=VNDetectFaceRectanglesRequest(), object=VNGenerateObjectnessBasedSaliencyImageRequest()
        do {try VNImageRequestHandler(cgImage:cg,orientation:.up,options:[:]).perform([face,object])}catch{return nil}
        let faces=(face.results ?? []).map{$0.boundingBox}, objects=(object.results?.first?.salientObjects ?? []).map{$0.boundingBox}
        let boxes=faces.isEmpty ? objects:faces
        cachedCropData=data;cachedCrop=nil;guard let first=boxes.first else{return nil}
        let bounds=boxes.dropFirst().reduce(first){$0.union($1)}
        let size=min(1,max(0.78,max(bounds.width,bounds.height)*1.45))
        let x=min(1-size,max(0,bounds.midX-size/2)),y=min(1-size,max(0,bounds.midY-size*(faces.isEmpty ? 0.5:0.62)))
        let rect=CGRect(x:x,y:y,width:size,height:size)
        guard rect.contains(bounds),size<0.99 else{return nil};cachedCrop=rect;return rect
    }
    func render(_ data:Data, recipe r:EditRecipe, full:Bool) -> UIImage? {
        guard var img = full ? CIImage(data:data,options:[.applyOrientationProperty:true]) : previewSource(data) else { return nil }
        if r.backgroundBlur, let mask=personMask(data:data,source:img) {
            let e=img.extent
            let scaled=mask.transformed(by:CGAffineTransform(scaleX:e.width/mask.extent.width,y:e.height/mask.extent.height)).transformed(by:CGAffineTransform(translationX:e.minX,y:e.minY))
            let blurred=img.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(3,e.width/180)]).cropped(to:e)
            img=img.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:blurred,kCIInputMaskImageKey:scaled.cropped(to:e)]).cropped(to:e)
        }
        if r.smartCrop,let crop=smartCrop(data:data,source:img) {
            let e=img.extent; img=img.cropped(to:CGRect(x:e.minX+crop.minX*e.width,y:e.minY+crop.minY*e.height,width:crop.width*e.width,height:crop.height*e.height).intersection(e))
        }
        if r.exposure != 0 {img=img.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:r.exposure])}
        if r.shadows != 0 || r.highlights != 1 {img=img.applyingFilter("CIHighlightShadowAdjust",parameters:["inputShadowAmount":r.shadows,"inputHighlightAmount":r.highlights])}
        if r.auto {
            for f in img.autoAdjustmentFilters(options:[.enhance:true,.redEye:false,.crop:false,.level:false]) {
                f.setValue(img,forKey:kCIInputImageKey); if let result = f.outputImage { img = result }
            }
        }
        let base = img
        let filterName: String? = ["Кино":"CIPhotoEffectProcess", "Плёнка":"CIPhotoEffectTransfer", "Винтаж":"CIPhotoEffectInstant", "Моно":"CIPhotoEffectNoir", "Мягкий":"CIPhotoEffectFade", "Контраст":"CIPhotoEffectChrome"][r.filter]
        if FilmLook.names.contains(r.filter) && r.filter != "Оригинал" && r.strength>0 {
            let filtered=FilmLook.apply(img,name:r.filter)
            img=base.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:filtered,kCIInputTimeKey:r.strength]).cropped(to:base.extent)
        } else if let filterName, r.strength > 0 {
            let filtered = img.applyingFilter(filterName)
            img = base.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:filtered,kCIInputTimeKey:r.strength]).cropped(to:base.extent)
        }
        img = img.applyingFilter("CIColorControls",parameters:[kCIInputBrightnessKey:r.brightness,kCIInputContrastKey:r.contrast,kCIInputSaturationKey:r.saturation])
        if r.warmth != 0 {
            img = img.applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:6500-r.warmth*2200,y:0)])
        }
        if r.sharpness > 0 { img = img.applyingFilter("CISharpenLuminance",parameters:[kCIInputSharpnessKey:r.sharpness]) }
        if r.grain > 0,let random=CIFilter(name:"CIRandomGenerator")?.outputImage {
            let noise=random.cropped(to:img.extent).applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:0,kCIInputContrastKey:0.55])
            let noisy=noise.applyingFilter("CISoftLightBlendMode",parameters:[kCIInputBackgroundImageKey:img]).cropped(to:img.extent)
            img=img.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:noisy,kCIInputTimeKey:r.grain]).cropped(to:img.extent)
        }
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
    let initialFilm:String
    let isRaw:Bool
    let note:String
    let save:(Data?) -> Void
    let close:() -> Void
    @State private var recipe = EditRecipe()
    @State private var rendered:UIImage?
    @State private var originalPreview:UIImage?
    @State private var before = false
    @State private var exporting = false
    @State private var showError = false
    @State private var tool = "Фильтры"
    @State private var aesthetic:Double?
    @State private var filterThumbnails:[String:UIImage]=[:]
    @State private var pending:DispatchWorkItem?
    @State private var revision = UUID()
    private let mint = Color(red:0.40,green:0.88,blue:0.72)
    private let filters = ["Оригинал","Editorial","Cinematic","Analog","Natural","Noir","Кино","Плёнка","Винтаж","Моно","Мягкий","Контраст"]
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
                    if !note.isEmpty { Text(note).font(.system(size:10)).foregroundStyle(mint).lineLimit(1).minimumScaleFactor(0.65) }
                    Spacer()
                    Button { recipe = EditRecipe(); before = false } label: { Label("Сброс",systemImage:"arrow.counterclockwise").font(.caption).padding(8) }
                }.padding(.horizontal,16)
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:6) { ForEach(["Фильтры","Свет","Цвет","Детали","Кадр","AI Studio"],id:\.self) { t in Button { tool = t } label: { Text(t).font(.caption.bold()).padding(.horizontal,13).padding(.vertical,10).background(tool == t ? mint : .white.opacity(0.08),in:Capsule()).foregroundStyle(tool == t ? .black : .white) } } }.padding(.horizontal,12)
                }
                editorControls
                HStack { Text(isRaw ? "RAW: оригинал DNG, правки JPEG":"Оригинал не изменяется").font(.system(size:10)).foregroundStyle(.secondary); Spacer(); if let aesthetic {Text(String(format:"Vision %+.2f",aesthetic)).font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(mint)} }.padding(.horizontal,16).padding(.bottom,6)
            }.foregroundStyle(.white)
        }.onAppear {
            if initialFilm != "Оригинал" {recipe.filter=initialFilm;recipe.strength=1}
            schedulePreview(initial:true)
            let bytes=data,names=filters
            EditEngine.shared.queue.async {let images=EditEngine.shared.thumbnails(bytes,names:names);DispatchQueue.main.async{filterThumbnails=images}}
            if #available(iOS 18.0,*),let cg=original.cgImage {Task {if let score=try? await CalculateImageAestheticsScoresRequest().perform(on:cg){aesthetic=Double(score.overallScore)}}}
        }
        .onChange(of:recipe) { _ in schedulePreview() }
        .onDisappear { pending?.cancel(); EditEngine.shared.clear() }
        .alert("Не удалось обработать снимок",isPresented:$showError) { Button("OK",role:.cancel) {} }
    }
    @ViewBuilder private var editorControls: some View {
                Group {
                    switch tool {
                    case "Свет": ScrollView { VStack(spacing:6) { editSlider("Экспозиция",value:$recipe.exposure,range:-2...2); editSlider("Яркость",value:$recipe.brightness,range:-0.3...0.3); editSlider("Контраст",value:$recipe.contrast,range:0.5...1.6);editSlider("Тени",value:$recipe.shadows,range:0...1);editSlider("Света",value:$recipe.highlights,range:0...1) } }
                    case "Цвет": VStack(spacing:6) { editSlider("Насыщенность",value:$recipe.saturation,range:0...2); editSlider("Теплота",value:$recipe.warmth,range:-1...1) }
                    case "Детали": ScrollView { VStack(spacing:6) { editSlider("Резкость",value:$recipe.sharpness,range:0...1); editSlider("Виньетка",value:$recipe.vignette,range:0...2);editSlider("Зерно",value:$recipe.grain,range:0...0.7) } }
                    case "AI Studio": VStack(alignment:.leading,spacing:8) { Toggle("Умное кадрирование",isOn:$recipe.smartCrop);Toggle("Размытие фона человека",isOn:$recipe.backgroundBlur);Toggle("Автоулучшение света",isOn:$recipe.auto) }.font(.caption).tint(mint)
                    case "Кадр": VStack(spacing:10) {
                        ScrollView(.horizontal,showsIndicators:false) { HStack { ForEach(["Исходный","1:1","4:5","3:4","16:9"],id:\.self) { ratio in Button { recipe.crop = ratio } label: { Text(ratio).font(.caption.bold()).padding(9).background(recipe.crop == ratio ? mint.opacity(0.25) : .white.opacity(0.08),in:RoundedRectangle(cornerRadius:8)) } } } }
                        Button { recipe.rotation = (recipe.rotation+1)%4 } label: { Label("Повернуть на 90°",systemImage:"rotate.right").font(.caption.bold()).padding(7) }
                    }
                    default: VStack(spacing:6) {
                        ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:7) { ForEach(filters,id:\.self) { f in Button { recipe.filter = f; UISelectionFeedbackGenerator().selectionChanged() } label: { VStack(spacing:5) {
                            Group { if let thumb=filterThumbnails[f] {Image(uiImage:thumb).resizable().scaledToFill()} else {Image(systemName:"camera.filters").font(.system(size:20)).frame(maxWidth:.infinity,maxHeight:.infinity)} }.frame(width:57,height:49).background(.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius:9)).overlay{RoundedRectangle(cornerRadius:9).strokeBorder(recipe.filter==f ? mint:.clear,lineWidth:2)}
                            Text(f).font(.system(size:10)) }.foregroundStyle(recipe.filter == f ? mint : .white) } } } }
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

// MARK: - Lightweight analysis of the actual sensor frame
private struct LumaFrame {
    let width:Int
    let height:Int
    let bytes:[UInt8]
    init?(_ buffer:CVPixelBuffer) {
        guard CVPixelBufferIsPlanar(buffer) else { return nil }
        CVPixelBufferLockBaseAddress(buffer,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer,0) else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer,0), h = CVPixelBufferGetHeightOfPlane(buffer,0), stride = CVPixelBufferGetBytesPerRowOfPlane(buffer,0)
        guard w > 0, h > 0 else { return nil }
        let scale = min(1,160.0/Double(max(w,h))), dw = max(8,Int(Double(w)*scale)), dh = max(8,Int(Double(h)*scale))
        let p = base.assumingMemoryBound(to:UInt8.self)
        var result = [UInt8](); result.reserveCapacity(dw*dh)
        for y in 0..<dh { for x in 0..<dw { result.append(p[min(h-1,y*h/dh)*stride+min(w-1,x*w/dw)]) } }
        width = dw; height = dh; bytes = result
    }
    func histogram() -> [Double] { var bins = Array(repeating:0.0,count:16); for b in bytes { bins[Int(b)/16] += 1 }; return bins }
    var contrast:Double {
        let count = Double(max(1,bytes.count)); let mean = bytes.reduce(0.0){$0+Double($1)}/count
        return sqrt(bytes.reduce(0.0){$0+pow(Double($1)-mean,2)}/count)/255
    }
    func value(_ x:Int,_ y:Int) -> Double { Double(bytes[min(height-1,max(0,y))*width+min(width-1,max(0,x))])/255 }
    func metrics(_ r:CGRect) -> (texture:Double,clipping:Double,border:Double,symmetry:Double,light:Double) {
        let x0 = max(1,Int(r.minX*CGFloat(width))), x1 = min(width-1,Int(r.maxX*CGFloat(width)))
        let y0 = max(1,Int(r.minY*CGFloat(height))), y1 = min(height-1,Int(r.maxY*CGFloat(height)))
        guard x1>x0,y1>y0 else { return (0,1,1,0,0) }
        var e=0.0,clipped=0.0,border=0.0,bn=0.0,sym=0.0,light=0.0,n=0.0
        for y in stride(from:y0,to:y1,by:2) { for x in stride(from:x0,to:x1,by:2) {
            let v=value(x,y), edge=abs(value(x+1,y)-value(x-1,y))+abs(value(x,y+1)-value(x,y-1))
            e += edge; light += v; n += 1; if v<0.025 || v>0.975 { clipped += 1 }
            if x-x0<4 || x1-x<4 || y-y0<4 || y1-y<4 { border += edge; bn += 1 }
            sym += abs(v-value(x0+x1-1-x,y))
        } }
        return (e/max(1,n),clipped/max(1,n),border/max(1,bn),1-sym/max(1,n),light/max(1,n))
    }
    func overlay(zebra:Bool,peaking:Bool) -> UIImage? {
        var rgba = Array(repeating:UInt8(0),count:width*height*4)
        for y in 1..<(height-1) { for x in 1..<(width-1) {
            let i=(y*width+x)*4, v=bytes[y*width+x]
            if zebra && v>=247 && (x+y)%8<4 { rgba[i]=255; rgba[i+1]=210; rgba[i+2]=45; rgba[i+3]=210 }
            else if peaking {
                let gradient=abs(Int(bytes[y*width+x+1])-Int(bytes[y*width+x-1]))+abs(Int(bytes[(y+1)*width+x])-Int(bytes[(y-1)*width+x]))
                if gradient>92 { rgba[i]=250; rgba[i+1]=58; rgba[i+2]=72; rgba[i+3]=210 }
            }
        } }
        guard let provider=CGDataProvider(data:Data(rgba) as CFData), let cg=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { return nil }
        return UIImage(cgImage:cg)
    }
}

private struct CompositionCandidate {
    let rect:CGRect
    let score:Double
    let reason:String
}
struct CropPreview: Identifiable {
    let id=UUID()
    let rect:CGRect
    let image:UIImage
    let model:Double?
    let score:Double
    let reason:String
}
private struct CompositionResult {
    let rect:CGRect
    let modelScore:Double?
    let count:Int
    let reason:String
    let previews:[CropPreview]
}
private enum CompositionEngine {
    static func scene(labels:String,faces:Int,people:Int) -> String {
        if max(faces,people)>1 { return "Группа" }
        if faces>0 || people>0 { return "Портрет" }
        let interior=["interior","room","furniture","living_room","bedroom","kitchen","chair","couch","table","indoor"]
        let built=["architecture","building","tower","bridge","church","city","street","skyscraper"]
        let landscape=["landscape","mountain","sky","ocean","lake","beach","forest","field","waterfall","sunset","nature"]
        let detail=["flower","insect","food","macro","jewelry"]
        if interior.contains(where:{labels.contains($0)}) { return "Интерьер" }
        if built.contains(where:{labels.contains($0)}) { return "Архитектура" }
        if landscape.contains(where:{labels.contains($0)}) { return "Пейзаж" }
        if detail.contains(where:{labels.contains($0)}) { return "Детали" }; return "Предмет / сцена"
    }
    static func top(_ r:CGRect)->CGRect { CGRect(x:r.minX,y:1-r.maxY,width:r.width,height:r.height) }
    static func pose(_ observation:VNHumanBodyPoseObservation?) -> ([CGPoint],String) {
        guard let observation, let joints=try? observation.recognizedPoints(.all) else { return ([],"") }
        let names:[VNHumanBodyPoseObservation.JointName]=[.nose,.neck,.leftShoulder,.rightShoulder,.leftElbow,.rightElbow,.leftWrist,.rightWrist,.root,.leftHip,.rightHip,.leftKnee,.rightKnee,.leftAnkle,.rightAnkle]
        let points=names.compactMap { name -> CGPoint? in guard let j=joints[name],j.confidence>0.45 else{return nil}; return CGPoint(x:j.location.x,y:1-j.location.y) }
        if let l=joints[.leftShoulder],let r=joints[.rightShoulder],l.confidence>0.5,r.confidence>0.5 {
            if abs(l.location.y-r.location.y)<0.025 { return (points,"Для живой позы слегка разверни плечи") }
            return (points,"Расслабь плечи, оставь пространство по направлению взгляда")
        }
        return (points,points.count>=5 ? "Не обрезай руки и суставы у края кадра" : "")
    }
    static func anchor(subjects:[CGRect],pixels:LumaFrame)->CGRect? {
        let valid=subjects.filter{$0.width>0.04 && $0.height>0.04 && $0.width<0.9 && $0.height<0.9}
        if let best=valid.max(by:{ pixels.metrics(top($0)).texture < pixels.metrics(top($1)).texture }), pixels.metrics(top(best)).texture>0.035 { return best }
        // Search real textured patches rather than guessing a screen-fixed point.
        var best:CGRect?; var value=0.045
        for y in [0.12,0.32,0.52,0.68] { for x in [0.10,0.30,0.50,0.68] {
            let r=CGRect(x:x,y:y,width:0.22,height:0.22), m=pixels.metrics(r)
            let score=m.texture*(1-m.clipping)
            if score>value { value=score; best=top(r) }
        } }; return best
    }
    static func candidates(pixels:LumaFrame,subjects:[CGRect],faces:[CGRect],scene:String,style:String)->[CompositionCandidate] {
        let full=CGRect(x:0,y:0,width:1,height:1)
        let objects=subjects.map(top), heads=faces.map(top)
        let symmetric=scene=="Архитектура" || scene=="Интерьер" || style=="Minimal"
        let portrait=scene=="Портрет" || scene=="Группа" || style=="Editorial"
        func rate(_ r:CGRect)->CompositionCandidate {
            let m=pixels.metrics(r)
            let base=0.5 + min(0.25,m.texture*1.5) - m.clipping*0.38 - max(0,m.border-m.texture)*0.60 - abs(m.light-0.50)*0.16
            var score=base - (1-Double(r.width))*0.13
            var reason="Чистые края и баланс света"
            if symmetric { score += 0.26*m.symmetry; reason="Геометрия, симметрия и чистые края" }
            if style=="Minimal" { score -= m.texture*0.2 }
            if style=="Landscape" || scene=="Пейзаж" { score -= (1-Double(r.width))*0.12; reason="Сохранение пространства и светов" }
            if style=="Cinematic" { score += min(0.1,m.texture*0.35);score -= abs(m.light-0.44)*0.12 }
            if style=="Natural" {score -= (1-Double(r.width))*0.10;score -= m.clipping*0.13}
            if style=="Analog" {score -= abs(m.light-0.50)*0.10;score -= max(0,m.border-m.texture)*0.18}
            if !objects.isEmpty {
                let weights=objects.map{ max(0.001,Double($0.width*$0.height)) }
                var coverage=0.0
                for (i,b) in objects.enumerated() { let overlap=r.intersection(b); if !overlap.isNull { coverage += weights[i]*Double(overlap.width*overlap.height)/max(0.00001,Double(b.width*b.height)) } }
                score += 0.23*coverage/max(0.001,weights.reduce(0,+))
                if let subject=objects.max(by:{$0.width*$0.height<$1.width*$1.height}),r.contains(CGPoint(x:subject.midX,y:subject.midY)) {
                    let x=Double((subject.midX-r.minX)/r.width), y=Double((subject.midY-r.minY)/r.height)
                    let third=min(abs(x-1.0/3),abs(x-2.0/3)), centered=abs(x-0.5)
                    score += 0.14*(1-min(1,(symmetric ? centered : min(third,centered+0.035))*3))
                    if portrait { score += 0.10*(1-min(1,abs(y-0.36)*2.5)); reason="Свободное пространство вокруг лица" }
                    else if !symmetric { reason="Главный объект и свободное пространство" }
                }
            }
            for face in heads {
                let intersection=r.intersection(face)
                let fraction=intersection.isNull ? 0 : Double(intersection.width*intersection.height)/max(0.0001,Double(face.width*face.height))
                if fraction<0.99 { score -= (1-fraction)*0.75 }
                else if face.minY-r.minY<0.025*r.height { score -= 0.15 }
            }
            if r.width<0.6 && portrait && heads.count>1 { score -= 0.30 }
            return CompositionCandidate(rect:r,score:score,reason:reason)
        }
        var all=[rate(full)]
        for scale:CGFloat in [0.88,0.76,0.64,0.52] {
            let gap=1-scale
            for x:CGFloat in [0,gap/2,gap] { for y:CGFloat in [0,gap/2,gap] { all.append(rate(CGRect(x:x,y:y,width:scale,height:scale))) } }
        }
        // Keep the full frame and several non-duplicate finalists at different zoom levels.
        var finalists=[all[0]]
        for c in all.dropFirst().sorted(by:{$0.score>$1.score}) {
            if finalists.dropFirst().contains(where:{abs($0.rect.midX-c.rect.midX)<0.055 && abs($0.rect.midY-c.rect.midY)<0.055 && abs($0.rect.width-c.rect.width)<0.15}) { continue }
            finalists.append(c); if finalists.count>=8 { break }
        }; return finalists
    }
    static func choose(image:CGImage,candidates:[CompositionCandidate]) async -> CompositionResult {
        let baseline=candidates.first ?? CompositionCandidate(rect:CGRect(x:0,y:0,width:1,height:1),score:0,reason:"Исходный кадр")
        var best=baseline, bestScore = -Double.infinity, baseScore=baseline.score, modelScore:Double?, baseModel:Double?
        var previews:[CropPreview]=[]
        for (i,c) in candidates.enumerated() {
            if Task.isCancelled { break }
            let rect=CGRect(x:c.rect.minX*CGFloat(image.width),y:c.rect.minY*CGFloat(image.height),width:c.rect.width*CGFloat(image.width),height:c.rect.height*CGFloat(image.height)).integral.intersection(CGRect(x:0,y:0,width:image.width,height:image.height))
            var combined=c.score, aesthetic:Double?
            if #available(iOS 18.0,*),let crop=image.cropping(to:rect),let observation=try? await CalculateImageAestheticsScoresRequest().perform(on:crop) {
                aesthetic=Double(observation.overallScore); combined += 0.85*Double(observation.overallScore)
                if observation.isUtility { combined -= 0.08 }
            }
            if let crop=image.cropping(to:rect) {previews.append(CropPreview(rect:c.rect,image:UIImage(cgImage:crop),model:aesthetic,score:combined,reason:c.reason))}
            if i==0 { baseScore=combined; baseModel=aesthetic }
            if combined>bestScore { bestScore=combined; best=c; modelScore=aesthetic }
        }
        // Small numerical changes are not a reason to tell the user to zoom.
        if bestScore-baseScore<0.075 { best=baseline; modelScore=baseModel }
        return CompositionResult(rect:best.rect,modelScore:modelScore,count:candidates.count,reason:best.rect.width>0.99 ? "Нет убедительно лучшего кадрирования":best.reason,previews:previews.sorted{$0.score>$1.score})
    }
}

private enum FilmLook {
    static let names=["Оригинал","Editorial","Cinematic","Analog","Natural","Noir"]
    static func apply(_ img:CIImage,name:String)->CIImage {
        switch name {
        case "Editorial": return img.applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:1.10,kCIInputSaturationKey:0.82,kCIInputBrightnessKey:0.015])
        case "Cinematic": return img.applyingFilter("CIPhotoEffectProcess").applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:0.84,kCIInputContrastKey:1.08])
        case "Analog": return img.applyingFilter("CIPhotoEffectTransfer")
        case "Natural": return img.applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:1.04,kCIInputSaturationKey:1.05])
        case "Noir": return img.applyingFilter("CIPhotoEffectNoir")
        default:return img
        }
    }
}
private enum PhotoQuality {
    static func dimensions(_ bytes:Data)->String {
        guard let src=CGImageSourceCreateWithData(bytes as CFData,nil),let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],let w=props[kCGImagePropertyPixelWidth as String] as? NSNumber,let h=props[kCGImagePropertyPixelHeight as String] as? NSNumber else{return ""}
        return "\(w.intValue)×\(h.intValue)"
    }
    static func thumbnail(_ bytes:Data,limit:Int)->UIImage? {
        if let src=CGImageSourceCreateWithData(bytes as CFData,nil),let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:limit] as CFDictionary) { return UIImage(cgImage:cg) }
        guard let source=CIImage(data:bytes,options:[.applyOrientationProperty:true]),!source.extent.isEmpty else{return nil}
        let scale=min(1,CGFloat(limit)/max(source.extent.width,source.extent.height)), img=source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        return CIContext().createCGImage(img,from:img.extent).map{UIImage(cgImage:$0)}
    }
    static func sharpness(_ image:UIImage)->Double {
        guard let cg=image.cgImage else{return 0}; let w=128,h=128
        var bytes=Array(repeating:UInt8(0),count:w*h)
        let ok=bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx=CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return false}
            ctx.draw(cg,in:CGRect(x:0,y:0,width:w,height:h)); return true
        }
        guard ok else{return 0}; var energy=0.0
        for y in 1..<(h-1) {for x in 1..<(w-1) { let i=y*w+x; let l=4*Int(bytes[i])-Int(bytes[i-1])-Int(bytes[i+1])-Int(bytes[i-w])-Int(bytes[i+w]); energy += Double(l*l) }}
        return min(1,log1p(energy/Double((w-2)*(h-2)))/9)
    }
}
