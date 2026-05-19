import AVFoundation
import Accelerate
import UIKit

public final class AudioAnalyzer {
    
    // MARK: - Configuration
    public struct Configuration {
        public var fftSize: Int = 256
        public var bassRange: Range<Int> = 0..<8
        public var midsRange: Range<Int> = 8..<40
        public var trebleRange: Range<Int> = 40..<100
        
        // Smoothers
        public var bassSmoothing: Float = 0.25
        public var midsSmoothing: Float = 0.18
        public var trebleSmoothing: Float = 0.22
        public var decayRate: Float = 0.10
        
        // NEW: Pro Audio dB Thresholds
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
    
    // MARK: - Private Properties
    private var engine = AVAudioEngine() // Safely initialized, no forced unwrapping
    private let playerNode = AVAudioPlayerNode()
    private let analysisMixer = AVAudioMixerNode()
    
    private let fftSize: Int
    private var fftSetup: OpaquePointer?
    private var fftMagnitudes: [Float]
    private var hannWindow: [Float]
    private var tapBuffer: [Float]
    private let tapLock = NSLock()
    
    // Pre-allocated buffers for vDSP to prevent real-time thread allocations
    private var realOut: [Float]
    private var imagOut: [Float]
    private var imagIn: [Float]
    private var decibels: [Float]
    private var normalizedData: [Float]
    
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
        self.fftMagnitudes = [Float](repeating: 0, count: halfSize)
        self.tapBuffer = [Float](repeating: 0, count: fftSize)
        self.hannWindow = [Float](repeating: 0, count: fftSize)
        
        self.realOut = [Float](repeating: 0, count: fftSize)
        self.imagOut = [Float](repeating: 0, count: fftSize)
        self.imagIn = [Float](repeating: 0, count: fftSize)
        self.decibels = [Float](repeating: 0, count: halfSize)
        self.normalizedData = [Float](repeating: 0, count: halfSize)
        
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
    
    // MARK: - Engine Management (Consolidated)
    private func setupEngine() {
        if engine.isRunning { engine.stop() }
        
        // Remove taps safely
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        // Discard old engine to ensure clean state and reset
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
        setupEngine() // Replaces redundant fullEngineReset()
        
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
    
    // MARK: - Microphone Methods
    public func startMicrophone() {
        setupEngine()
        
        do {
            try configureAndStartEngine()
        } catch {
            print("Mic setup failed, attempting fallback recovery: \(error)")
            setupEngine()
            try? configureAndStartEngine() // Cleanly re-attempts without nested duplication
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
        // Fast C-level memory copy instead of iterating via for-loop (Zero allocations on Audio Thread)
        memcpy(&tapBuffer, channelData, incoming * MemoryLayout<Float>.size)
        
        // Zero out the remaining buffer if incoming is smaller than fftSize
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
        
        // Execute FFT
        vDSP_DFT_Execute(setup, windowed, imagIn, &realOut, &imagOut)
        
        let halfSize = fftSize / 2
        var magnitudes = [Float](repeating: 0, count: halfSize)
        
        // Complex absolute value (Hardware accelerated Pythagoras)
        realOut.withUnsafeMutableBufferPointer { realPtr in
            imagOut.withUnsafeMutableBufferPointer { imagPtr in
                var complex = DSPSplitComplex(
                    realp: realPtr.baseAddress!,
                    imagp: imagPtr.baseAddress!
                )
                vDSP_zvabs(&complex, 1, &magnitudes, 1, vDSP_Length(halfSize))
            }
        }
        
        // PRO FIX: Normalize the FFT output based on the window size.
        // This gives us absolute amplitude values, rather than constantly shifting relative ones.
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
        // Fix CADisplayLink Memory Leak via Proxy
        let proxy = DisplayLinkProxy(target: self)
        displayLink = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
        displayLink?.add(to: .main, forMode: .common)
    }
    
    private func analyzeFrequencies() {
        let cfg = configuration
        
        guard isPlaying, !fftMagnitudes.isEmpty else {
            let decay = 1.0 - cfg.decayRate
            smoothedBass *= decay
            smoothedMids *= decay
            smoothedTreble *= decay
            currentBands = AudioBandData(bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
            return
        }
        
        let count = fftMagnitudes.count
        var reference: Float = 1.0
        
        // 1. Convert Amplitude to Decibels (Overwrites pre-allocated decibels array)
        vDSP_vdbcon(fftMagnitudes, 1, &reference, &decibels, 1, vDSP_Length(count), 1)
        
        // 2. Map Decibels (-80 -> 0) to UI Scale (0.0 -> 1.0)
        var offset = abs(cfg.minDB)
        
        // Adds offset to decibels, saves into normalizedData array
        vDSP_vsadd(decibels, 1, &offset, &normalizedData, 1, vDSP_Length(count))
        
        // Divide by the total dB range to scale it down to 1.0
        var scaleMultiplier = 1.0 / (cfg.maxDB - cfg.minDB)
        vDSP_vsmul(normalizedData, 1, &scaleMultiplier, &normalizedData, 1, vDSP_Length(count))
        
        // Clamp any stray values strictly between 0.0 and 1.0
        var low: Float = 0.0
        var high: Float = 1.0
        vDSP_vclip(normalizedData, 1, &low, &high, &normalizedData, 1, vDSP_Length(count))
        
        // 3. Extract Band Averages using Vector Mean (vDSP_meanv)
        var rawBass: Float = 0
        var rawMids: Float = 0
        var rawTreble: Float = 0
        
        normalizedData.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            vDSP_meanv(base + cfg.bassRange.lowerBound, 1, &rawBass, vDSP_Length(cfg.bassRange.count))
            vDSP_meanv(base + cfg.midsRange.lowerBound, 1, &rawMids, vDSP_Length(cfg.midsRange.count))
            vDSP_meanv(base + cfg.trebleRange.lowerBound, 1, &rawTreble, vDSP_Length(cfg.trebleRange.count))
        }
        
        // 4. Infinite Impulse Response (IIR) Smoothing
        smoothedBass += (rawBass - smoothedBass) * cfg.bassSmoothing
        smoothedMids += (rawMids - smoothedMids) * cfg.midsSmoothing
        smoothedTreble += (rawTreble - smoothedTreble) * cfg.trebleSmoothing
        
        currentBands = AudioBandData(bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
        frequencyData = normalizedData
    }
    
    // Internal proxy method called by DisplayLinkProxy
    fileprivate func tick() {
        analyzeFrequencies()
        delegate?.audioAnalyzer(self, didUpdate: currentBands, frequencyData: frequencyData)
    }
}

// MARK: - Display Link Proxy (Fixes Retain Cycle)
private class DisplayLinkProxy {
    weak var target: AudioAnalyzer?
    
    init(target: AudioAnalyzer) {
        self.target = target
    }
    
    @objc func tick() {
        target?.tick()
    }
}

// MARK: - Delegate Protocol
public protocol AudioAnalyzerDelegate: AnyObject {
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, frequencyData: [Float])
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool)
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String)
}

// MARK: - Supporting Types
public struct AudioBandData {
    public var bass: Float
    public var mids: Float
    public var treble: Float
    public static let zero = AudioBandData(bass: 0, mids: 0, treble: 0)
}
