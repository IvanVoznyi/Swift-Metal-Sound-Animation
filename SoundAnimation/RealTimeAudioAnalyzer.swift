import SwiftUI
import Combine

public final class RealTimeAudioAnalyzer: ObservableObject, AudioAnalyzerDelegate {
    
    // MARK: - Published Visual Data
    @Published public var drumEnergy: Float = 0.0
    @Published public var bassEnergy: Float = 0.0
    @Published public var midEnergy: Float = 0.0
    @Published public var trebleEnergy: Float = 0.0
    
    // Pro-Level Data Outputs
    @Published public var spectrumData: [Float] = [] // Raw 128-bin FFT output
    @Published public var eqBands: [Float] = []      // 16-Band averaged Equalizer
    
    @Published public var currentFileName: String = "No Uploaded Track"
    
    // MARK: - State Management (Single Source of Truth)
    @Published public var activeMode: Mode = .idle
    
    public enum Mode {
        case idle
        case filePlayback
        case microphone
    }
    
    // Computed Properties for Backward Compatibility
    public var isPlayingFile: Bool { activeMode == .filePlayback }
    public var isMicrophoneActive: Bool { activeMode == .microphone }
    
    // MARK: - Private Properties
    private let analyzer = AudioAnalyzer()
    private var targetMode: Mode = .idle
    
    // MARK: - Init
    public init() {
        analyzer.delegate = self
    }
    
    // MARK: - File Playback Intents
    public func loadAudioFile(url: URL) {
        stopAllAudio()
        do {
            try analyzer.loadAudioFile(url: url)
            targetMode = .filePlayback
        } catch {
            print("Failed to load audio file: \(error)")
            targetMode = .idle
            DispatchQueue.main.async { self.activeMode = .idle }
        }
    }
    
    public func playAudioFile() {
        guard currentFileName != "No Uploaded Track" else { return }
        if activeMode == .microphone { stopMicrophone() }
        
        targetMode = .filePlayback
        analyzer.play()
    }
    
    public func pauseAudioFile() {
        guard activeMode == .filePlayback else { return }
        analyzer.pause()
    }
    
    public func stopAudioFile() {
        guard activeMode == .filePlayback else { return }
        analyzer.stop()
    }
    
    // MARK: - Microphone Intents
    public func startMicrophone() {
        if activeMode == .filePlayback { stopAudioFile() }
        targetMode = .microphone
        analyzer.startMicrophone()
    }
    
    public func stopMicrophone() {
        guard activeMode == .microphone else { return }
        analyzer.stopMicrophone()
    }
    
    // MARK: - Universal Routing
    public func stopAllAudio() {
        switch activeMode {
        case .filePlayback:
            analyzer.stop()
        case .microphone:
            analyzer.stopMicrophone()
        case .idle:
            break
        }
        targetMode = .idle
    }
    
    public func switchToFilePlayback(url: URL) {
        loadAudioFile(url: url)
        playAudioFile()
    }
    
    public func switchToMicrophone() {
        startMicrophone()
    }
    
    // MARK: - AudioAnalyzerDelegate
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, spectrum: [Float], eqBands: [Float]) {
        DispatchQueue.main.async {
            self.drumEnergy = bands.drums
            self.bassEnergy = bands.bass
            self.midEnergy = bands.mids
            self.trebleEnergy = bands.treble
            self.spectrumData = spectrum
            self.eqBands = eqBands
        }
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool) {
        DispatchQueue.main.async {
            if isPlaying {
                self.activeMode = self.targetMode
            } else {
                self.activeMode = .idle
                
                self.drumEnergy = 0.0
                self.bassEnergy = 0.0
                self.midEnergy = 0.0
                self.trebleEnergy = 0.0
                self.spectrumData = []
                self.eqBands = []
            }
        }
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String) {
        DispatchQueue.main.async {
            self.currentFileName = name
        }
    }
}
