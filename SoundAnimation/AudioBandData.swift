
import AVFoundation
import Accelerate
import UIKit
// MARK: - AudioBandData
public struct AudioBandData {
    /// Bass energy ~0–150 Hz, range 0.0–1.0 (post-sensitivity)
    public var bass: Float
    /// Mids energy ~150–2000 Hz, range 0.0–1.0 (post-sensitivity)
    public var mids: Float
    /// Treble energy ~2000–5000 Hz, range 0.0–1.0 (post-sensitivity)
    public var treble: Float
    
    public static let zero = AudioBandData(bass: 0, mids: 0, treble: 0)
}
// MARK: - BaseShaderParams
// Holds the UI slider "base" values that audio reactivity offsets from
public struct BaseShaderParams {
    public var waveAmp: Float
    public var waveFreq: Float
    public var radialBumps: Float
    public var chaosMix: Float
    public var chaosComplexity: Float
    public var chaosSpeed: Float
    public var tubeLength: Float
    public var globalScale: Float
    
    public static let `default` = BaseShaderParams(
        waveAmp: 0.115, waveFreq: 6.83, radialBumps: 4,
        chaosMix: 0.36, chaosComplexity: 1.32, chaosSpeed: 1.0,
        tubeLength: 0.5, globalScale: 1.85
    )
}
// MARK: - DynamicShaderParams
// Audio-reactive offsets applied each frame — feed these to your Metal/SceneKit uniforms
public struct DynamicShaderParams {
    public var waveAmp: Float
    public var globalScale: Float
    public var chaosMix: Float
    public var chaosComplexity: Float
    public var chaosSpeed: Float
}
// MARK: - AudioAnalyzerDelegate
public protocol AudioAnalyzerDelegate: AnyObject {
    /// Called once per display-refresh cycle with smoothed band values + raw FFT magnitudes [0–255]
    func audioAnalyzer(_ analyzer: AudioAnalyzer,
                       didUpdate bands: AudioBandData,
                       frequencyData: [Float])
    
    /// Called whenever playback starts or stops
    func audioAnalyzer(_ analyzer: AudioAnalyzer,
                       didChangePlaybackState isPlaying: Bool)
    
    /// Called after a file has been successfully loaded
    func audioAnalyzer(_ analyzer: AudioAnalyzer,
                       didLoadTrack name: String)
}
// MARK: - AudioAnalyzer
/// Full-featured audio analysis pipeline:
///   • AVAudioEngine tap → FFT (Accelerate/vDSP)
///   • Three sub-band extractors (bass / mids / treble) with exponential scaling
///   • Temporal lerp-smoothing per band
///   • Sensitivity multiplier
///   • Procedural synth sequencer (kick, pad, hi-hat at 120 BPM)
///   • File playback mode (AVAudioPlayerNode)
///   • Audio-reactive shader parameter computation
///   • CADisplayLink-driven delegate callbacks
public final class AudioAnalyzer {
    
    // ─────────────────────────────────────────────
    // MARK: Configuration
    // ─────────────────────────────────────────────
    
    public struct Configuration {
        /// Must be a power of two. used 256 bins → fftSize 256.
        public var fftSize: Int = 256
        
        // Sub-band index ranges (bins into the half-spectrum, i.e. fftSize/2 = 128 bins)
        /// ~0–150 Hz
        public var bassRange: Range<Int> = 0..<8
        /// ~150–2000 Hz
        public var midsRange: Range<Int> = 8..<40
        /// ~2000–5000 Hz
        public var trebleRange: Range<Int> = 40..<100
        
        // Lerp smoothing coefficients — higher = faster response
        public var bassSmoothing: Float = 0.25
        public var midsSmoothing: Float = 0.18
        public var trebleSmoothing: Float = 0.22
        
        /// Decay rate toward zero while paused (0.10)
        public var decayRate: Float = 0.10
        
        /// Global energy multiplier exposed as "Reactive Intensity" slider (default 1.5×)
        public var sensitivity: Float = 1.5
        
        public init() {}
    }
    
    // ─────────────────────────────────────────────
    // MARK: Public State
    // ─────────────────────────────────────────────
    
    public weak var delegate: AudioAnalyzerDelegate?
    public var configuration: Configuration
    
    public private(set) var isPlaying = false
    public private(set) var isSynthMode = true
    public private(set) var currentTrackName = "Ambient Synthesizer Loop"
    public private(set) var currentBands = AudioBandData.zero
    /// Raw FFT magnitudes mapped to 0–255, length = fftSize/2
    public private(set) var frequencyData: [Float]
    
    // ─────────────────────────────────────────────
    // MARK: Private — Engine Graph
    // ─────────────────────────────────────────────
    
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let analysisMixer = AVAudioMixerNode()
    
    // ─────────────────────────────────────────────
    // MARK: Private — FFT
    // ─────────────────────────────────────────────
    
    private let fftSize: Int
    private var fftSetup: OpaquePointer?          // vDSP_DFT_Setup
    private var fftMagnitudes: [Float]
    private var hannWindow: [Float]
    private var tapBuffer: [Float]
    private let tapLock = NSLock()
    
    // ─────────────────────────────────────────────
    // MARK: Private — Smoothing State
    // ─────────────────────────────────────────────
    
    private var smoothedBass: Float = 0
    private var smoothedMids: Float = 0
    private var smoothedTreble: Float = 0
    
    // ─────────────────────────────────────────────
    // MARK: Private — Display Link & Synth
    // ─────────────────────────────────────────────
    
    private var displayLink: CADisplayLink?
    private var audioFile: AVAudioFile?
    
    // ─────────────────────────────────────────────
    // MARK: Init / Deinit
    // ─────────────────────────────────────────────
    
    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.fftSize = configuration.fftSize
        let halfSize = fftSize / 2
        self.frequencyData  = [Float](repeating: 0, count: halfSize)
        self.fftMagnitudes  = [Float](repeating: 0, count: halfSize)
        self.tapBuffer      = [Float](repeating: 0, count: fftSize)
        self.hannWindow     = [Float](repeating: 0, count: fftSize)
        
        vDSP_hann_window(&hannWindow, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            vDSP_DFT_Direction.FORWARD
        )
        
        setupEngineGraph()
        startDisplayLink()
    }
    
    deinit {
        stop()
        if let s = fftSetup { vDSP_DFT_DestroySetup(s) }
    }
    
    // ─────────────────────────────────────────────
    // MARK: Engine Graph Setup
    // ─────────────────────────────────────────────
    
    private func setupEngineGraph() {
        // Attach nodes
        engine.attach(playerNode)
        engine.attach(analysisMixer)
        
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let monoFormat   = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        
        engine.connect(playerNode,    to: analysisMixer,      format: stereoFormat)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: stereoFormat)
        
        // Tap on main mixer for FFT (mono downmix)
        engine.mainMixerNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(fftSize * 4),
            format: monoFormat
        ) { [weak self] buffer, _ in
            self?.processTapBuffer(buffer)
        }
        
        do {
            try engine.start()
        } catch {
            print("[AudioAnalyzer] ⚠️ Engine failed to start: \(error.localizedDescription)")
        }
    }
    
    // ─────────────────────────────────────────────
    // MARK: Tap → FFT Pipeline
    // ─────────────────────────────────────────────
    
    /// Runs on the audio thread — copy samples, trigger FFT
    private func processTapBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let incoming = min(Int(buffer.frameLength), fftSize)
        
        tapLock.lock()
        for i in 0..<incoming { tapBuffer[i] = channelData[i] }
        if incoming < fftSize {
            for i in incoming..<fftSize { tapBuffer[i] = 0 }   // zero-pad
        }
        tapLock.unlock()
        
        performFFT()
    }
    
    /// vDSP DFT → magnitude spectrum → normalize to [0, 255]
    private func performFFT() {
        guard let setup = fftSetup else { return }
        
        tapLock.lock()
        var windowed = tapBuffer
        tapLock.unlock()
        
        // Hann windowing
        vDSP_vmul(windowed, 1, hannWindow, 1, &windowed, 1, vDSP_Length(fftSize))
        
        // DFT: real-only input → split into realIn / imagIn = 0
        let realIn  = windowed
        let imagIn  = [Float](repeating: 0, count: fftSize)
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)
        
        vDSP_DFT_Execute(setup, realIn, imagIn, &realOut, &imagOut)
        
        // Magnitude of positive frequencies (first half)
        let halfSize = fftSize / 2
        var magnitudes = [Float](repeating: 0, count: halfSize)
        for i in 0..<halfSize {
            magnitudes[i] = sqrt(realOut[i] * realOut[i] + imagOut[i] * imagOut[i])
        }
        
        // Normalize to [0, 255] — mirrors AnalyserNode byte output
        var maxMag: Float = 0
        vDSP_maxv(magnitudes, 1, &maxMag, vDSP_Length(halfSize))
        if maxMag > 0 {
            var scale = 255.0 / maxMag
            vDSP_vsmul(magnitudes, 1, &scale, &magnitudes, 1, vDSP_Length(halfSize))
        }
        
        fftMagnitudes = magnitudes
    }
    
    // ─────────────────────────────────────────────
    // MARK: Display Link — Main-Thread Analysis Loop
    // ─────────────────────────────────────────────
    
    private func startDisplayLink() {
        displayLink = CADisplayLink(target: self, selector: #selector(tick))
        displayLink?.add(to: .main, forMode: .common)
    }
    
    /// Called once per screen refresh (~60 fps). .
    @objc private func tick() {
        analyzeFrequencies()
        delegate?.audioAnalyzer(self, didUpdate: currentBands, frequencyData: frequencyData)
    }
    
    // ─────────────────────────────────────────────
    // MARK: Frequency Analysis
    // ─────────────────────────────────────────────
    
    private func analyzeFrequencies() {
        let cfg = configuration
        
        guard isPlaying, !fftMagnitudes.isEmpty else {
            // Smooth decay toward zero while paused  (smoothed += (0 - smoothed) * 0.1)
            smoothedBass   += (0 - smoothedBass)   * cfg.decayRate
            smoothedMids   += (0 - smoothedMids)   * cfg.decayRate
            smoothedTreble += (0 - smoothedTreble) * cfg.decayRate
            currentBands = AudioBandData(bass: smoothedBass, mids: smoothedMids, treble: smoothedTreble)
            return
        }
        
        let data = fftMagnitudes
        let count = data.count
        
        // ── Sub-band averaging ──────────────────────────────────────
        // accumulate freqData[i] for each range, then divide by range size
        
        var rawBass:   Float = 0
        var rawMids:   Float = 0
        var rawTreble: Float = 0
        
        for i in cfg.bassRange   where i < count { rawBass   += data[i] }
        for i in cfg.midsRange   where i < count { rawMids   += data[i] }
        for i in cfg.trebleRange where i < count { rawTreble += data[i] }
        
        rawBass   /= Float(cfg.bassRange.count)   * 255.0   // normalize → [0, 1]
        rawMids   /= Float(cfg.midsRange.count)   * 255.0
        rawTreble /= Float(cfg.trebleRange.count) * 255.0
        
        // ── Exponential punch scaling ───────────────────────────────
        // rawBass = Math.pow(rawBass, 1.4) etc.
        rawBass   = pow(rawBass,   1.4)
        rawMids   = pow(rawMids,   1.2)
        rawTreble = pow(rawTreble, 1.5)
        
        // ── Temporal lerp smoothing ─────────────────────────────────
        // smoothed += (raw - smoothed) * coefficient
        smoothedBass   += (rawBass   - smoothedBass)   * cfg.bassSmoothing
        smoothedMids   += (rawMids   - smoothedMids)   * cfg.midsSmoothing
        smoothedTreble += (rawTreble - smoothedTreble) * cfg.trebleSmoothing
        
        currentBands = AudioBandData(
            bass:   smoothedBass   * cfg.sensitivity,
            mids:   smoothedMids   * cfg.sensitivity,
            treble: smoothedTreble * cfg.sensitivity
        )
        
        frequencyData = data
    }
    
    private func setupMainMixerTap() {
        let mixer = engine.mainMixerNode
        mixer.removeTap(onBus: 0) // Clear old tap
        
        // Use the ACTUAL current format of the system instead of hardcoding 44,100 Hz.
        // This prevents the tap from failing when iOS switches between 44.1k and 48k.
        let format = mixer.outputFormat(forBus: 0)
        
        mixer.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize * 4), format: format) { [weak self] buffer, _ in
            self?.processTapBuffer(buffer)
        }
    }
    
    public func play() {
        guard !isPlaying else { return }
        
        // 1. Clean up Mic state (remove mic tap)
        engine.inputNode.removeTap(onBus: 0)
        
        // 2. Setup iOS Audio Session for File Playback
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        
        // 3. Attach tap to the file mixer and ensure engine is running
        setupMainMixerTap()
        if !engine.isRunning { try? engine.start() }
        
        isPlaying = true
        if !playerNode.isPlaying { playerNode.play() }
        
        // Restart the screen refresh loop
        if displayLink == nil { startDisplayLink() }
        delegate?.audioAnalyzer(self, didChangePlaybackState: true)
    }
    
    public func pause() {
        guard isPlaying else { return }
        isPlaying = false
        playerNode.pause()
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    public func stop() {
        isPlaying = false
        playerNode.stop()
        displayLink?.invalidate()
        displayLink = nil
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
    
    // ─────────────────────────────────────────────
    // MARK: File Loading
    // ─────────────────────────────────────────────
    
    /// Load an audio file from disk/bundle and schedule it for playback.
    public func loadAudioFile(url: URL) throws {
        isSynthMode = false
        playerNode.stop()
        
        audioFile = try AVAudioFile(forReading: url)
        guard let file = audioFile else { return }
        
        currentTrackName = url.deletingPathExtension().lastPathComponent
        
        // Schedule the entire file; looping can be added via a completion-handler re-schedule
        playerNode.scheduleFile(file, at: nil, completionHandler: nil)
        
        if isPlaying { playerNode.play() }
        
        delegate?.audioAnalyzer(self, didLoadTrack: currentTrackName)
    }
    
    /// Switch to uploaded-file mode (user must call loadAudioFile after)
    public func switchToFileMode() {
        guard isSynthMode else { return }
        isSynthMode = false
        currentTrackName = "No Uploaded Track"
        isPlaying = false
        delegate?.audioAnalyzer(self, didChangePlaybackState: false)
    }
}

