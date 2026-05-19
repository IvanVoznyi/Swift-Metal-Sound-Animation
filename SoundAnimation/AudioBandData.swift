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
        public var bassSmoothing: Float = 0.25
        public var midsSmoothing: Float = 0.18
        public var trebleSmoothing: Float = 0.22
        public var decayRate: Float = 0.10
        public var sensitivity: Float = 1.5
        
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
    private var engine: AVAudioEngine!
    private let playerNode = AVAudioPlayerNode()
    private let analysisMixer = AVAudioMixerNode()
    
    private let fftSize: Int
    private var fftSetup: OpaquePointer?
    private var fftMagnitudes: [Float]
    private var hannWindow: [Float]
    private var tapBuffer: [Float]
    private let tapLock = NSLock()
    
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
        
        vDSP_hann_window(&hannWindow, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            vDSP_DFT_Direction.FORWARD
        )
        
        createNewEngine()
        startDisplayLink()
    }
    
    deinit {
        cleanup()
        if let s = fftSetup { vDSP_DFT_DestroySetup(s) }
    }
    
    // MARK: - Engine Management (Critical Fix)
    private func createNewEngine() {
        // Destroy old engine if it exists
        if let oldEngine = engine {
            if oldEngine.isRunning {
                oldEngine.stop()
            }
            oldEngine.mainMixerNode.removeTap(onBus: 0)
            oldEngine.inputNode.removeTap(onBus: 0)
        }
        
        // Create brand new engine
        engine = AVAudioEngine()
        
        // Attach nodes immediately after creation
        engine.attach(playerNode)
        engine.attach(analysisMixer)
        
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.connect(playerNode, to: analysisMixer, format: stereoFormat)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: stereoFormat)
    }
    
    private func fullEngineReset() {
        // Stop current engine
        if engine.isRunning {
            engine.stop()
        }
        
        // Remove all taps
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        // Detach all nodes
        if engine.attachedNodes.contains(playerNode) {
            engine.detach(playerNode)
        }
        if engine.attachedNodes.contains(analysisMixer) {
            engine.detach(analysisMixer)
        }
        
        // Create completely new engine
        engine = AVAudioEngine()
        
        // Reattach nodes
        engine.attach(playerNode)
        engine.attach(analysisMixer)
        
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.connect(playerNode, to: analysisMixer, format: stereoFormat)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: stereoFormat)
    }
    
    private func cleanup() {
        displayLink?.invalidate()
        displayLink = nil
        
        if engine.isRunning {
            engine.stop()
        }
        
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        playerNode.stop()
        playerNode.reset()
    }
    
    // MARK: - File Playback Methods
    public func loadAudioFile(url: URL) throws {
        // Full reset before loading new file
        fullEngineReset()
        
        audioFile = try AVAudioFile(forReading: url)
        guard let file = audioFile else { return }
        
        currentTrackName = url.deletingPathExtension().lastPathComponent
        playerNode.scheduleFile(file, at: nil)
        
        delegate?.audioAnalyzer(self, didLoadTrack: currentTrackName)
    }
    
    public func play() {
        guard !isPlaying else { return }
        
        // If in mic mode, complete reset
        if currentMode == .microphone {
            fullEngineReset()
        }
        
        do {
            // Configure audio session
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            
            // Ensure engine is not running
            if engine.isRunning {
                engine.stop()
            }
            
            // Remove any existing tap
            engine.mainMixerNode.removeTap(onBus: 0)
            
            // Install new tap with dynamic format
            let format = engine.mainMixerNode.outputFormat(forBus: 0)
            engine.mainMixerNode.installTap(
                onBus: 0,
                bufferSize: AVAudioFrameCount(fftSize * 2),
                format: format
            ) { [weak self] buffer, _ in
                self?.processTapBuffer(buffer)
            }
            
            // Start engine
            try engine.start()
            
            // Play audio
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
        fullEngineReset()
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    // MARK: - Microphone Methods (Fixed)
    public func startMicrophone() {
        print("🎤 Starting microphone...")
        
        // Complete engine recreation
        fullEngineReset()
        
        do {
            // Configure audio session
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try session.setActive(true)
            
            print("✅ Audio session configured")
            
            // Ensure engine is not running
            if engine.isRunning {
                engine.stop()
            }
            
            // Remove any existing taps
            engine.inputNode.removeTap(onBus: 0)
            engine.mainMixerNode.removeTap(onBus: 0)
            
            // Important: Prepare engine before installing tap
            engine.prepare()
            
            // Install tap on input node
            let inputNode = engine.inputNode
            let tapFormat = inputNode.outputFormat(forBus: 0)
            print("🎤 Input format: \(tapFormat.sampleRate) Hz, \(tapFormat.channelCount) channels")
            
            inputNode.installTap(
                onBus: 0,
                bufferSize: AVAudioFrameCount(fftSize * 2),
                format: tapFormat  // Use actual format, not nil
            ) { [weak self] buffer, _ in
                self?.processTapBuffer(buffer)
            }
            
            // Start engine
            try engine.start()
            
            print("✅ Microphone engine started successfully")
            
            isPlaying = true
            currentMode = .microphone
            
            startDisplayLinkIfNeeded()
            delegate?.audioAnalyzer(self, didChangePlaybackState: true)
            
        } catch {
            print("❌ Microphone error: \(error)")
            
            // Try one more time with complete recreation
            print("🔄 Retrying with fresh engine...")
            createNewEngine()
            
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
                try session.setActive(true)
                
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
                delegate?.audioAnalyzer(self, didChangePlaybackState: true)
                
                print("✅ Retry successful")
                
            } catch {
                print("❌ Retry also failed: \(error)")
            }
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
        for i in 0..<incoming {
            tapBuffer[i] = channelData[i]
        }
        if incoming < fftSize {
            for i in incoming..<fftSize {
                tapBuffer[i] = 0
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
        
        vDSP_vmul(windowed, 1, hannWindow, 1, &windowed, 1, vDSP_Length(fftSize))
        
        let realIn = windowed
        let imagIn = [Float](repeating: 0, count: fftSize)
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)
        
        vDSP_DFT_Execute(setup, realIn, imagIn, &realOut, &imagOut)
        
        let halfSize = fftSize / 2
        var magnitudes = [Float](repeating: 0, count: halfSize)
        for i in 0..<halfSize {
            magnitudes[i] = sqrt(realOut[i] * realOut[i] + imagOut[i] * imagOut[i])
        }
        
        var maxMag: Float = 0
        vDSP_maxv(magnitudes, 1, &maxMag, vDSP_Length(halfSize))
        if maxMag > 0 {
            var scale = 255.0 / maxMag
            vDSP_vsmul(magnitudes, 1, &scale, &magnitudes, 1, vDSP_Length(halfSize))
        }
        
        fftMagnitudes = magnitudes
    }
    
    // MARK: - Display Link
    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        startDisplayLink()
    }
    
    private func startDisplayLink() {
        displayLink = CADisplayLink(target: self, selector: #selector(tick))
        displayLink?.add(to: .main, forMode: .common)
    }
    
    @objc private func tick() {
        analyzeFrequencies()
        delegate?.audioAnalyzer(self, didUpdate: currentBands, frequencyData: frequencyData)
    }
    
    private func analyzeFrequencies() {
        let cfg = configuration
        
        guard isPlaying, !fftMagnitudes.isEmpty else {
            smoothedBass += (0 - smoothedBass) * cfg.decayRate
            smoothedMids += (0 - smoothedMids) * cfg.decayRate
            smoothedTreble += (0 - smoothedTreble) * cfg.decayRate
            currentBands = AudioBandData(bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
            return
        }
        
        let data = fftMagnitudes
        let count = data.count
        
        var rawBass: Float = 0
        var rawMids: Float = 0
        var rawTreble: Float = 0
        
        for i in cfg.bassRange where i < count { rawBass += data[i] }
        for i in cfg.midsRange where i < count { rawMids += data[i] }
        for i in cfg.trebleRange where i < count { rawTreble += data[i] }
        
        rawBass /= Float(cfg.bassRange.count) * 255.0
        rawMids /= Float(cfg.midsRange.count) * 255.0
        rawTreble /= Float(cfg.trebleRange.count) * 255.0
        
        rawBass = pow(rawBass, 1.4)
        rawMids = pow(rawMids, 1.2)
        rawTreble = pow(rawTreble, 1.5)
        
        smoothedBass += (rawBass - smoothedBass) * cfg.bassSmoothing
        smoothedMids += (rawMids - smoothedMids) * cfg.midsSmoothing
        smoothedTreble += (rawTreble - smoothedTreble) * cfg.trebleSmoothing
        
        currentBands = AudioBandData(
            bass: min(1.0, smoothedBass * cfg.sensitivity),
            mids: min(1.0, smoothedMids * cfg.sensitivity),
            treble: min(1.0, smoothedTreble * cfg.sensitivity)
        )
        
        frequencyData = data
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
