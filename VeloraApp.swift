import SwiftUI
import AVFoundation
import Photos
import UIKit
import Vision
import CoreMotion
import CoreImage
import ImageIO
import PhotosUI
import Combine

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
    private let analysisQueue = DispatchQueue(label: "velora.analysis", qos: .utility)
    private let deliveryQueue = DispatchQueue(label: "velora.frames", qos: .userInitiated)
    private let analysisSlot = DispatchSemaphore(value: 1)
    fileprivate let filmRenderer = LiveFilmRenderer()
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

    // Creative features own their state on analysisQueue; UI state stays on main.
    @Published var directorRunning = false
    @Published var directorShots: [DirectorShot] = []
    @Published var directorSelection: DirectorShot?
    @Published var referenceImage: UIImage?
    @Published var referenceDistance: Float?
    @Published var referenceHint = ""
    private var referenceGray: [Double]?
    @Published var creativeMode: CreativeMode = .photo
    @Published var creativeProgress = ""
    @Published var poseMatchText = ""
    @Published var smileReady = false
    @Published var lightAdvice = ""
    @Published var lightAssistant = true
    private var lightWorker = true
    private var lightLast = 0.0
    private var directorWorker = false
    private var directorScoring = false
    private var directorGeneration = 0
    private var directorLast = 0.0
    private var directorFrames: [DirectorShot] = []
    private var directorTask: Task<Void,Never>?
    private var referenceFeature: VNFeaturePrintObservation?
    private var referenceWorker = false
    private var referenceLast = 0.0
    private var poseTemplateWorker: PoseTemplate?
    private var smileWorker = false
    private var smileLast = 0.0
    private var creativeWorker: CreativeAccumulator?
    private var creativeToken = UUID()
    private var creativeActive = false
    private var lastPreviewAspect: CGFloat = 0
    private var toolsWorker = false
    private var zebraWorker = false
    private var peakingWorker = false
    private var toolsLast = 0.0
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
    @Published var zebra = false
    @Published var peaking = false
    @Published var film = "Оригинал"
    @Published var filmPreview = true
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
        lightAdvice=""; advice = "Поиск композиции…"; arrow = "viewfinder"; sceneLabel = "Поиск сцены"; zoomHint = ""; zoomSuggested = false
    }
    func setTools() {
        let z = zebra, p = peaking, f = filmPreview ? film : "Оригинал"
        liveFilmEnabled = f != "Оригинал"
        filmRenderer.setProfile(f)
        if !z && !p { assistImage = nil }
        analysisQueue.async { self.zebraWorker = z; self.peakingWorker = p; self.toolsWorker = z || p }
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
        filmRenderer.setSuspended(directorRunning || creativeActive)
        let active = aiUI || histogramUI || zebra || peaking || liveFilmEnabled || directorRunning || referenceImage != nil || creativeActive
        queue.async { self.deliveryEnabled = active; self.analysisOutput.connection(with:.video)?.isEnabled = active }
    }
    func beginDirector() {
        guard ready, !busy, !switching, !directorRunning else { return }
        directorRunning = true; directorShots = []; directorSelection = nil
        clearGuide(); updateAnalysisDelivery()
        analysisQueue.async {
            self.resetTracking(); self.directorGeneration += 1; self.directorTask?.cancel()
            self.directorWorker = true; self.directorScoring=false; self.directorFrames = []; self.directorLast = 0
            let generation = self.directorGeneration
            self.analysisQueue.asyncAfter(deadline:.now()+9) {
                if self.directorWorker && self.directorGeneration == generation { self.finishDirector() }
            }
        }
    }
    func cancelDirector() {
        directorShots = []; directorRunning = false; updateAnalysisDelivery()
        analysisQueue.async { self.directorGeneration += 1; self.directorTask?.cancel(); self.directorWorker = false; self.directorScoring=false; self.directorFrames = []; self.resetTracking() }
    }
    private func finishDirector() {
        directorWorker = false; directorScoring=true
        let frames = directorFrames, generation = directorGeneration
        directorFrames = []
        directorTask = Task.detached(priority:.utility) { [weak self] in
            var scored: [DirectorShot] = []
            for var shot in frames {
                guard !Task.isCancelled else { return }
                if #available(iOS 18.0,*), let cg = shot.image.cgImage,
                   let result = try? await CalculateImageAestheticsScoresRequest().perform(on:cg) {
                    shot.score += 0.8 * Double(result.overallScore)
                    shot.model = true
                }
                scored.append(shot)
            }
            let results = scored.sorted { $0.score > $1.score }
            guard let self, !Task.isCancelled else { return }
            self.analysisQueue.async {
                guard self.directorGeneration == generation else { return }
                self.directorScoring=false;self.resetTracking()
                DispatchQueue.main.async {
                    guard self.directorRunning else { return }
                    self.directorShots = results; self.directorRunning = false; self.updateAnalysisDelivery();if results.isEmpty {self.report("Не удалось получить ракурсы. Проверь свет и повтори сканирование.")}
                }
            }
        }
    }
    func useDirectorShot(_ shot: DirectorShot) {
        directorSelection = shot; setReference(shot.image)
    }
    func setReference(_ image:UIImage?) {
        referenceImage = image; referenceDistance = nil; referenceHint=""; updateAnalysisDelivery()
        analysisQueue.async {
            self.referenceWorker = image != nil; self.referenceFeature = image?.cgImage.flatMap { CreativeVision.feature($0) }; self.referenceGray=image?.cgImage.flatMap {CreativeVision.gray($0)}; self.referenceLast = 0
        }
    }
    func setPoseTemplate(_ template:PoseTemplate?) {
        poseMatchText = ""
        setPose(template != nil)
        analysisQueue.async { self.poseTemplateWorker = template }
    }
    func setLightAssistant(_ enabled:Bool) {
        lightAssistant=enabled;lightAdvice=""
        analysisQueue.async {self.lightWorker=enabled;self.lightLast=0}
    }
    func completeDirector() {
        analysisQueue.async {if self.directorWorker {self.finishDirector()}}
    }
    func setSmile(_ enabled:Bool) {
        smileReady = false
        analysisQueue.async { self.smileWorker = enabled; self.smileLast = 0 }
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
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        filmRenderer.offer(buffer)
        guard analysisSlot.wait(timeout: .now()) == .success else { return }
        analysisQueue.async { [weak self] in
            guard let self else { return }
            defer { self.analysisSlot.signal() }
            autoreleasepool { self.analyzeFrame(buffer) }
        }
    }
    private func analyzeFrame(_ buffer: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(max(1,CVPixelBufferGetHeight(buffer)))
        if abs(aspect-lastPreviewAspect)>0.01 { lastPreviewAspect=aspect; DispatchQueue.main.async { self.frameAspect=aspect } }
        if let stack = creativeWorker {
            if stack.offer(buffer,now:now) {
                let progress = stack.count
                DispatchQueue.main.async { if self.creativeActive && self.creativeToken==stack.token {self.creativeProgress = "Кадр \(progress) / \(stack.goal)"} }
                if stack.count >= stack.goal { finishCreative(stack) }
                else if stack.mode == .macroStack {stack.focusReady=false;prepareMacroFocus(stack,index:stack.count)}
            }
            return
        }
        if directorWorker {
            if now-directorLast >= 0.85, let cg=smallImage(buffer,limit:640), let pixels=LumaFrame(buffer) {
                directorLast=now
                let feature=CreativeVision.feature(cg)
                let distinct = directorFrames.last.map { previous in
                    if let a=previous.feature,let b=feature,let d=CreativeVision.distance(a,b) {return d>0.10}
                    return true
                } ?? true
                if distinct || directorFrames.isEmpty {
                    let metrics=pixels.metrics(CGRect(x:0,y:0,width:1,height:1))
                    let score=0.5+min(0.25,metrics.texture)-metrics.clipping*0.6-abs(metrics.light-0.5)*0.18
                    let shot=DirectorShot(image:UIImage(cgImage:cg),score:score,feature:feature)
                    directorFrames.append(shot)
                    let frames=directorFrames
                    DispatchQueue.main.async { if self.directorRunning {self.directorShots=frames} }
                }
                if directorFrames.count>=6 {finishDirector()}
            }
            return
        }
        if directorScoring {return}
        if referenceWorker && now-referenceLast>0.85,let ref=referenceFeature,let cg=smallImage(buffer,limit:480) {
            referenceLast=now
            let distance=CreativeVision.feature(cg).flatMap {CreativeVision.distance(ref,$0)}
            let hint = self.referenceGray.flatMap { a in CreativeVision.gray(cg).flatMap {b in FrameAlignment.match(a,b)} }.map {alignment in
                let x=alignment.x,y=alignment.y
                if abs(x)<=1 && abs(y)<=1 {return "Кадр близок к референсу"}
                if abs(x)>abs(y) {return x>0 ? "Поверни вправо для совмещения" : "Поверни влево для совмещения"}
                return y>0 ? "Опусти камеру для совмещения" : "Подними камеру для совмещения"
            } ?? "Совмести объект с наложением вручную"
            DispatchQueue.main.async {if self.referenceImage != nil {self.referenceDistance=distance;self.referenceHint=hint}}
        }
        guard analysisEnabled || histogramEnabled || toolsWorker else { return }
        let heat=ProcessInfo.processInfo.thermalState
        let reduced=heat == .serious || heat == .critical
        let interval = analysisEnabled ? (reduced ? 0.45:0.24) : toolsWorker ? 0.18 : 0.60
        guard now - lastAnalysis >= interval else { return }; lastAnalysis = now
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
        guard analysisEnabled else { return }
        if lightWorker && now-lightLast>1.5, let cg=smallImage(buffer,limit:400),let pixels=LumaFrame(buffer) {
            lightLast=now
            let req=VNDetectFaceRectanglesRequest()
            _ = try? VNImageRequestHandler(cgImage:cg,orientation:.up,options:[:]).perform([req])
            let face=req.results?.max(by:{$0.boundingBox.width<$1.boundingBox.width}).map{CompositionEngine.top($0.boundingBox)}
            let bounds=face ?? CGRect(x:0.1,y:0.15,width:0.8,height:0.7)
            let left=pixels.metrics(CGRect(x:bounds.minX,y:bounds.minY,width:bounds.width/2,height:bounds.height))
            let right=pixels.metrics(CGRect(x:bounds.midX,y:bounds.minY,width:bounds.width/2,height:bounds.height))
            let brightness=(left.light+right.light)/2
            let hint:String
            if brightness<0.24 {hint=face == nil ? "Темновато: найди более освещённый ракурс или опору" : "Лицо в тени: поверни человека к более яркой стороне"}
            else if (left.clipping+right.clipping)/2>0.30 {hint="Резкие света или глубокие тени: проверь Zebra и EV"}
            else if abs(left.light-right.light)>0.18 {hint=face == nil ? "Свет распределён неравномерно: попробуй изменить ракурс" : "На лице ярче \(left.light>right.light ? "слева":"справа") по экрану; для мягкого портрета поверни лицо к свету"}
            else {hint=face == nil ? "Свет в центральной области сбалансирован" : "Свет на лице достаточно равномерный"}
            DispatchQueue.main.async {if self.aiUI && self.lightAssistant {self.lightAdvice=hint}}
        }
        if smileWorker && now-smileLast>0.65, let cg=smallImage(buffer,limit:480) {
            smileLast=now;let smiling=CreativeVision.smile(cg)
            DispatchQueue.main.async { if self.aiUI { self.smileReady=smiling } }
        }
        if poseWorker && now-poseLast>0.9, let small = smallImage(buffer,limit:480) {
            poseLast = now
            let request = VNDetectHumanBodyPoseRequest()
            if (try? VNImageRequestHandler(cgImage:small,orientation:.up,options:[:]).perform([request])) != nil {
                let result = CompositionEngine.pose(request.results?.first)
                let match = self.poseTemplateWorker.map { $0.feedback(request.results?.first) } ?? ""
                DispatchQueue.main.async { if self.poseEnabled { self.poseMatchText=match } }
                DispatchQueue.main.async { if self.poseEnabled && self.aiUI { self.posePoints = result.0; self.poseAdvice = result.1.isEmpty ? "Покажи человека в кадре, лучше по пояс или в полный рост":result.1 } }
            }
        }
        if targetLost && now < retryDelay { return }
        if targetLost { resetTracking() }
        if referenceWorker { return }
        if let req = tracker {
            do { try sequence.perform([req], on:buffer, orientation:.up) } catch { loseTarget(); return }
            guard let result = req.results?.first as? VNDetectedObjectObservation, result.confidence >= 0.42 else { loseTarget(); return }
            req.inputObservation = result; trackedAnchor = result.boundingBox
            if winningCrop != nil { publishTracked(aspect:aspect) }
            return
        }
        guard !searchInFlight, let pixels = LumaFrame(buffer), let cg = smallImage(buffer,limit:640) else { return }
        if pixels.contrast < 0.045 { loseTarget("Мало деталей — наведи на выразительный объект"); return }
        let faces = VNDetectFaceRectanglesRequest(), attention = VNGenerateAttentionBasedSaliencyImageRequest(), objects = VNGenerateObjectnessBasedSaliencyImageRequest(), classify = VNClassifyImageRequest(), people = VNDetectHumanBodyPoseRequest(), bodies=VNDetectHumanRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage:cg,orientation:.up,options:[:])
        do { bodies.upperBodyOnly=false;try handler.perform([faces,attention,objects,classify,people,bodies]) } catch { loseTarget("Не удалось распознать сцену"); return }
        let faceRects = (faces.results ?? []).map { $0.boundingBox }
        let objectRects = (objects.results?.first?.salientObjects ?? []).map { $0.boundingBox }
        let attentionRects = (attention.results?.first?.salientObjects ?? []).map { $0.boundingBox }
        let labels = (classify.results ?? []).prefix(10).filter{$0.confidence > 0.08}.map{$0.identifier.lowercased()}.joined(separator:" ")
        let scene = CompositionEngine.scene(labels:labels, faces:faceRects.count, people:people.results?.count ?? 0)
        sceneKind = scene
        let bodyRects=(bodies.results ?? []).map{$0.boundingBox}; let subjectRects = !bodyRects.isEmpty ? bodyRects : (!faceRects.isEmpty ? faceRects : (!objectRects.isEmpty ? objectRects : attentionRects))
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
                DispatchQueue.main.async { guard self.aiUI else { return }; self.searching = false; self.aiScore = result.modelScore; self.aiModel = result.modelScore != nil; self.guideCount = result.count; self.guideReason = result.reason + " • " + CreativeVision.coach(scene:scene, crop:result.rect); self.alternatives = result.previews }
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
                    self.analysisOutput.setSampleBufferDelegate(self, queue: self.deliveryQueue)
                    DispatchQueue.main.async { self.aiAvailable = true }
                }
                self.session.commitConfiguration()
                self.configured = true
                self.discover(front: false)
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    func stop() { cancelCreative(); if directorRunning {cancelDirector()}; analysisQueue.async { self.resetTracking() }; queue.async { if self.session.isRunning { self.session.stopRunning() } } }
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
                self.assistImage = nil; self.filmRenderer.invalidate(); self.ready = true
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
        pendingControl?.cancel(); macro = false; macroReturnID = nil; aeafLocked = false; lockPending = false; assistImage=nil;filmRenderer.invalidate();newTarget()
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
        guard !busy,!switching else{return}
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
    func startCreative(_ mode: CreativeMode) {
        guard mode.isStack, ready, !busy, !switching else {return}
        guard !rawMode else {report("Для объединения кадров выключи RAW");return}
        if mode == .macroStack && (!macro || !canFocus) {report("Включи Макро и выбери поддерживаемый ручной фокус");return}
        let token=UUID(); creativeToken=token; creativeActive=true; busy=true
        creativeProgress="Подготовка…"; capturedFilm=film; capturePulse += 1
        cancelDirector(); updateAnalysisDelivery()
        let flipOutput=front && !mirror
        analysisQueue.async {
            self.resetTracking()
            let stack=CreativeAccumulator(mode:mode,token:token,flip:flipOutput)
            self.creativeWorker=stack
            if mode == .macroStack {stack.focusReady=false;self.prepareMacroFocus(stack,index:0)}
            self.analysisQueue.asyncAfter(deadline:.now()+9) {
                guard let stack=self.creativeWorker,stack.token==token else{return}
                self.finishCreative(stack)
            }
        }
    }
    private func prepareMacroFocus(_ stack:CreativeAccumulator,index:Int) {
        queue.async {
            guard let d=self.input?.device,d.isLockingFocusWithCustomLensPositionSupported,d.isFocusModeSupported(.locked) else {return}
            do {
                try d.lockForConfiguration();defer{d.unlockForConfiguration()}
                if index == 0 {self.macroStackCenter=d.lensPosition;self.lockGeneration += 1;d.isSubjectAreaChangeMonitoringEnabled=false}
                let pos=min(1,max(0,self.macroStackCenter+Float(index-2)*0.10))
                d.setFocusModeLocked(lensPosition:pos) { _ in
                    self.analysisQueue.asyncAfter(deadline:.now()+0.22) {
                        guard self.creativeWorker?.token==stack.token else{return};stack.focusReady=true
                    }
                }
            } catch {self.report("Ручной фокус для Macro Stack недоступен")}
        }
    }
    private var macroStackCenter:Float=0.5
    func cancelCreative() {
        guard creativeActive else{return}
        creativeToken=UUID();creativeActive=false;busy=false;creativeProgress="";updateAnalysisDelivery();if creativeMode == .macroStack {resetAuto()}
        analysisQueue.async {self.creativeWorker=nil}
    }
    private func finishCreative(_ stack:CreativeAccumulator) {
        creativeWorker=nil
        let token=stack.token, mode=stack.mode
        let result=stack.result()
        DispatchQueue.main.async {
            guard self.creativeToken==token && self.creativeActive else{return}
            self.creativeActive=false;self.busy=false;self.creativeProgress="";self.updateAnalysisDelivery();if mode == .macroStack {self.resetAuto()}
            guard let (image,data)=result else {self.report("Недостаточно кадров — повтори съёмку");return}
            self.imageIsRaw=false;self.actualPhotoSize=PhotoQuality.dimensions(data);self.bestShotNote=mode.title+" • \(stack.count) кадров";self.data=data;self.image=image
        }
    }
    func captureWhenFocused() {
        queue.async {
            let focused = self.input.map{!$0.device.isAdjustingFocus && !$0.device.isAdjustingExposure} ?? false
            DispatchQueue.main.async { if focused {self.capture()} else {self.report("Автосъёмка отменена: камера ещё фокусируется. Включи Magic Shutter снова.")} }
        }
    }
    func capture() {
        if creativeMode.isStack {startCreative(creativeMode);return}
        guard ready && !busy && !lockPending && !switching else { return }; busy = true; capturePulse += 1; bestShotNote = ""
        let mirrorPhoto = mirror, quality = steadyShot, raw = rawMode, high = highRes, burst = bestShot && !rawMode && !highRes && creativeMode == .photo, flash = flashOn
        capturedFilm = film
        if creativeMode == .cinema {bestShotNote="CINEMA"}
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

// The filtered video is presented by a CALayer, not an observable SwiftUI image.
// At most one rendering job (including presentation) is in flight.
fileprivate final class LiveFilmRenderer {
    private let queue = DispatchQueue(label:"velora.film.preview",qos:.userInitiated)
    private let slot = DispatchSemaphore(value:1)
    private let lock = NSLock()
    private let context = CIContext(options:[.cacheIntermediates:false])
    private var profile = "Оригинал"
    private var suspended=false
    private var revision = 0
    private var last = 0.0
    private weak var target: CALayer?
    // attach, setProfile, invalidate and presentation are main-thread operations.
    func attach(_ layer:CALayer) {
        target = layer
        layer.contentsGravity = .resizeAspect
        layer.isHidden = true
        invalidate()
    }
    func setSuspended(_ value:Bool) {
        lock.lock();let changed=suspended != value;suspended=value;if changed {revision += 1;last=0};lock.unlock()
        if changed {clearLayer()}
    }
    func setProfile(_ value:String) {
        lock.lock(); profile=value; revision += 1; last=0; lock.unlock()
        clearLayer()
    }
    func invalidate() {
        lock.lock(); revision += 1; last=0; lock.unlock()
        clearLayer()
    }
    private func clearLayer() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        target?.contents=nil; target?.isHidden=true
        CATransaction.commit()
    }
    func offer(_ buffer:CVPixelBuffer) {
        let now=CACurrentMediaTime()
        let thermal=ProcessInfo.processInfo.thermalState
        let reduced = thermal == .serious || thermal == .critical
        lock.lock()
        let name=profile, token=revision
        let interval = reduced ? 1.0/10.0 : 1.0/20.0
        guard !suspended,name != "Оригинал", now-last>=interval else {lock.unlock();return}
        guard slot.wait(timeout:.now()) == .success else {lock.unlock();return}
        last=now; lock.unlock()
        queue.async { [weak self] in
            guard let self else{return}
            let image:CGImage? = autoreleasepool {
                let source=CIImage(cvPixelBuffer:buffer)
                let cap:CGFloat = reduced ? 384:640
                let scale=min(1,cap/max(source.extent.width,source.extent.height))
                let small=source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
                return self.context.createCGImage(FilmLook.apply(small,name:name),from:small.extent)
            }
            DispatchQueue.main.async {
                defer {self.slot.signal()}
                self.lock.lock();let valid=self.revision==token && self.profile==name;self.lock.unlock()
                guard valid,let image,let layer=self.target else{return}
                CATransaction.begin();CATransaction.setDisableActions(true)
                layer.contents=image;layer.isHidden=false
                CATransaction.commit()
            }
        }
    }
}
final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    let filterLayer = CALayer()
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        filterLayer.frame=bounds
        CATransaction.commit()
    }
}
struct Preview: UIViewRepresentable {
    let camera: Camera
    let tap: (CGPoint, Bool) -> Void
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView(); v.preview.session = camera.session; v.preview.videoGravity = .resizeAspect
        v.layer.addSublayer(v.filterLayer); camera.filmRenderer.attach(v.filterLayer)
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
    @State private var lastShotNote = ""
    @State private var showInfo = false
    @State private var showAlternatives = false
    @State private var showQuick = false
    @State private var showZoom = false
    @State private var showCreative = false
    @State private var showPoses = false
    @State private var showAcademy = false
    @State private var showDirector = false
    @State private var showReferencePicker = false
    @State private var referencePick: PhotosPickerItem?
    @State private var poseTemplate: PoseTemplate?
    @State private var referenceOpacity = 0.28
    @State private var magic = false
    @State private var magicSmile = false
    @State private var magicArmedAt = Date.distantPast
    @State private var steadySince: Date?
    @State private var clean = false
    @AppStorage("velora.theme") private var theme = "Mint"
    @AppStorage("velora.guide") private var gridType = "Трети"
    @AppStorage("velora.coach") private var showCoach = true
    private let magicClock = Timer.publish(every:0.25,on:.main,in:.common).autoconnect()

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var mint: Color { theme == "Gold" ? Color(red:0.93,green:0.75,blue:0.43) : theme == "Ice" ? Color(red:0.54,green:0.80,blue:1) : Color(red:0.40,green:0.88,blue:0.72) }
    var body: some View {
        ZStack {
            Color(red:0.035,green:0.043,blue:0.042).ignoresSafeArea()
            VStack(spacing:8) {
                topBar.disabled(camera.busy || camera.directorRunning)
                cameraViewport
                if !clean { lensStrip.disabled(camera.busy || camera.directorRunning) }
                if showZoom && !clean { zoomPanel.disabled(camera.busy).transition(.opacity.combined(with:.move(edge:.bottom))) }
                if pro && !clean { proPanel.disabled(camera.busy).transition(.move(edge:.bottom).combined(with:.opacity)) }
                if settings && !pro && !clean { quickPanel.disabled(camera.busy).transition(.opacity.combined(with:.move(edge:.bottom))) }
                if !clean { modeStrip.disabled(camera.busy || camera.directorRunning) }
                shutterBar
            }.foregroundStyle(.white).padding(.bottom,3)
            if let image = camera.image, let bytes = camera.data {
                PhotoEditor(original:image,data:bytes,initialFilm:camera.capturedFilm,initialCinema:camera.bestShotNote == "CINEMA",isRaw:camera.imageIsRaw,note:[camera.bestShotNote,camera.actualPhotoSize].filter{!$0.isEmpty}.joined(separator:" • "),save:{camera.save(edited:$0)},close:{ camera.image = nil; camera.data = nil })
                    .transition(.opacity.combined(with:.scale(scale:0.985))).zIndex(10)
            }
        }.animation(reduceMotion ? nil:.spring(response:0.32,dampingFraction:0.88),value:pro)
        .animation(reduceMotion ? nil:.spring(response:0.32,dampingFraction:0.88),value:settings)
        .animation(reduceMotion ? nil:.spring(response:0.32,dampingFraction:0.88),value:clean)
        .animation(reduceMotion ? nil:.easeInOut(duration:0.24),value:camera.image != nil)
        .onReceive(magicClock) { _ in magicTick() }
        .onChange(of:camera.directorRunning) { running in if !running && !camera.directorShots.isEmpty {showDirector=true} }
        .onChange(of:referencePick) { item in
            guard let item else {return}
            Task { @MainActor in
                if let data=try? await item.loadTransferable(type:Data.self),let image=PhotoQuality.thumbnail(data,limit:900) {camera.directorSelection=nil;camera.setReference(image)}
                else {camera.report("Не удалось загрузить референс")}
                referencePick=nil
            }
        }
        .photosPicker(isPresented:$showReferencePicker,selection:$referencePick,matching:.images)
        .onAppear { camera.start(); level.start() }.onDisappear { cancelTimer(); camera.stop(); level.stop() }
        .onChange(of:camera.capturePulse) { _ in
            flashOpacity = 0.86; UIImpactFeedbackGenerator(style:.soft).impactOccurred()
            withAnimation(.easeOut(duration:0.22)) { flashOpacity = 0 }
        }
        .onChange(of:camera.image != nil) { editing in
            if editing { magic=false;camera.setSmile(false); cancelTimer(); camera.stop(); level.stop(); if let img=camera.image { recentThumb=img }; lastShotData=camera.data; lastShotFilm=camera.capturedFilm; lastShotRaw=camera.imageIsRaw;lastShotNote=camera.bestShotNote }
            else if scenePhase == .active { camera.start(); level.start(); if ai { camera.newTarget() } }
        }
        .onChange(of:scenePhase) { phase in
            if phase == .active && camera.image == nil { camera.start(); level.start() }
            else { magic=false;camera.setSmile(false);cancelTimer(); camera.stop(); level.stop() }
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
        .sheet(isPresented:$showCreative) { creativeSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showPoses) { poseSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showAcademy) { AcademyView(accent:mint).presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showDirector) { directorSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showInfo) { infoSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented:$showAlternatives) { alternativesSheet.presentationDetents([.medium,.large]).presentationDragIndicator(.visible) }
    }
    private var cameraViewport: some View {
    GeometryReader { geo in
        let a = camera.frameAspect > 0.05 ? camera.frameAspect : 0.75
        let w = min(geo.size.width,geo.size.height*a), h = w/a
        let origin = CGPoint(x:(geo.size.width-w)/2,y:(geo.size.height-h)/2)
        ZStack {
            Color.black
            Preview(camera:camera) { p,_ in withAnimation(.spring(response:0.24,dampingFraction:0.8)) { focus = p } }
            if let assist = camera.assistImage, camera.zebra || camera.peaking {
                Image(uiImage:assist).resizable().interpolation(.none).frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false)
            }
            if grid { gridOverlay.frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false) }
            if showLevel { LiveLevel(sensor:level,mint:mint).position(x:geo.size.width/2,y:geo.size.height*0.52).allowsHitTesting(false) }
            if camera.creativeMode == .cinema { CinemaGuide().frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false) }
            if let reference=camera.referenceImage { Image(uiImage:reference).resizable().scaledToFit().frame(width:w,height:h).opacity(referenceOpacity).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false) }
            if let template=poseTemplate { PoseDrawing(template:template,color:mint.opacity(0.65)).frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2).allowsHitTesting(false) }
            if ai && !clean && !camera.directorRunning && camera.referenceImage == nil { aiOverlay(size:geo.size,origin:origin,w:w,h:h) }
            if camera.directorRunning || camera.referenceImage != nil || magic || poseTemplate != nil { creativeOverlay }
            if camera.poseEnabled && ai && !clean && poseTemplate?.partner == nil { ForEach(camera.posePoints.indices,id:\.self) { i in Circle().fill(mint).frame(width:6,height:6).position(x:origin.x+camera.posePoints[i].x*w,y:origin.y+camera.posePoints[i].y*h).allowsHitTesting(false) } }
            if camera.steadyShot && !ai { ShakeNotice(sensor:level,waiting:waitingSteady).allowsHitTesting(false) }
            if let focus, !camera.busy { focusOverlay(focus,size:geo.size) }
            if (camera.aeafLocked || camera.lockPending) && !camera.busy {
                VStack { Spacer(); Button { camera.unlockAEAF(); focus = nil } label: { Label(camera.lockPending ? "Фиксация…" : "AE / AF LOCK",systemImage:"lock.fill").font(.caption2.bold()).padding(8).background(.yellow,in:Capsule()).foregroundStyle(.black) } }.padding(.bottom,ai ? 52:10)
            }
            if countdown>0 { Text("\(countdown)").font(.system(size:64,weight:.thin,design:.rounded)).contentTransition(.numericText()).shadow(radius:8).allowsHitTesting(false) }
            if !camera.creativeProgress.isEmpty { Text(camera.creativeProgress).font(.headline.monospacedDigit()).padding(12).background(.black.opacity(0.8),in:Capsule()).allowsHitTesting(false) }
            if !camera.burstProgress.isEmpty { Text(camera.burstProgress).font(.title.monospacedDigit()).padding(12).background(.black.opacity(0.7),in:Capsule()).allowsHitTesting(false) }
            if !camera.ready || camera.switching { ProgressView().tint(mint).padding(12).background(.black.opacity(0.55),in:Circle()).allowsHitTesting(false) }
            Color.black.opacity(flashOpacity).allowsHitTesting(false)
        }.clipShape(RoundedRectangle(cornerRadius:20)).overlay { RoundedRectangle(cornerRadius:20).strokeBorder(.white.opacity(0.10),lineWidth:1).allowsHitTesting(false) }
    }.padding(.horizontal,8)
    }
    private var topBar: some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:3) {
                Text("VELORA").font(.system(size:19,weight:.light,design:.monospaced)).tracking(4)
                Text("CREATIVE / 2.0 RC").font(.system(size:8,weight:.semibold,design:.monospaced)).tracking(1.6).foregroundStyle(mint)
            }
            Spacer()
            Button {showCreative=true;tick()} label:{Image(systemName:"sparkles").foregroundStyle(mint)}.accessibilityLabel("Творческая студия")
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
                Button(clean ? "Показать инструменты":"Чистый экран") {withAnimation(.spring(response:0.3,dampingFraction:0.85)){clean.toggle();settings=false;showZoom=false}}
                Menu("Тема") {ForEach(["Mint","Gold","Ice"],id:\.self){t in Button(t){theme=t}}}
                Menu("Сетка") {ForEach(["Трети","Диагонали","Золотое сечение","Центр"],id:\.self){t in Button(t){gridType=t;grid=true}}}
                Button("Академия") {showAcademy=true}
                Button("О VELORA") {showInfo=true}
            } label:{ Image(systemName:"ellipsis.circle").font(.system(size:23,weight:.light)) }.accessibilityLabel("Настройки")
        }.font(.system(size:18,weight:.light)).padding(.horizontal,18).padding(.vertical,7)
    }
    private var gridOverlay: some View {
        GeometryReader { g in Path { p in
            if gridType == "Диагонали" { p.move(to:.zero);p.addLine(to:CGPoint(x:g.size.width,y:g.size.height));p.move(to:CGPoint(x:g.size.width,y:0));p.addLine(to:CGPoint(x:0,y:g.size.height)) }
            else {
                let divisions:[CGFloat] = gridType == "Золотое сечение" ? [0.382,0.618] : gridType == "Центр" ? [0.5] : [1.0/3.0,2.0/3.0]
                for i in divisions {let x=g.size.width*i,y=g.size.height*i;p.move(to:CGPoint(x:x,y:0));p.addLine(to:CGPoint(x:x,y:g.size.height));p.move(to:CGPoint(x:0,y:y));p.addLine(to:CGPoint(x:g.size.width,y:y))}
            }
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
                        if showCoach && !camera.guideReason.isEmpty { Text(camera.guideReason).font(.system(size:10)).foregroundStyle(.white.opacity(0.64)) }
                        if camera.brightWarning { Text("Пересвет • попробуй снизить EV").font(.system(size:10)).foregroundStyle(.yellow) }
                        else if camera.darkWarning { Text("Мало света • держи телефон ровно").font(.system(size:10)).foregroundStyle(.yellow) }
                        if showCoach && camera.lightAssistant && !camera.lightAdvice.isEmpty {Text(camera.lightAdvice).font(.system(size:10)).foregroundStyle(.white.opacity(0.75)).lineLimit(3)}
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
                    Button {showAlternatives=true} label:{Label(camera.alternatives.isEmpty ? "Кадры":"Кадры \(camera.alternatives.count)",systemImage:"square.grid.2x2").font(.caption2.bold()).padding(8).background(.black.opacity(0.74),in:Capsule())}.disabled(camera.alternatives.isEmpty).opacity(camera.alternatives.isEmpty ? 0.5:1).accessibilityLabel("Варианты композиции")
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
            if camera.fullZoom>camera.minZoom {
                ZoomDial(value:camera.activeDisplayZoom,minimum:camera.minZoom,maximum:camera.fullZoom,accent:mint,changed:{camera.setDisplayZoom($0,resetGuide:false)},ended:{camera.refreshGuideAfterManualZoom()})
                Slider(value:Binding(get:{min(camera.fullZoom,max(camera.minZoom,camera.activeDisplayZoom))},set:{camera.setDisplayZoom($0,resetGuide:false)}),in:camera.minZoom...camera.fullZoom,onEditingChanged:{active in if !active {camera.refreshGuideAfterManualZoom()}}).tint(mint)
            }
            if !camera.physicalNote.isEmpty { Text(camera.physicalNote).font(.system(size:10)).foregroundStyle(.secondary) }
            if camera.activeDisplayZoom >= 4.9 && !camera.front {
                HStack(spacing:10) {Text("Близко и нерезко?").font(.caption2).foregroundStyle(.secondary)
                    if let wide=camera.lenses.first(where:{$0.title=="1×"}) {Button("1×"){camera.select(wide);focus=nil;tick()}.font(.caption.bold()).foregroundStyle(mint)}
                    if camera.macroAvailable {Button("Макро"){if !camera.macro{camera.toggleMacro()};focus=nil;tick()}.font(.caption.bold()).foregroundStyle(mint)}
                }
            }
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
                Menu { ForEach(FilmLook.names,id:\.self){f in Button(f){camera.film=f;camera.setTools()}} } label:{ Label(camera.film=="Оригинал" ? "Film Simulation":camera.film,systemImage:"camera.filters").font(.caption.bold()).foregroundStyle(mint) }
                Spacer()
                if camera.film != "Оригинал" {Button {camera.filmPreview.toggle();camera.setTools();tick()} label:{Label(camera.filmPreview ? "LIVE":"LIVE OFF",systemImage:camera.filmPreview ? "eye":"eye.slash").font(.caption2.bold()).foregroundStyle(camera.filmPreview ? mint:.secondary)}.accessibilityLabel("Предпросмотр фильтра")}
                else {Text("Без обработки").font(.caption2).foregroundStyle(.secondary)}
            }.padding(.horizontal,4)
            if camera.poseEnabled {Text("POSE: наведи на человека в режиме AI. Точки — распознанные суставы, подсказка сверху.").font(.system(size:10)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)}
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
        camera.enableAI(ai);camera.enableHistogram(pro);if !ai {magic=false;camera.setSmile(false);if camera.directorRunning {camera.cancelDirector()};camera.setReference(nil);camera.directorSelection=nil;poseTemplate=nil;camera.setPoseTemplate(nil)};tick()
    }
    private var shutterBar:some View {
        ZStack {
            HStack {
                Menu {
                    if let lastShotData { Button("Последний кадр"){if let thumb=recentThumb {camera.capturedFilm=lastShotFilm;camera.imageIsRaw=lastShotRaw;camera.bestShotNote=lastShotNote;camera.actualPhotoSize=PhotoQuality.dimensions(lastShotData);camera.data=lastShotData;camera.image=thumb}} }
                    Button("Импорт из Фото"){showQuick=true}
                } label:{ Group {if let recentThumb {Image(uiImage:recentThumb).resizable().scaledToFill()} else {Image(systemName:"photo.on.rectangle").font(.system(size:21)).frame(maxWidth:.infinity,maxHeight:.infinity)}}.frame(width:45,height:45).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:13)).clipShape(RoundedRectangle(cornerRadius:13)) }.disabled(camera.busy)
                Spacer()
                VStack(spacing:6) {
                    Button {camera.flip();focus=nil;tick()} label:{Image(systemName:"arrow.triangle.2.circlepath.camera").font(.system(size:20,weight:.light)).frame(width:42,height:42).background(.white.opacity(0.08),in:Circle())}.disabled(camera.busy || camera.switching || countdown>0 || waitingSteady)
                }
            }.padding(.horizontal,27)
            VStack(spacing:4) {
                Button {if !camera.creativeProgress.isEmpty {camera.cancelCreative()} else {triggerCapture()}} label:{ ZStack {Circle().strokeBorder(.white.opacity(0.9),lineWidth:1.8).frame(width:73,height:73); if countdown>0 || waitingSteady || !camera.creativeProgress.isEmpty {RoundedRectangle(cornerRadius:7).fill(.white).frame(width:31,height:31)} else {Circle().fill(camera.busy ? .white.opacity(0.45):.white).frame(width:61,height:61)} } }.buttonStyle(ShutterStyle()).disabled(!camera.ready || (camera.busy && camera.creativeProgress.isEmpty) || camera.switching || camera.lockPending || camera.directorRunning)
                Text(camera.creativeMode != .photo ? camera.creativeMode.title.uppercased() : camera.rawMode ? (camera.proRawAvailable ? "PRO RAW":"RAW") : camera.bestShot ? "BEST ×3": "\(camera.megapixels) MP · \(camera.macro ? "MACRO":"PHOTO")").font(.system(size:8,weight:.medium,design:.monospaced)).tracking(1.2).foregroundStyle(.white.opacity(0.52))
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
    private func magicTick() {
        guard magic, ai, camera.creativeMode == .photo, scenePhase == .active, camera.ready, !camera.busy, !camera.switching, !camera.lockPending, !camera.directorRunning, camera.referenceImage == nil, camera.image == nil, !showCreative, !showPoses, !showAcademy, !showDirector, !showAlternatives, !showInfo, !showQuick, !showReferencePicker, countdown==0, !waitingSteady else {steadySince=nil;return}
        guard camera.balanced, !camera.searching, !camera.darkWarning, !camera.brightWarning, !level.shaky, (!magicSmile || camera.smileReady), Date().timeIntervalSince(magicArmedAt)>1 else {steadySince=nil;return}
        if steadySince==nil {steadySince=Date();return}
        if Date().timeIntervalSince(steadySince ?? Date())>0.8 {magic=false;steadySince=nil;camera.setSmile(false);camera.captureWhenFocused()}
    }
    private var creativeOverlay:some View {
        VStack { Spacer(); VStack(alignment:.leading,spacing:7) {
            if camera.directorRunning {
                Label("Сканирование ракурсов • \(camera.directorShots.count)/6",systemImage:"viewfinder").font(.caption.bold())
                Text("Плавно перемещай телефон. Сравниваем реальные кадры.").font(.caption2)
                HStack {ForEach(camera.directorShots) {shot in Image(uiImage:shot.image).resizable().scaledToFill().frame(width:33,height:43).clipped().clipShape(RoundedRectangle(cornerRadius:5))};Spacer();Button("Готово"){camera.completeDirector()}.font(.caption.bold()).disabled(camera.directorShots.isEmpty);Button{camera.cancelDirector()}label:{Image(systemName:"xmark.circle")}.accessibilityLabel("Отмена")}
            }
            if camera.referenceImage != nil {
                HStack {Label("REFERENCE",systemImage:"square.on.square").font(.caption.bold());Spacer();Button("Убрать"){camera.setReference(nil);camera.directorSelection=nil;camera.newTarget()}.font(.caption.bold())}
                if let distance=camera.referenceDistance {Text(String(format:"Дистанция сходства %.2f • меньше = ближе",distance)).font(.caption2.monospacedDigit())}
                Text(camera.referenceHint.isEmpty ? "Совмести края и объект с полупрозрачным кадром.":camera.referenceHint).font(.caption2)
                Slider(value:$referenceOpacity,in:0.08...0.65).tint(mint)
            }
            if let poseTemplate {HStack {Text(poseTemplate.title).font(.caption.bold());Spacer();Button("Убрать"){self.poseTemplate=nil;camera.setPoseTemplate(nil)}.font(.caption2)};Text(camera.poseMatchText.isEmpty ? poseTemplate.tip:camera.poseMatchText).font(.caption2)}
            if magic {HStack {Label(magicSmile ? "Ожидаю улыбку и удачный кадр":"Magic Shutter: ожидаю устойчивый кадр",systemImage:"sparkles").font(.caption2);Spacer();Button("Стоп"){magic=false;camera.setSmile(false)}.font(.caption2.bold())}}
        }.padding(10).foregroundStyle(.white).background(.black.opacity(0.79),in:RoundedRectangle(cornerRadius:14)).padding(10) }
    }
    private var creativeSheet:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("CREATIVE LAB").font(.system(size:11,weight:.semibold,design:.monospaced)).tracking(3).foregroundStyle(mint)
                    Text("Твой взгляд.\nТвои правила.").font(.system(size:32,weight:.light))
                    creativeRow("AI Director",detail:"Просканируй несколько ракурсов и выбери лучший из реальных кадров.",icon:"viewfinder") {showCreative=false;changeMode("AI");camera.setReference(nil);poseTemplate=nil;camera.setPoseTemplate(nil);magic=false;camera.setSmile(false);camera.beginDirector()}.disabled(!camera.aiAvailable || camera.busy)
                    if !camera.directorShots.isEmpty { Button("Последние ракурсы") {showCreative=false;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){showDirector=true}}.foregroundStyle(mint).font(.caption.bold()) }
                    creativeRow("Reference Shot",detail:"Загрузи фотографию и совмести её композицию с камерой.",icon:"square.on.square") {showCreative=false;changeMode("AI");DispatchQueue.main.asyncAfter(deadline:.now()+0.35){showReferencePicker=true}}
                    creativeRow("Библиотека поз",detail:"Готовые силуэты и советы фотографа.",icon:"figure.stand") {showCreative=false;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){showPoses=true}}
                    creativeRow("Magic Shutter",detail:"Одно фото, когда AI доволен кадром и телефон неподвижен.",icon:"wand.and.stars") {showCreative=false;changeMode("AI");camera.creativeMode = .photo;magicSmile=false;camera.setSmile(false);magic=true;magicArmedAt=Date();steadySince=nil}
                    creativeRow("Smile Shutter",detail:"Эксперимент: улыбка по контуру губ + устойчивый кадр.",icon:"face.smiling") {showCreative=false;changeMode("AI");camera.creativeMode = .photo;magicSmile=true;camera.setSmile(true);magic=true;magicArmedAt=Date();steadySince=nil}
                    Text("РЕЖИМЫ СЪЁМКИ").font(.caption.bold()).tracking(2).foregroundStyle(.secondary)
                    ForEach(CreativeMode.allCases) {mode in
                        Button {camera.creativeMode=mode;if mode.isStack {camera.rawMode=false;camera.bestShot=false;camera.flashOn=false;camera.setResolution(false)};if mode == .macroStack && !camera.macro && camera.macroAvailable {camera.toggleMacro();focus=nil};showCreative=false;tick()} label:{HStack(alignment:.top,spacing:12){Image(systemName:mode.icon).font(.title3).foregroundStyle(mint).frame(width:30);VStack(alignment:.leading,spacing:4){Text(mode.title).font(.headline);Text(mode.detail).font(.caption).foregroundStyle(.secondary)};Spacer();if camera.creativeMode==mode {Image(systemName:"checkmark.circle.fill").foregroundStyle(mint)}}.padding(13).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:14))}.buttonStyle(.plain).disabled(camera.busy || (mode.isStack && !camera.aiAvailable) || (mode == .macroStack && !camera.macroAvailable))
                    }
                    Toggle("Объяснения AI",isOn:$showCoach).tint(mint)
                    Toggle("Light Assistant",isOn:Binding(get:{camera.lightAssistant},set:{camera.setLightAssistant($0)})).tint(mint)
                    Toggle("Живой предпросмотр плёнки",isOn:Binding(get:{camera.filmPreview},set:{camera.filmPreview=$0;camera.setTools()})).tint(mint)
                    creativeRow("VELORA Academy",detail:"Практические советы для портрета, света, интерьера и движения.",icon:"book") {showCreative=false;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){showAcademy=true}}
                }.padding(20)
            }.navigationTitle("Инструменты").navigationBarTitleDisplayMode(.inline).toolbar {ToolbarItem(placement:.topBarTrailing){Button("Готово"){showCreative=false}.foregroundStyle(mint)}}
        }.preferredColorScheme(.dark)
    }
    private func creativeRow(_ title:String,detail:String,icon:String,action:@escaping ()->Void)->some View {
        Button(action:action){HStack(alignment:.center,spacing:13){Image(systemName:icon).font(.system(size:23,weight:.light)).foregroundStyle(mint).frame(width:40,height:48).background(mint.opacity(0.08),in:RoundedRectangle(cornerRadius:10));VStack(alignment:.leading,spacing:4){Text(title).font(.headline);Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)};Spacer();Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)}.padding(12).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:16))}.buttonStyle(ShutterStyle())
    }
    private var poseSheet:some View {
        NavigationStack {ScrollView {LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12){ForEach(PoseTemplate.library){template in Button {poseTemplate=template;showPoses=false;changeMode("AI");camera.setPoseTemplate(template);tick()} label:{VStack(alignment:.leading,spacing:6){PoseDrawing(template:template,color:mint).frame(height:142).frame(maxWidth:.infinity).background(.white.opacity(0.035),in:RoundedRectangle(cornerRadius:12));Text(template.title).font(.headline);Text(template.tip).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)}.padding(8).background(.white.opacity(0.04),in:RoundedRectangle(cornerRadius:15))}.buttonStyle(.plain)}}.padding(16)}.navigationTitle("Позы").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.topBarTrailing){Button("Закрыть"){showPoses=false}}}}.preferredColorScheme(.dark)
    }
    private var directorSheet:some View {
        NavigationStack {ScrollView {VStack(alignment:.leading,spacing:12){Text("Ракурсы, которые ты действительно снял. Выбор включает прозрачный референс для повторения кадра, а не обещание точной 3D-навигации.").font(.caption).foregroundStyle(.secondary);LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12){ForEach(camera.directorShots.indices,id:\.self){index in let shot=camera.directorShots[index]; Button {camera.useDirectorShot(shot);showDirector=false;tick()} label:{VStack(alignment:.leading){Image(uiImage:shot.image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:12));Text(index==0 ? "Рекомендация":"Ракурс \(index+1)").font(.caption.bold()).foregroundStyle(index==0 ? mint:.white);Text(shot.model ? "Оценка Vision + свет":"Свет и детали").font(.caption2).foregroundStyle(.secondary)}.padding(8).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:15))}.buttonStyle(.plain)}}}.padding(18)}.navigationTitle("AI Director").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.topBarTrailing){Button("Закрыть"){showDirector=false}}}}.preferredColorScheme(.dark)
    }
    private var infoSheet:some View {
        ScrollView {VStack(alignment:.leading,spacing:15){Text("VELORA 2.0 RC").font(.title2.weight(.light)).tracking(3);Text("Локальная камера и студия").foregroundStyle(mint);Text("Creative Lab (✦): Director, Reference, позы, Magic Shutter и творческие режимы. Long Exposure, Motion Blur, Night Blend и Macro Stack используют кадры видеопотока, до 1920 пикселей по длинной стороне, а не полноразмерные фотографии. AI оценивает только видимую сцену. В iOS 18+ Vision сравнивает эстетику нескольких кадрирований; при отсутствии модели используются правила композиции. Нажми ↻, если хочешь новый ракурс. 5× — автоматический выбор камеры, когда телеобъектив не может сфокусироваться. RAW и максимальные мегапиксели зависят от активного формата. Film Simulation: авторские цветовые профили, не точные копии плёнок. LIVE можно выключить, сохранив профиль для редактора. Исходный файл не изменяется. POSE: 13 шаблонов, локальная проверка суставов для одиночных поз. Парные шаблоны — визуальные направляющие. Смайл — экспериментальная геометрическая эвристика. Director не знает пространство за пределами кадров и не гарантирует возврат в 3D-точку.").font(.subheadline).foregroundStyle(.secondary);Text("Версия для тестирования • без серверов и подписок").font(.caption).foregroundStyle(.secondary)}.padding(25)}.preferredColorScheme(.dark)
    }
    private func tick(){UISelectionFeedbackGenerator().selectionChanged()}
    private func cancelTimer() { timerTask?.cancel(); timerTask = nil; countdown = 0; waitingSteady=false }
    private func triggerCapture() {
        if countdown > 0 || waitingSteady { cancelTimer(); return }
        magic=false;camera.setSmile(false)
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
private struct EditRecipe: Equatable, Codable {
    var redSat=0.0
    var greenSat=0.0
    var blueSat=0.0
    var redHue=0.0
    var greenHue=0.0
    var blueHue=0.0
    var redLight=0.0
    var greenLight=0.0
    var blueLight=0.0
    var blackPoint=0.0
    var midpoint=0.5
    var whitePoint=1.0
    var redCurve=0.0
    var greenCurve=0.0
    var blueCurve=0.0
    var denoise=0.0
    var relight=0.0
    var sky=0.0
    var skin=0.0
    var perspective=0.0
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
        redSat == 0 && greenSat == 0 && blueSat == 0 && redHue == 0 && greenHue == 0 && blueHue == 0 && redLight == 0 && greenLight == 0 && blueLight == 0 && blackPoint == 0 && midpoint == 0.5 && whitePoint == 1 && redCurve == 0 && greenCurve == 0 && blueCurve == 0 && denoise == 0 && relight == 0 && sky == 0 && skin == 0 && perspective == 0 && filter == "Оригинал" && brightness == 0 && contrast == 1 && saturation == 1 && warmth == 0 && sharpness == 0 && vignette == 0 && rotation == 0 && crop == "Исходный" && !auto && exposure == 0 && shadows == 0 && highlights == 1 && grain == 0 && !backgroundBlur && !smartCrop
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
        if r.relight != 0 || r.skin > 0,let mask=personMask(data:data,source:img) {
            let e=img.extent
            let scaled=mask.transformed(by:CGAffineTransform(scaleX:e.width/mask.extent.width,y:e.height/mask.extent.height)).transformed(by:CGAffineTransform(translationX:e.minX,y:e.minY))
            var subject=img.applyingFilter("CIExposureAdjust",parameters:[kCIInputEVKey:r.relight])
            if r.skin>0 {subject=subject.applyingFilter("CINoiseReduction",parameters:["inputNoiseLevel":0.02+r.skin*0.06,"inputSharpness":0.4])}
            img=subject.applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:img,kCIInputMaskImageKey:scaled.cropped(to:e)]).cropped(to:e)
        }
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
        img = StudioColor.apply(img,recipe:r)
        if r.denoise>0 {img=img.applyingFilter("CINoiseReduction",parameters:["inputNoiseLevel":0.02+r.denoise*0.07,"inputSharpness":0.4])}
        if r.perspective != 0 {
            let e=img.extent, d=CGFloat(r.perspective)*e.width*0.14
            let corrected=img.applyingFilter("CIPerspectiveTransformWithExtent",parameters:["inputExtent":CIVector(cgRect:e),"inputTopLeft":CIVector(x:e.minX+d,y:e.maxY),"inputTopRight":CIVector(x:e.maxX-d,y:e.maxY),"inputBottomLeft":CIVector(x:e.minX-d,y:e.minY),"inputBottomRight":CIVector(x:e.maxX+d,y:e.minY)])
            let inset=abs(d);img=corrected.cropped(to:e.insetBy(dx:inset,dy:0))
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
        if let ratio:CGFloat = ["1:1":1,"4:5":0.8,"3:4":0.75,"16:9":16.0/9.0,"2.39:1":2.39][r.crop] {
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
    var initialCinema:Bool = false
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
    @State private var colorBand = "R"
    @AppStorage("velora.studio.preset") private var savedPreset = Data()
    @State private var presetNotice = ""
    @State private var batchItems:[PhotosPickerItem]=[]
    @State private var batchNotice=""
    @State private var aesthetic:Double?
    @State private var filterThumbnails:[String:UIImage]=[:]
    @State private var pending:DispatchWorkItem?
    @State private var revision = UUID()
    private let mint = Color(red:0.40,green:0.88,blue:0.72)
    private let filters = FilmLook.names + ["Кино","Плёнка","Винтаж","Моно","Мягкий","Контраст"]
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
                    HStack(spacing:6) { ForEach(["Фильтры","Свет","Цвет","HSL","Кривые","Детали","Кадр","AI Studio","Пресеты"],id:\.self) { t in Button { tool = t } label: { Text(t).font(.caption.bold()).padding(.horizontal,13).padding(.vertical,10).background(tool == t ? mint : .white.opacity(0.08),in:Capsule()).foregroundStyle(tool == t ? .black : .white) } } }.padding(.horizontal,12)
                }
                editorControls
                HStack { Text(isRaw ? "RAW: оригинал DNG, правки JPEG":"Оригинал не изменяется").font(.system(size:10)).foregroundStyle(.secondary); Spacer(); if let aesthetic {Text(String(format:"Vision %+.2f",aesthetic)).font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(mint)} }.padding(.horizontal,16).padding(.bottom,6)
            }.foregroundStyle(.white)
        }.onAppear {
            if initialCinema {recipe.crop="2.39:1"}
            if initialFilm != "Оригинал" {recipe.filter=initialFilm;recipe.strength=1; if ["Soft 400","Gold 200","Mono 400","Cool 800"].contains(initialFilm) {recipe.grain=initialFilm == "Cool 800" ? 0.20:0.12} }
            schedulePreview(initial:true)
            let bytes=data,names=filters
            EditEngine.shared.queue.async {let images=EditEngine.shared.thumbnails(bytes,names:names);DispatchQueue.main.async{filterThumbnails=images}}
            if #available(iOS 18.0,*),let cg=original.cgImage {Task {if let score=try? await CalculateImageAestheticsScoresRequest().perform(on:cg){aesthetic=Double(score.overallScore)}}}
        }
        .onChange(of:recipe) { _ in schedulePreview() }
        .onChange(of:batchItems) { items in if !items.isEmpty {batchExport(items)} }
        .onDisappear { pending?.cancel(); EditEngine.shared.clear() }
        .alert("Не удалось обработать снимок",isPresented:$showError) { Button("OK",role:.cancel) {} }
    }
    @ViewBuilder private var editorControls: some View {
                Group {
                    switch tool {
                    case "Свет": ScrollView { VStack(spacing:6) { editSlider("Экспозиция",value:$recipe.exposure,range:-2...2); editSlider("Яркость",value:$recipe.brightness,range:-0.3...0.3); editSlider("Контраст",value:$recipe.contrast,range:0.5...1.6);editSlider("Тени",value:$recipe.shadows,range:0...1);editSlider("Света",value:$recipe.highlights,range:0...1) } }
                    case "Цвет": VStack(spacing:6) { editSlider("Насыщенность",value:$recipe.saturation,range:0...2); editSlider("Теплота",value:$recipe.warmth,range:-1...1) }
                    case "HSL": VStack(spacing:3) {
                        Picker("Цвет",selection:$colorBand){ForEach(["R","G","B"],id:\.self){Text($0 == "R" ? "Красные" : $0 == "G" ? "Зелёные":"Синие").tag($0)}}.pickerStyle(.segmented)
                        ScrollView {VStack(spacing:5){
                            editSlider("Оттенок",value:colorBand=="R" ? $recipe.redHue:colorBand=="G" ? $recipe.greenHue:$recipe.blueHue,range:-0.16...0.16)
                            editSlider("Насыщенность",value:colorBand=="R" ? $recipe.redSat:colorBand=="G" ? $recipe.greenSat:$recipe.blueSat,range:-1...1)
                            editSlider("Яркость",value:colorBand=="R" ? $recipe.redLight:colorBand=="G" ? $recipe.greenLight:$recipe.blueLight,range:-0.35...0.35)
                        }}
                    }
                    case "Кривые": ScrollView {VStack(spacing:5){
                        editSlider("Чёрная точка",value:$recipe.blackPoint,range:0...0.22);editSlider("Средние тона",value:$recipe.midpoint,range:0.25...0.75);editSlider("Белая точка",value:$recipe.whitePoint,range:0.78...1)
                        editSlider("R • полутона",value:$recipe.redCurve,range:-0.25...0.25);editSlider("G • полутона",value:$recipe.greenCurve,range:-0.25...0.25);editSlider("B • полутона",value:$recipe.blueCurve,range:-0.25...0.25)
                    }}
                    case "Пресеты": VStack(alignment:.leading,spacing:10){HStack{Button("Сохранить пресет"){if let bytes=try? JSONEncoder().encode(recipe){savedPreset=bytes;presetNotice="Пресет сохранён"}};Spacer();Button("Применить"){if let p=try? JSONDecoder().decode(EditRecipe.self,from:savedPreset){recipe=p;presetNotice="Пресет применён"}}.disabled(savedPreset.isEmpty)}.font(.caption.bold()).foregroundStyle(mint);Text(presetNotice.isEmpty ? "Один собственный пресет хранится на устройстве.":presetNotice).font(.caption).foregroundStyle(.secondary)
                        PhotosPicker(selection:$batchItems,maxSelectionCount:10,matching:.images){Label("Применить правки к другим фото",systemImage:"square.stack").font(.caption.bold())}.disabled(exporting)
                        Text(batchNotice).font(.caption2).foregroundStyle(.secondary)
                    }
                    case "Детали": ScrollView { VStack(spacing:6) { editSlider("Резкость",value:$recipe.sharpness,range:0...1); editSlider("Виньетка",value:$recipe.vignette,range:0...2);editSlider("Зерно",value:$recipe.grain,range:0...0.7);editSlider("Шумоподавление",value:$recipe.denoise,range:0...1) } }
                    case "AI Studio": ScrollView {VStack(alignment:.leading,spacing:8) { Toggle("Умное кадрирование",isOn:$recipe.smartCrop);Toggle("Размытие фона человека",isOn:$recipe.backgroundBlur);Toggle("Автоулучшение света",isOn:$recipe.auto);editSlider("Свет на человеке",value:$recipe.relight,range:-1...1);editSlider("Мягкость человека",value:$recipe.skin,range:0...1);editSlider("Синие тона / небо",value:$recipe.sky,range:-0.3...0.3);Text("Свет и мягкость используют маску человека, не только кожи. Небо — коррекция синих цветов, не сегментация.").font(.caption2).foregroundStyle(.secondary)} }.font(.caption).tint(mint)
                    case "Кадр": ScrollView { VStack(spacing:10) {
                        ScrollView(.horizontal,showsIndicators:false) { HStack { ForEach(["Исходный","1:1","4:5","3:4","16:9","2.39:1"],id:\.self) { ratio in Button { recipe.crop = ratio } label: { Text(ratio).font(.caption.bold()).padding(9).background(recipe.crop == ratio ? mint.opacity(0.25) : .white.opacity(0.08),in:RoundedRectangle(cornerRadius:8)) } } } }
                        editSlider("Перспектива",value:$recipe.perspective,range:-1...1)
                        Button { recipe.rotation = (recipe.rotation+1)%4 } label: { Label("Повернуть на 90°",systemImage:"rotate.right").font(.caption.bold()).padding(7) }
                    } }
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
    private func batchExport(_ items:[PhotosPickerItem]) {
        guard !exporting else{return};exporting=true;let snapshot=recipe
        Task { @MainActor in
            let status=await PHPhotoLibrary.requestAuthorization(for:.addOnly)
            guard status == .authorized || status == .limited else {batchNotice="Нет доступа к сохранению";exporting=false;batchItems=[];return}
            var saved=0
            for (i,item) in items.enumerated() {
                batchNotice="Обработка \(i+1)/\(items.count)"
                guard let bytes=try? await item.loadTransferable(type:Data.self) else{continue}
                let rendered:Data?=await withCheckedContinuation { continuation in
                    EditEngine.shared.queue.async {continuation.resume(returning:autoreleasepool{EditEngine.shared.render(bytes,recipe:snapshot,full:true)?.jpegData(compressionQuality:0.94)})}
                }
                guard let rendered else{continue}
                do {try await PHPhotoLibrary.shared().performChanges {PHAssetCreationRequest.forAsset().addResource(with:.photo,data:rendered,options:nil)};saved+=1}catch{continue}
            }
            batchNotice="Сохранено \(saved) из \(items.count). Оригиналы не изменены.";batchItems=[];exporting=false
        }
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
            if symmetric {
                score += 0.26*m.symmetry
                score -= max(0,m.border-m.texture)*0.25
                if scene=="Интерьер" {score -= (1-Double(r.width))*0.08}
                reason="Геометрия, симметрия и чистые края"
            }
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
                    if subject.width/r.width>0.88 || subject.height/r.height>0.91 {score-=0.13}
                    if portrait { let headY=heads.first.map{Double(($0.midY-r.minY)/r.height)} ?? y; score += 0.10*(1-min(1,abs(headY-0.34)*2.5)); reason="Свободное пространство вокруг лица и тела" }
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
        if bestScore-baseScore<0.13 { best=baseline; modelScore=baseModel }
        return CompositionResult(rect:best.rect,modelScore:modelScore,count:candidates.count,reason:best.rect.width>0.99 ? "Нет убедительно лучшего кадрирования":best.reason,previews:previews.sorted{$0.score>$1.score})
    }
}

private enum FilmLook {
    static let names=["Оригинал","Editorial","Cinematic","Analog","Natural","Noir","Soft 400","Chrome 100","Gold 200","Mono 400","Cool 800","Amber 160","Silver 320","Forest 50","Night 500"]
    private static func curve(_ img:CIImage,_ a:Double,_ b:Double,_ c:Double,_ d:Double,_ e:Double)->CIImage {
        img.applyingFilter("CIToneCurve",parameters:["inputPoint0":CIVector(x:0,y:CGFloat(a)),"inputPoint1":CIVector(x:0.25,y:CGFloat(b)),"inputPoint2":CIVector(x:0.5,y:CGFloat(c)),"inputPoint3":CIVector(x:0.75,y:CGFloat(d)),"inputPoint4":CIVector(x:1,y:CGFloat(e))])
    }
    private static func color(_ img:CIImage,sat:Double,temp:Double)->CIImage {
        img.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:sat]).applyingFilter("CITemperatureAndTint",parameters:["inputNeutral":CIVector(x:6500,y:0),"inputTargetNeutral":CIVector(x:CGFloat(temp),y:0)])
    }
    static func apply(_ img:CIImage,name:String)->CIImage {
        switch name {
        case "Editorial": return img.applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:1.10,kCIInputSaturationKey:0.82,kCIInputBrightnessKey:0.015])
        case "Cinematic": return img.applyingFilter("CIPhotoEffectProcess").applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:0.84,kCIInputContrastKey:1.08])
        case "Analog": return img.applyingFilter("CIPhotoEffectTransfer")
        case "Natural": return img.applyingFilter("CIColorControls",parameters:[kCIInputContrastKey:1.04,kCIInputSaturationKey:1.05])
        case "Noir": return img.applyingFilter("CIPhotoEffectNoir")
        // Original, approximate film-inspired looks; not measured emulations of commercial stocks.
        case "Soft 400": return color(curve(img,0.035,0.27,0.54,0.79,0.965),sat:0.83,temp:6100)
        case "Chrome 100": return color(curve(img,0.005,0.18,0.50,0.82,0.99),sat:1.16,temp:6650)
        case "Gold 200": return color(curve(img,0.025,0.23,0.52,0.81,0.97),sat:1.08,temp:5600)
        case "Mono 400": return curve(img.applyingFilter("CIPhotoEffectMono"),0.025,0.19,0.50,0.83,0.98)
        case "Cool 800": return color(curve(img,0.045,0.23,0.51,0.77,0.965),sat:0.78,temp:7900)
        case "Amber 160": return color(curve(img,0.04,0.27,0.56,0.80,0.96),sat:0.88,temp:5400)
        case "Silver 320": return curve(img.applyingFilter("CIPhotoEffectTonal"),0.02,0.22,0.54,0.81,0.98)
        case "Forest 50": return color(curve(img,0.015,0.20,0.48,0.78,0.985),sat:1.12,temp:7000)
        case "Night 500": return color(curve(img,0.055,0.21,0.48,0.78,0.97),sat:0.78,temp:8200)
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

// MARK: - VELORA Creative Lab
private enum CreativeVision {
    static func feature(_ cg:CGImage)->VNFeaturePrintObservation? {
        let request=VNGenerateImageFeaturePrintRequest()
        guard (try? VNImageRequestHandler(cgImage:cg,options:[:]).perform([request])) != nil else{return nil}
        return request.results?.first
    }
    static func distance(_ a:VNFeaturePrintObservation,_ b:VNFeaturePrintObservation)->Float? {
        var value:Float=0
        do {try a.computeDistance(&value,to:b);return value.isFinite ? value:nil} catch{return nil}
    }
    // A geometric heuristic, not an emotion-recognition model.
    static func smile(_ cg:CGImage)->Bool {
        let request=VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage:cg,options:[:]).perform([request])) != nil,
              let face=request.results?.max(by:{$0.boundingBox.width<$1.boundingBox.width}),
              let lips=face.landmarks?.outerLips?.normalizedPoints,lips.count>6 else{return false}
        let minX=lips.map(\.x).min() ?? 0,maxX=lips.map(\.x).max() ?? 0
        let width=maxX-minX
        guard width>0.25 else{return false}
        let edges=lips.filter{$0.x<minX+width*0.18 || $0.x>maxX-width*0.18}
        let middle=lips.filter{abs($0.x-(minX+maxX)/2)<width*0.22}
        guard !edges.isEmpty,!middle.isEmpty else{return false}
        let edgeY=edges.map(\.y).reduce(0,+)/CGFloat(edges.count)
        let centerY=middle.map(\.y).reduce(0,+)/CGFloat(middle.count)
        return edgeY-centerY>0.012 && width>0.35
    }
}
struct DirectorShot: Identifiable {
    let id=UUID()
    let image:UIImage
    var score:Double
    let feature:VNFeaturePrintObservation?
    var model=false
}

enum CreativeMode: String,CaseIterable,Identifiable {
    case photo,cinema,long,motion,night,macroStack
    var id:String {rawValue}
    var isStack:Bool {self == .long || self == .motion || self == .night || self == .macroStack}
    var title:String {switch self {case .photo:return "Фото";case .cinema:return "Cinema Shot";case .long:return "Long Exposure";case .motion:return "Motion Blur";case .night:return "Night Blend";case .macroStack:return "Macro Stack"}}
    var icon:String {switch self {case .photo:return "camera";case .cinema:return "film";case .long:return "light.beacon.max";case .motion:return "water.waves";case .night:return "moon.stars";case .macroStack:return "leaf"}}
    var detail:String {switch self {
    case .photo:return "Обычная фотосъёмка с максимальным доступным качеством."
    case .cinema:return "Направляющие 2.39:1. Редактор обрежет снимок, оригинал сохранится."
    case .long:return "12 кадров видеопотока за ~3 секунды, максимум света. Штатив: световые следы, неподвижный фон. Не настоящая выдержка 3 с."
    case .motion:return "12 кадров за ~2 секунды, усреднение для плавной воды или движения. Штатив обязателен."
    case .night:return "8 кадров с усреднением шума. Нужен штатив и статичная сцена, без автоматического выравнивания."
    case .macroStack:return "5 положений фокуса и объединение локально резких областей. Сначала включи Макро, сфокусируйся и закрепи телефон. Экспериментальный режим."
    }}
    var count:Int {self == .macroStack ? 5 : self == .night ? 8 : 12}
    var interval:Double {self == .long ? 0.25 : self == .night ? 0.32 : 0.18}
}

// Bounded memory temporal blending. No raw/video is stored; only running composite.
private final class CreativeAccumulator {
    let mode:CreativeMode,token:UUID
    let goal:Int
    let flip:Bool
    private let context=CIContext(options:[.cacheIntermediates:false])
    private var composite:CGImage?
    private var stackImages:[CGImage]=[]
    var focusReady=true
    private var last:Double=0
    private(set) var count=0
    init(mode:CreativeMode,token:UUID,flip:Bool){self.mode=mode;self.token=token;self.goal=mode.count;self.flip=flip}
    func offer(_ buffer:CVPixelBuffer,now:Double)->Bool {
        guard now-last>=mode.interval,focusReady else{return false}
        last=now
        return autoreleasepool {
            let source=CIImage(cvPixelBuffer:buffer)
            let scale=min(1,CGFloat(1920)/max(source.extent.width,source.extent.height))
            var frame=source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            let extent=frame.extent.integral
            frame=frame.cropped(to:extent)
            if mode == .macroStack {
                guard let cg=context.createCGImage(frame,from:extent) else{return false};stackImages.append(cg);count+=1;return true
            }
            if let previous=composite {
                guard previous.width==Int(extent.width),previous.height==Int(extent.height) else{return false}
                let prior=CIImage(cgImage:previous)
                if mode == .long {
                    frame=frame.applyingFilter("CIMaximumCompositing",parameters:[kCIInputBackgroundImageKey:prior]).cropped(to:extent)
                } else {
                    frame=prior.applyingFilter("CIDissolveTransition",parameters:[kCIInputTargetImageKey:frame,kCIInputTimeKey:1.0/Double(count+1)]).cropped(to:extent)
                }
            }
            guard let cg=context.createCGImage(frame,from:extent) else{return false}
            composite=cg;count+=1;return true
        }
    }
    func result()->(UIImage,Data)? {
        guard count>=3,let cg=(mode == .macroStack ? FocusFusion.merge(stackImages,context:context):composite) else{return nil}
        let image=flip ? UIImage(cgImage:cg,scale:1,orientation:.upMirrored):UIImage(cgImage:cg)
        guard let bytes=image.jpegData(compressionQuality:0.96) else{return nil}
        return (image,bytes)
    }
}
private struct CinemaGuide:View {
    var body:some View {
        GeometryReader {g in
            let band=max(0,(g.size.height-g.size.width/2.39)/2)
            VStack(spacing:0){Color.black.opacity(0.48).frame(height:band);Spacer(minLength:0);Color.black.opacity(0.48).frame(height:band)}
        }
    }
}

// Coordinates are normalized display-space. Each template has a 15-point skeleton.
struct PoseTemplate: Identifiable {
    let title:String,tip:String
    let points:[CGPoint]
    var partner:[CGPoint]? = nil
    var id:String {title}
    static func make(_ title:String,_ tip:String,_ coords:[[Double]])->PoseTemplate {
        PoseTemplate(title:title,tip:tip,points:coords.map{CGPoint(x:$0[0],y:$0[1])})
    }
    static let library:[PoseTemplate] = [
        make("Editorial • стоя","Вес на задней ноге, передняя расслаблена. Плечи слегка разверни.",[[0.50,0.14],[0.50,0.22],[0.39,0.26],[0.61,0.25],[0.35,0.39],[0.66,0.39],[0.41,0.50],[0.59,0.49],[0.51,0.51],[0.43,0.52],[0.60,0.51],[0.43,0.70],[0.65,0.70],[0.40,0.89],[0.69,0.88]]),
        make("Руки в карманах","Не прижимай локти к телу. Слегка отведи подбородок вперёд.",[[0.51,0.14],[0.50,0.23],[0.38,0.27],[0.62,0.27],[0.33,0.41],[0.67,0.42],[0.44,0.52],[0.56,0.52],[0.50,0.53],[0.42,0.54],[0.58,0.54],[0.42,0.71],[0.58,0.71],[0.38,0.90],[0.64,0.90]]),
        make("Шаг вперёд","Иди медленно, руки свободны. Снимай серией на 1× или 2×.",[[0.49,0.13],[0.49,0.22],[0.38,0.26],[0.60,0.28],[0.32,0.40],[0.66,0.38],[0.29,0.52],[0.59,0.49],[0.50,0.52],[0.42,0.52],[0.59,0.53],[0.38,0.70],[0.62,0.71],[0.29,0.89],[0.64,0.85]]),
        make("Сидя • кафе","Сядь на край стула, выпрями спину, одну ногу слегка выдвини.",[[0.49,0.18],[0.49,0.27],[0.37,0.32],[0.61,0.30],[0.30,0.45],[0.65,0.44],[0.43,0.56],[0.62,0.56],[0.49,0.58],[0.41,0.60],[0.57,0.60],[0.29,0.72],[0.69,0.73],[0.36,0.90],[0.76,0.89]]),
        make("Рука у лица","Кисть расслабь, не закрывай глаза. Свет сбоку от окна.",[[0.49,0.17],[0.49,0.26],[0.38,0.30],[0.61,0.31],[0.28,0.42],[0.68,0.44],[0.42,0.23],[0.58,0.56],[0.49,0.57],[0.42,0.58],[0.58,0.58],[0.43,0.72],[0.62,0.73],[0.40,0.90],[0.65,0.90]]),
        make("Открытая поза","Разверни корпус, оставь свободное пространство вокруг рук.",[[0.51,0.13],[0.50,0.22],[0.39,0.27],[0.61,0.26],[0.29,0.38],[0.72,0.36],[0.20,0.43],[0.79,0.43],[0.50,0.52],[0.42,0.53],[0.58,0.53],[0.41,0.73],[0.60,0.71],[0.36,0.90],[0.66,0.89]]),
        make("У стены","Опора на одну ногу, вторая согнута. Не прижимай плечи к ушам.",[[0.54,0.14],[0.53,0.22],[0.42,0.26],[0.65,0.26],[0.37,0.40],[0.72,0.41],[0.43,0.53],[0.62,0.51],[0.54,0.53],[0.46,0.54],[0.63,0.53],[0.46,0.72],[0.68,0.67],[0.46,0.91],[0.56,0.81]]),
        make("Портрет по пояс","Камера чуть выше глаз; руки не обрезай по кистям.",[[0.50,0.14],[0.50,0.30],[0.28,0.38],[0.72,0.38],[0.22,0.61],[0.79,0.61],[0.39,0.77],[0.61,0.77],[0.50,0.85],[0.35,0.88],[0.65,0.88],[0.35,1.10],[0.65,1.10],[0.35,1.35],[0.65,1.35]]),
        make("Лёгкий поворот","Смести бедро, поверни плечи на разные углы. Снимай с уровня груди.",[[0.49,0.14],[0.48,0.24],[0.40,0.27],[0.63,0.29],[0.36,0.43],[0.65,0.43],[0.33,0.55],[0.57,0.54],[0.54,0.53],[0.46,0.54],[0.61,0.55],[0.43,0.70],[0.64,0.71],[0.42,0.91],[0.60,0.90]]),
        make("Плечо к камере","Разверни плечи на 45°, взгляд чуть мимо объектива. Не поднимай плечо к уху.",[[0.53,0.15],[0.50,0.24],[0.44,0.27],[0.60,0.29],[0.39,0.41],[0.65,0.41],[0.47,0.49],[0.55,0.50],[0.51,0.52],[0.46,0.53],[0.59,0.53],[0.45,0.73],[0.61,0.71],[0.42,0.90],[0.62,0.90]]),
        make("Руки скрещены","Локти расслабь; кисти не прячь полностью. Не снимай снизу близко.",[[0.50,0.14],[0.50,0.23],[0.38,0.27],[0.62,0.27],[0.33,0.43],[0.67,0.43],[0.57,0.36],[0.43,0.36],[0.50,0.52],[0.42,0.53],[0.59,0.53],[0.42,0.73],[0.60,0.73],[0.39,0.90],[0.63,0.90]]),
        pair("Вдвоём • прогулка","Идите рядом, не смотрите оба в камеру. Оставь пространство впереди.",walking:true),
        pair("Вдвоём • плечом к плечу","Один слегка повернут к другому, головы на разной высоте. Лёгкое касание плеч.",walking:false)
    ]
    static func pair(_ title:String,_ tip:String,walking:Bool)->PoseTemplate {
        let base:[[Double]]=[[0.5,0.14],[0.5,0.23],[0.38,0.27],[0.62,0.27],[0.33,0.40],[0.67,0.40],[0.41,0.52],[0.59,0.52],[0.5,0.53],[0.42,0.54],[0.58,0.54],[0.42,0.71],[0.58,0.71],[0.39,0.90],[0.63,0.90]]
        var left=base.map{CGPoint(x:$0[0]*0.63+0.02,y:$0[1])}
        var right=base.map{CGPoint(x:$0[0]*0.63+0.35,y:$0[1]*0.91+0.08)}
        if walking {left[13].x-=0.05;right[14].x+=0.05;left[7]=CGPoint(x:0.49,y:0.49);right[6]=CGPoint(x:0.49,y:0.49)}
        else {left[0].x+=0.04;right[0].x-=0.04}
        return PoseTemplate(title:title,tip:tip,points:left,partner:right)
    }
    func feedback(_ observation:VNHumanBodyPoseObservation?)->String {
        if partner != nil {return "Парный шаблон: совмести двух людей с силуэтами. "+tip}
        guard let observation,let joints=try? observation.recognizedPoints(.all) else{return "Помести человека в силуэт. "+tip}
        let names:[VNHumanBodyPoseObservation.JointName]=[.nose,.neck,.leftShoulder,.rightShoulder,.leftElbow,.rightElbow,.leftWrist,.rightWrist,.root,.leftHip,.rightHip,.leftKnee,.rightKnee,.leftAnkle,.rightAnkle]
        // Pose labels may be mirrored relative to photographer. Test both correspondences.
        let mirror=[0,1,3,2,5,4,7,6,8,10,9,12,11,14,13]
        func measure(_ flipped:Bool)->(Double,Int,Int) {
            var sum=0.0,n=0,worst=0,worstD=0.0
            for i in names.indices where points[i].y<=1 {
                guard let j=joints[names[flipped ? mirror[i]:i]],j.confidence>0.45 else{continue}
                let d=hypot(Double(j.location.x-points[i].x),Double(1-j.location.y-points[i].y));sum+=d;n+=1
                if d>worstD {worstD=d;worst=i}
            }
            return (sum/Double(max(1,n)),n,worst)
        }
        let a=measure(false),b=measure(true),best=a.0<=b.0 ? a:b
        guard best.1>=6 else{return "Покажи больше тела, чтобы увидеть суставы."}
        if best.0<0.085 {return "Поза близка к шаблону. Расслабь выражение лица."}
        let part=best.2<2 ? "голову" : best.2<4 ? "плечи" : best.2<8 ? "руки" : best.2<11 ? "корпус" : "ноги"
        return "Совмести \(part) с силуэтом. "+tip
    }
}
private struct PoseDrawing: View {
    let template:PoseTemplate,color:Color
    private let edges=[(0,1),(1,2),(1,3),(2,4),(4,6),(3,5),(5,7),(1,8),(8,9),(8,10),(9,11),(11,13),(10,12),(12,14),(2,3),(9,10)]
    var body:some View {
        GeometryReader {g in
            let w=g.size.width,h=g.size.height
            ZStack {
                Path {path in for (a,b) in edges {let p=template.points[a],q=template.points[b];path.move(to:CGPoint(x:p.x*w,y:p.y*h));path.addLine(to:CGPoint(x:q.x*w,y:q.y*h))}}.stroke(color,style:StrokeStyle(lineWidth:2.1,lineCap:.round,lineJoin:.round))
                ForEach(template.points.indices,id:\.self){i in let p=template.points[i];Circle().fill(color).frame(width:5,height:5).position(x:p.x*w,y:p.y*h)}
                Ellipse().stroke(color,lineWidth:1.8).frame(width:w*(template.partner == nil ? 0.15:0.10),height:h*0.13).position(x:template.points[0].x*w,y:template.points[0].y*h)
                if let partner=template.partner {
                    Path {path in for (a,b) in edges {let p=partner[a],q=partner[b];path.move(to:CGPoint(x:p.x*w,y:p.y*h));path.addLine(to:CGPoint(x:q.x*w,y:q.y*h))}}.stroke(color,style:StrokeStyle(lineWidth:2.1,lineCap:.round,lineJoin:.round))
                    Ellipse().stroke(color,lineWidth:1.8).frame(width:w*0.10,height:h*0.12).position(x:partner[0].x*w,y:partner[0].y*h)
                }
            }.clipped()
        }
    }
}
private struct AcademyView:View {
    let accent:Color
    private let lessons:[(String,String,String)] = [
        ("Портрет","person.crop.rectangle","1× или 2×, камера на уровне глаз. Отойди, чтобы не искажать лицо. Держи лицо ближе к свету окна; фон пусть будет дальше от человека."),
        ("Интерьер","house","Начни с 1×. 0,5× нужен, если не хватает пространства. Выставь вертикали, не наклоняй телефон вверх. Убери лишнее из углов, оставь один главный предмет."),
        ("Пейзаж","mountain.2","Сначала найди передний план, средний план и даль. Горизонт — на треть, если не нужна симметрия. Приближай только если кадр без лишних деталей станет выразительнее."),
        ("Свет","sun.max","Поверни человека на 30–45° к окну. Если лицо в тени, используй отражённый свет или немного увеличь EV, следя за пересветом."),
        ("5× и макро","scope","На близком расстоянии у телеобъектива есть физический предел. Выбери 1× или макро. Для дальних деталей 5× даёт чистый кадр, но требует света и устойчивых рук."),
        ("Движение","figure.walk","Чтобы заморозить человека в движении, попробуй 1/250 с или быстрее. Для художественного размытия — штатив и режим Motion Blur. Длинная выдержка требует контроля света."),
        ("Ночь","moon.stars","Обопрись на неподвижную поверхность. Длинная выдержка снижает нужный ISO, но движущиеся объекты размываются. Night Blend лучше работает на статичной сцене."),
        ("Cinema Shot","film","Сначала реши, что главное в кадре. Широкие пропорции подчёркивают направление движения и пространство. Следи за обрезкой головы и ног.")
    ]
    var body:some View {NavigationStack {ScrollView {VStack(alignment:.leading,spacing:14){Text("Снимай осознанно").font(.largeTitle.weight(.light));ForEach(lessons.indices,id:\.self){i in let item=lessons[i];HStack(alignment:.top,spacing:12){Image(systemName:item.1).foregroundStyle(accent).font(.title2).frame(width:36);VStack(alignment:.leading,spacing:6){Text(item.0).font(.headline);Text(item.2).font(.subheadline).foregroundStyle(.secondary)}}.padding(15).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14))}}.padding(20)}.navigationTitle("VELORA Academy").navigationBarTitleDisplayMode(.inline)}.preferredColorScheme(.dark)}
}

// RGB lookup table implementing three soft hue bands and per-channel midtone curves.
private enum StudioColor {
    static func apply(_ image:CIImage,recipe r:EditRecipe)->CIImage {
        let colorActive = r.redSat != 0 || r.greenSat != 0 || r.blueSat != 0 || r.redHue != 0 || r.greenHue != 0 || r.blueHue != 0 || r.redLight != 0 || r.greenLight != 0 || r.blueLight != 0 || r.sky != 0 || r.redCurve != 0 || r.greenCurve != 0 || r.blueCurve != 0
        var img=image
        if colorActive {
            let n=16
            var cube=[Float]();cube.reserveCapacity(n*n*n*4)
            for b in 0..<n {for g in 0..<n {for red in 0..<n {
                let rgb=(Double(red)/Double(n-1),Double(g)/Double(n-1),Double(b)/Double(n-1))
                let adjusted=adjust(rgb,r)
                cube.append(Float(adjusted.0));cube.append(Float(adjusted.1));cube.append(Float(adjusted.2));cube.append(1)
            }}}
            let data=cube.withUnsafeBytes{Data($0)}
            img=img.applyingFilter("CIColorCube",parameters:["inputCubeDimension":n,"inputCubeData":data])
        }
        if r.blackPoint != 0 || r.midpoint != 0.5 || r.whitePoint != 1 {
            let b=r.blackPoint,m=r.midpoint,w=r.whitePoint
            img=img.applyingFilter("CIToneCurve",parameters:["inputPoint0":CIVector(x:0,y:b),"inputPoint1":CIVector(x:0.25,y:(b+m)/2),"inputPoint2":CIVector(x:0.5,y:m),"inputPoint3":CIVector(x:0.75,y:(m+w)/2),"inputPoint4":CIVector(x:1,y:w)])
        }
        return img
    }
    static func adjust(_ rgb:(Double,Double,Double),_ r:EditRecipe)->(Double,Double,Double) {
        func clamp(_ v:Double)->Double {min(1,max(0,v))}
        let (red,g,b)=rgb,hi=max(red,max(g,b)),lo=min(red,min(g,b)),delta=hi-lo
        var h=0.0
        if delta>0.000001 {
            if hi==red {h=(g-b)/delta/6} else if hi==g {h=((b-red)/delta+2)/6} else {h=((red-g)/delta+4)/6}
        }
        h=(h+1).truncatingRemainder(dividingBy:1)
        var l=(hi+lo)/2,s=delta==0 ? 0:delta/max(0.000001,1-abs(2*l-1))
        func weight(_ center:Double)->Double {let d=abs(h-center);return max(0,1-min(d,1-d)*3.2)*min(1,s*5)}
        let a=weight(0),c=weight(1.0/3.0),e=weight(2.0/3.0)
        h=(h+a*r.redHue+c*r.greenHue+e*r.blueHue+1).truncatingRemainder(dividingBy:1)
        s=clamp(s*(1+a*r.redSat+c*r.greenSat+e*r.blueSat))
        l=clamp(l+a*r.redLight+c*r.greenLight+e*(r.blueLight+r.sky))
        let chroma=(1-abs(2*l-1))*s, hp=h*6, x=chroma*(1-abs(hp.truncatingRemainder(dividingBy:2)-1)),m=l-chroma/2
        let v:(Double,Double,Double)
        switch hp {case 0..<1:v=(chroma,x,0);case 1..<2:v=(x,chroma,0);case 2..<3:v=(0,chroma,x);case 3..<4:v=(0,x,chroma);case 4..<5:v=(x,0,chroma);default:v=(chroma,0,x)}
        func curve(_ v:Double,_ shift:Double)->Double {clamp(v+shift*4*v*(1-v))}
        return (curve(v.0+m,r.redCurve),curve(v.1+m,r.greenCurve),curve(v.2+m,r.blueCurve))
    }
}

// Reference alignment: translation only. Reject repetitive, flat or unrelated images.
private enum FrameAlignment {
    static let width=40,height=52
    struct Match {let x:Int,y:Int,score:Double}
    static func match(_ reference:[Double],_ live:[Double])->Match? {
        guard reference.count==width*height,live.count==reference.count else{return nil}
        var results:[Match]=[]
        for dy in -10...10 {for dx in -10...10 {
            var a=0.0,b=0.0,aa=0.0,bb=0.0,ab=0.0,n=0.0
            for y in 11..<(height-11) {for x in 11..<(width-11) {
                let u=reference[y*width+x],v=live[(y+dy)*width+x+dx]
                a+=u;b+=v;aa+=u*u;bb+=v*v;ab+=u*v;n+=1
            }}
            let va=aa-a*a/n,vb=bb-b*b/n
            guard va/n>0.002,vb/n>0.002 else{continue}
            let score=(ab-a*b/n)/sqrt(va*vb)
            if score.isFinite {results.append(Match(x:dx,y:dy,score:score))}
        }}
        guard let best=results.max(by:{$0.score<$1.score}),best.score>=0.82,abs(best.x)<10,abs(best.y)<10 else{return nil}
        let distant=results.filter{abs($0.x-best.x)>2 || abs($0.y-best.y)>2}.map(\.score).max() ?? -1
        guard best.score-distant>0.045 else{return nil}
        return best
    }
}
private extension CreativeVision {
    static func gray(_ cg:CGImage)->[Double]? {
        let w=FrameAlignment.width,h=FrameAlignment.height
        var bytes=[UInt8](repeating:0,count:w*h)
        let ok=bytes.withUnsafeMutableBytes {ptr -> Bool in
            guard let ctx=CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return false}
            ctx.interpolationQuality = .medium;ctx.draw(cg,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        return ok ? bytes.map{Double($0)/255}:nil
    }
    static func coach(scene:String,crop:CGRect)->String {
        switch scene {
        case "Интерьер":return crop.width<0.95 ? "Убираем лишние предметы по краям" : "Сохрани геометрию; держи вертикали ровно"
        case "Архитектура":return "Не наклоняй телефон без необходимости"
        case "Пейзаж":return "Оставь передний план и небо без пересвета"
        case "Портрет","Группа":return "Не обрезай суставы; оставь воздух по взгляду"
        default:return "Оставь главный объект и не перегружай фон"
        }
    }
}
// Focus stack: choose the sharpest local region from several focal planes.
// Requires a fixed camera and static subject; focus breathing is not corrected.
private enum FocusFusion {
    static func merge(_ frames:[CGImage],context:CIContext)->CGImage? {
        guard let first=frames.first,frames.count>=3 else{return nil}
        let w=96,h=128
        func energy(_ cg:CGImage)->[Double]? {
            var bytes=[UInt8](repeating:0,count:w*h)
            let ok=bytes.withUnsafeMutableBytes {ptr -> Bool in
                guard let c=CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return false}
                c.draw(cg,in:CGRect(x:0,y:0,width:w,height:h));return true
            }
            guard ok else{return nil}
            var v=[Double](repeating:0,count:w*h)
            for y in 1..<(h-1) {for x in 1..<(w-1) {let i=y*w+x;let e=4*Int(bytes[i])-Int(bytes[i-1])-Int(bytes[i+1])-Int(bytes[i-w])-Int(bytes[i+w]);v[i]=Double(e*e)}}
            var smoothed=v
            for y in 2..<(h-2) {for x in 2..<(w-2) {var total=0.0;for dy in -2...2 {for dx in -2...2 {total+=v[(y+dy)*w+x+dx]}};smoothed[y*w+x]=total/25}}
            return smoothed
        }
        let valid=frames.filter{$0.width==first.width && $0.height==first.height}
        let energies=valid.compactMap(energy)
        guard energies.count==valid.count,valid.count>=3 else{return nil}
        var winners=[Int](repeating:0,count:w*h)
        for i in winners.indices {var best=0;for k in 1..<energies.count where energies[k][i]>energies[best][i]*1.08 {best=k};winners[i]=best}
        var merged=CIImage(cgImage:valid[0]);let extent=merged.extent
        for k in 1..<valid.count {
            let bytes=winners.map{UInt8($0==k ? 255:0)}, data=Data(bytes)
            guard let provider=CGDataProvider(data:data as CFData),let maskCG=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else{continue}
            let mask=CIImage(cgImage:maskCG).clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:1.1]).cropped(to:CGRect(x:0,y:0,width:w,height:h)).transformed(by:CGAffineTransform(scaleX:extent.width/CGFloat(w),y:extent.height/CGFloat(h)))
            merged=CIImage(cgImage:valid[k]).applyingFilter("CIBlendWithMask",parameters:[kCIInputBackgroundImageKey:merged,kCIInputMaskImageKey:mask]).cropped(to:extent)
        }
        return context.createCGImage(merged,from:extent)
    }
}
private struct ZoomDial:View {
    let value:Double,minimum:Double,maximum:Double,accent:Color
    let changed:(Double)->Void,ended:()->Void
    @State private var start:Double?
    @State private var lastTick=0
    var body:some View {
        VStack(spacing:2){
            Text(String(format:"%.1f×",value)).font(.system(size:16,weight:.medium,design:.monospaced)).foregroundStyle(accent).contentTransition(.numericText())
            GeometryReader {g in
                let center=g.size.width/2
                ZStack {
                    Path {p in
                        let shift=log(max(0.01,value))*96
                        for i in -75...75 {
                            let x=center+CGFloat(Double(i)*9-shift)
                            if x>=0 && x<=g.size.width {let h:CGFloat=i%5==0 ? 15:7;p.move(to:CGPoint(x:x,y:22-h));p.addLine(to:CGPoint(x:x,y:22))}
                        }
                    }.stroke(.white.opacity(0.6),lineWidth:1)
                    Capsule().fill(accent).frame(width:2,height:23).position(x:center,y:12)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{drag in
                    if start==nil {start=value;lastTick=Int(value*10)}
                    let next=min(maximum,max(minimum,(start ?? value)*exp(-Double(drag.translation.width)/96)))
                    if Int(next*10) != lastTick {lastTick=Int(next*10);UISelectionFeedbackGenerator().selectionChanged()}
                    changed(next)
                }.onEnded{_ in start=nil;ended()})
            }.frame(height:25).accessibilityHidden(true)
        }
    }
}
