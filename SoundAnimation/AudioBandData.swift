import AVFoundation
import Accelerate
import UIKit

public final class AudioAnalyzer {
    
    // MARK: - Configuration
    public struct Configuration {
        public var fftSize: Int = 2048
        public var drumsRange: Range<Int>  = 2..<6   // ~43 Hz to 129 Hz (The actual Kick Drum)
        public var bassRange: Range<Int>   = 6..<14  // ~129 Hz to 300 Hz
        public var midsRange: Range<Int>   = 14..<93 // ~300 Hz to 2000 Hz
        public var trebleRange: Range<Int> = 93..<400// ~2000 Hz to 8600 Hz
        
        // Smoothers
        public var bassSmoothing: Float = 0.25
        public var midsSmoothing: Float = 0.18
        public var trebleSmoothing: Float = 0.22
        public var decayRate: Float = 0.10
        
        // Pro Audio dB Thresholds
        public var minDB: Float = -80.0
        public var maxDB: Float = 0.0
        
        public init() {}
    }
    
    // MARK: - Public State
    public weak var delegate: AudioAnalyzerDelegate?
    public var configuration: Configuration
    public private(set) var isPlaying = false
    public private(set) var currentTrackName = "No Track"
    public private(set) var currentBands = AudioBandData.zero
    public private(set) var frequencyData: [Float]
    public private(set) var eqBands: [Float] // 16-Band Graphic EQ
    
    // MARK: - Private Properties
    private var engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let analysisMixer = AVAudioMixerNode()
    
    private let fftSize: Int
    private var fftSetup: OpaquePointer?
    private var fftMagnitudes: [Float]
    private var hannWindow: [Float]
    private var tapBuffer: [Float]
    private let tapLock = NSLock()
    
    // Pre-allocated buffers for vDSP (Zero Memory Churn)
    private var realOut: [Float]
    private var imagOut: [Float]
    private var imagIn: [Float]
    private var decibels: [Float]
    private var normalizedData: [Float]
    
    // NEW: A-Weighting Curve
    private var aWeightingCurve: [Float]
    private let sampleRate: Float = 44100.0
    
    // NEW: Beat History Tracker (Spectral Flux)
    private var drumHistory: [Float] = []
    private let historyCapacity = 21 // Roughly 1 second of memory at 44.1kHz / 2048 frames
    
    private var isCurrentlyBeating = false
    private var beatThreshold: Float = 0.0
    
    private var smoothedDrums: Float = 0
    private var smoothedBass: Float = 0
    private var smoothedMids: Float = 0
    private var smoothedTreble: Float = 0
    
    private var displayLink: CADisplayLink?
    private var audioFile: AVAudioFile?
    
    private enum AudioMode {
        case idle
        case filePlayback
        case microphone
    }
    private var currentMode: AudioMode = .idle
    
    // MARK: - Init
    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.fftSize = configuration.fftSize
        let halfSize = fftSize / 2
        
        self.frequencyData = [Float](repeating: 0, count: halfSize)
        self.eqBands = [Float](repeating: 0, count: 16)
        self.fftMagnitudes = [Float](repeating: 0, count: halfSize)
        self.tapBuffer = [Float](repeating: 0, count: fftSize)
        self.hannWindow = [Float](repeating: 0, count: fftSize)
        
        self.realOut = [Float](repeating: 0, count: fftSize)
        self.imagOut = [Float](repeating: 0, count: fftSize)
        self.imagIn = [Float](repeating: 0, count: fftSize)
        self.decibels = [Float](repeating: 0, count: halfSize)
        self.normalizedData = [Float](repeating: 0, count: halfSize)
        
        // NEW: Initialize and pre-calculate the A-Weighting curve
        self.aWeightingCurve = [Float](repeating: 0, count: halfSize)
        
        // Populate the A-Weighting curve based on the frequency of each bin
        for i in 0..<halfSize {
            let frequency = Float(i) * sampleRate / Float(fftSize)
            aWeightingCurve[i] = AudioAnalyzer.calculateAWeighting(for: frequency)
        }
        
        vDSP_hann_window(&hannWindow, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            vDSP_DFT_Direction.FORWARD
        )
        
        setupEngine()
        startDisplayLink()
    }
    
    deinit {
        cleanup()
        if let s = fftSetup { vDSP_DFT_DestroySetup(s) }
    }
    
    // MARK: - Acoustics Math
    private static func calculateAWeighting(for frequency: Float) -> Float {
        // Prevent log/div by zero for the DC offset (0 Hz)
        guard frequency > 0 else { return -100.0 }
        
        let f2 = frequency * frequency
        let sq20_6: Float = 424.36
        let sq107_7: Float = 11599.29
        let sq737_9: Float = 544496.41
        let sq12194: Float = 148693636.0
        
        let denominator = (f2 + sq20_6) * sqrt((f2 + sq107_7) * (f2 + sq737_9)) * (f2 + sq12194)
        if denominator == 0 { return -100.0 }
        
        let rA = (sq12194 * f2 * f2) / denominator
        let aWeight = 2.0 + (20.0 * log10(max(rA, 1e-9)))
        return aWeight
    }
    
    // MARK: - Engine Management
    private func setupEngine() {
        if engine.isRunning { engine.stop() }
        
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        engine = AVAudioEngine()
        engine.attach(playerNode)
        engine.attach(analysisMixer)
        
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.connect(playerNode, to: analysisMixer, format: stereoFormat)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: stereoFormat)
    }
    
    private func cleanup() {
        displayLink?.invalidate()
        displayLink = nil
        
        if engine.isRunning { engine.stop() }
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        playerNode.stop()
        playerNode.reset()
    }
    
    // MARK: - File Playback
    public func loadAudioFile(url: URL) throws {
        setupEngine()
        audioFile = try AVAudioFile(forReading: url)
        guard let file = audioFile else { return }
        
        currentTrackName = url.deletingPathExtension().lastPathComponent
        playerNode.scheduleFile(file, at: nil)
        delegate?.audioAnalyzer(self, didLoadTrack: currentTrackName)
    }
    
    public func play() {
        guard !isPlaying else { return }
        if currentMode == .microphone { setupEngine() }
        
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            
            if engine.isRunning { engine.stop() }
            engine.mainMixerNode.removeTap(onBus: 0)
            
            let format = engine.mainMixerNode.outputFormat(forBus: 0)
            engine.mainMixerNode.installTap(
                onBus: 0,
                bufferSize: AVAudioFrameCount(fftSize * 2),
                format: format
            ) { [weak self] buffer, _ in
                self?.processTapBuffer(buffer)
            }
            
            try engine.start()
            playerNode.play()
            
            isPlaying = true
            currentMode = .filePlayback
            startDisplayLinkIfNeeded()
            delegate?.audioAnalyzer(self, didChangePlaybackState: true)
        } catch {
            print("Playback error: \(error)")
        }
    }
    
    public func pause() {
        guard isPlaying && currentMode == .filePlayback else { return }
        isPlaying = false
        playerNode.pause()
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    public func stop() {
        isPlaying = false
        playerNode.stop()
        setupEngine()
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    // MARK: - Microphone Methods
    private func configureAndStartEngine() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try session.setActive(true)
        
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.prepare()
        
        let inputNode = engine.inputNode
        let tapFormat = inputNode.outputFormat(forBus: 0)
        
        inputNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(fftSize * 2),
            format: tapFormat
        ) { [weak self] buffer, _ in
            self?.processTapBuffer(buffer)
        }
        
        try engine.start()
        isPlaying = true
        currentMode = .microphone
        startDisplayLinkIfNeeded()
        delegate?.audioAnalyzer(self, didChangePlaybackState: true)
    }
    
    public func startMicrophone() {
        setupEngine()
        do {
            try configureAndStartEngine()
        } catch {
            print("Mic setup failed, attempting fallback recovery: \(error)")
            setupEngine()
            try? configureAndStartEngine()
        }
    }
    
    public func stopMicrophone() {
        guard currentMode == .microphone else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isPlaying = false
        currentMode = .idle
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    // MARK: - Audio Processing
    private func processTapBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let incoming = min(Int(buffer.frameLength), fftSize)
        
        tapLock.lock()
        memcpy(&tapBuffer, channelData, incoming * MemoryLayout<Float>.size)
        if incoming < fftSize {
            let remainder = fftSize - incoming
            tapBuffer.withUnsafeMutableBufferPointer { ptr in
                vDSP_vclr(ptr.baseAddress! + incoming, 1, vDSP_Length(remainder))
            }
        }
        tapLock.unlock()
        performFFT()
    }
    
    private func performFFT() {
        guard let setup = fftSetup else { return }
        
        tapLock.lock()
        var windowed = tapBuffer
        tapLock.unlock()
        
        // Apply Hann Window
        vDSP_vmul(windowed, 1, hannWindow, 1, &windowed, 1, vDSP_Length(fftSize))
        
        // Execute FFT using pre-allocated imagIn
        vDSP_DFT_Execute(setup, windowed, imagIn, &realOut, &imagOut)
        
        let halfSize = fftSize / 2
        var magnitudes = [Float](repeating: 0, count: halfSize)
        
        realOut.withUnsafeMutableBufferPointer { realPtr in
            imagOut.withUnsafeMutableBufferPointer { imagPtr in
                var complex = DSPSplitComplex(
                    realp: realPtr.baseAddress!,
                    imagp: imagPtr.baseAddress!
                )
                vDSP_zvabs(&complex, 1, &magnitudes, 1, vDSP_Length(halfSize))
            }
        }
        
        var normalizationFactor = 2.0 / Float(fftSize)
        vDSP_vsmul(magnitudes, 1, &normalizationFactor, &magnitudes, 1, vDSP_Length(halfSize))
        
        fftMagnitudes = magnitudes
    }
    
    // MARK: - Display Link
    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        startDisplayLink()
    }
    
    private func startDisplayLink() {
        let proxy = DisplayLinkProxy(target: self)
        displayLink = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
        displayLink?.add(to: .main, forMode: .common)
    }
    
    private func analyzeFrequencies() {
        let cfg = configuration
        
        guard isPlaying, !fftMagnitudes.isEmpty else {
            let decay = 1.0 - cfg.decayRate
            smoothedDrums *= decay
            smoothedBass *= decay
            smoothedMids *= decay
            smoothedTreble *= decay
            currentBands = AudioBandData(drums: smoothedDrums, bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
            return
        }
        
        let count = fftMagnitudes.count
        var reference: Float = 1.0
        
        // 1. Convert to dB
        vDSP_vdbcon(fftMagnitudes, 1, &reference, &decibels, 1, vDSP_Length(count), 1)
        
        // ==========================================
        // 🌟 TRICK 3: EXTRACT DRUMS BEFORE A-WEIGHTING
        // ==========================================
        // We normalize a copy of the pure math data just for the beat tracker
        var pureNormalized = [Float](repeating: 0, count: count)
        var offset = abs(cfg.minDB)
        vDSP_vsadd(decibels, 1, &offset, &pureNormalized, 1, vDSP_Length(count))
        var scaleMultiplier = 1.0 / (cfg.maxDB - cfg.minDB)
        vDSP_vsmul(pureNormalized, 1, &scaleMultiplier, &pureNormalized, 1, vDSP_Length(count))
        
        var rawDrums: Float = 0
        pureNormalized.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            // 🌟 TRICK 1: PEAK DETECTION (vDSP_maxv) INSTEAD OF AVERAGE
            // This finds the absolute loudest punch in the kick drum range
            vDSP_maxv(base + cfg.drumsRange.lowerBound, 1, &rawDrums, vDSP_Length(cfg.drumsRange.count))
        }
        
        // ==========================================
        // 2. NOW APPLY A-WEIGHTING FOR VISUAL EQ
        // ==========================================
        vDSP_vadd(decibels, 1, aWeightingCurve, 1, &decibels, 1, vDSP_Length(count))
        vDSP_vsadd(decibels, 1, &offset, &normalizedData, 1, vDSP_Length(count))
        vDSP_vsmul(normalizedData, 1, &scaleMultiplier, &normalizedData, 1, vDSP_Length(count))
        
        var low: Float = 0.0
        var high: Float = 1.0
        vDSP_vclip(normalizedData, 1, &low, &high, &normalizedData, 1, vDSP_Length(count))
        
        // 3. Extract Mids/Treble/Bass (Using normal averages for visual smoothness)
        var rawBass: Float = 0
        var rawMids: Float = 0
        var rawTreble: Float = 0
        
        normalizedData.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            vDSP_meanv(base + cfg.bassRange.lowerBound, 1, &rawBass, vDSP_Length(cfg.bassRange.count))
            vDSP_meanv(base + cfg.midsRange.lowerBound, 1, &rawMids, vDSP_Length(cfg.midsRange.count))
            vDSP_meanv(base + cfg.trebleRange.lowerBound, 1, &rawTreble, vDSP_Length(cfg.trebleRange.count))
            
            let binsPerBand = count / 16
            for i in 0..<16 {
                var bandAverage: Float = 0
                vDSP_meanv(base + (i * binsPerBand), 1, &bandAverage, vDSP_Length(binsPerBand))
                eqBands[i] = bandAverage
            }
        }
        
        drumHistory.append(rawDrums)
        if drumHistory.count > historyCapacity {
            drumHistory.removeFirst()
        }
        let localAverage = drumHistory.reduce(0, +) / Float(max(drumHistory.count, 1))
        
        // A transient is detected if the raw energy pierces the floating threshold
        let isTransient = (rawDrums > beatThreshold) && (rawDrums > 0.15)
        
        if isTransient {
            // SPIKE the threshold to match the kick drum's volume so it doesn't double-trigger
            beatThreshold = rawDrums
        } else {
            // DECAY the threshold smoothly.
            // It falls fast enough to catch the next rapid kick, but stays above the noisy baseline.
            beatThreshold = (beatThreshold * 0.85) + (localAverage * 0.15)
        }
        
        // 5. ADAPTIVE DRUM ENVELOPE
        let targetDrum: Float
        let drumSmoothing: Float
        
        if isTransient {
            // State 1: Sharp Kick Drum
            targetDrum = 1.0
            drumSmoothing = 0.8
        } else if rawDrums > 0.25 {
            // State 2: Long Sustained 808 (Tracks the pure unweighted volume)
            targetDrum = rawDrums
            drumSmoothing = 0.30
        } else {
            // State 3: Silence
            targetDrum = 0.0
            drumSmoothing = 0.05
        }
        
        // 6. Apply Smoothing
        smoothedDrums += (targetDrum - smoothedDrums) * drumSmoothing
        smoothedBass += (rawBass - smoothedBass) * cfg.bassSmoothing
        smoothedMids += (rawMids - smoothedMids) * cfg.midsSmoothing
        smoothedTreble += (rawTreble - smoothedTreble) * cfg.trebleSmoothing
        
        currentBands = AudioBandData(drums: smoothedDrums, bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
        frequencyData = normalizedData
    }
    
    fileprivate func tick() {
        analyzeFrequencies()
        delegate?.audioAnalyzer(self, didUpdate: currentBands, spectrum: frequencyData, eqBands: eqBands)
    }
}

// MARK: - Display Link Proxy
private class DisplayLinkProxy {
    weak var target: AudioAnalyzer?
    init(target: AudioAnalyzer) { self.target = target }
    @objc func tick() { target?.tick() }
}

// MARK: - Delegate Protocol
public protocol AudioAnalyzerDelegate: AnyObject {
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, spectrum: [Float], eqBands: [Float])
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool)
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String)
}

// MARK: - Supporting Types
public struct AudioBandData {
    public var drums: Float
    public var bass: Float
    public var mids: Float
    public var treble: Float
    public static let zero = AudioBandData(drums: 0, bass: 0, mids: 0, treble: 0)
}
