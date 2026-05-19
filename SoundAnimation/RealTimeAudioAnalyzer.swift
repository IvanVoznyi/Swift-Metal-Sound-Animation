// MARK: - RealTimeAudioAnalyzer (Fixed)
import SwiftUI
import Combine

public final class RealTimeAudioAnalyzer: ObservableObject, AudioAnalyzerDelegate {
    
    @Published public var bassEnergy: Float = 0.0
    @Published public var midEnergy: Float = 0.0
    @Published public var trebleEnergy: Float = 0.0
    
    @Published public var isPlayingFile: Bool = false
    @Published public var isMicrophoneActive: Bool = false
    @Published public var currentFileName: String = "No Uploaded Track"
    
    private let analyzer = AudioAnalyzer()
    private var currentMode: Mode = .idle
    
    private enum Mode {
        case idle
        case filePlayback
        case microphone
    }
    
    public init() {
        analyzer.delegate = self
    }
    
    // MARK: - File Playback Intents
    
    public func loadAudioFile(url: URL) {
        // Complete stop of any current activity
        stopAllAudio()
        
        do {
            try analyzer.loadAudioFile(url: url)
            currentMode = .filePlayback
        } catch {
            print("Failed to load audio file: \(error)")
            currentMode = .idle
        }
    }
    
    public func playAudioFile() {
        // If microphone is active, stop it first
        if currentMode == .microphone {
            stopMicrophone()
        }
        
        // Ensure we're in file playback mode
        if currentMode != .filePlayback {
            // Need to load a file first
            guard currentFileName != "No Uploaded Track" else {
                print("No audio file loaded")
                return
            }
        }
        
        analyzer.play()
        currentMode = .filePlayback
    }
    
    public func pauseAudioFile() {
        guard currentMode == .filePlayback else { return }
        analyzer.pause()
    }
    
    public func stopAudioFile() {
        guard currentMode == .filePlayback else { return }
        analyzer.stop()
        currentMode = .idle
    }
    
    // MARK: - Microphone Intents
    
    public func startMicrophone() {
        // Stop any file playback first
        if currentMode == .filePlayback {
            stopAudioFile()
        }
        
        // Start microphone
        analyzer.startMicrophone()
        currentMode = .microphone
        isMicrophoneActive = true
    }
    
    public func stopMicrophone() {
        guard currentMode == .microphone else { return }
        analyzer.stopMicrophone()
        currentMode = .idle
        isMicrophoneActive = false
    }
    
    // MARK: - Universal Stop
    
    public func stopAllAudio() {
        switch currentMode {
        case .filePlayback:
            analyzer.stop()
        case .microphone:
            analyzer.stopMicrophone()
        case .idle:
            break
        }
        currentMode = .idle
        isMicrophoneActive = false
        isPlayingFile = false
    }
    
    // MARK: - Switch Between Modes
    
    public func switchToFilePlayback(url: URL) {
        stopAllAudio()
        loadAudioFile(url: url)
        playAudioFile()
    }
    
    public func switchToMicrophone() {
        stopAllAudio()
        startMicrophone()
    }
    
    // MARK: - AudioAnalyzerDelegate
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, frequencyData: [Float]) {
        DispatchQueue.main.async {
            self.bassEnergy = bands.bass
            self.midEnergy = bands.mids
            self.trebleEnergy = bands.treble
        }
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool) {
        DispatchQueue.main.async {
            // Update state based on current mode
            switch self.currentMode {
            case .filePlayback:
                self.isPlayingFile = isPlaying
                self.isMicrophoneActive = false
            case .microphone:
                self.isMicrophoneActive = isPlaying
                self.isPlayingFile = false
            case .idle:
                self.isPlayingFile = false
                self.isMicrophoneActive = false
            }
        }
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String) {
        DispatchQueue.main.async {
            self.currentFileName = name
        }
    }
}
