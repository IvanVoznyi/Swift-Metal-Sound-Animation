import SwiftUI
import AVFAudio
import UniformTypeIdentifiers

struct ChaosEngineVisualizerView: View {
    @StateObject private var audioAnalyzer = RealTimeAudioAnalyzer()
    
    @State private var isMicActive = false
    @State private var sensitivity: Float = 0.15
    @State private var isFileImporterPresented = false
    
    // Configuration Bindings
    @State private var waveAmp: Float = 0.115
    @State private var waveFreq: Float = 6.83
    @State private var radialBumps: Float = 4.0
    @State private var tubeLength: Float = 0.5
    @State private var globalScale: Float = 1.2
    @State private var chaosComplexity: Float = 1.32
    @State private var chaosSpeed: Float = 1.0
    @State private var chaosLayerMix: Float = 0.36
    
    @State private var isHideControl: Bool = true
    
    /// Drums: Driven strictly by 'Flux' (transient hits) to ignore sustained basslines.
    private var derivedDrums: Float {
        return min(audioAnalyzer.state.drumEnvelope, 1.0)
    }
    
    /// Bass: Squared curve to expand dynamic range.
    private var derivedBass: Float {
        let raw = audioAnalyzer.state.bass.level
        return min(raw * raw, 1.0)
    }
    
    /// Mids: Boosted because mids naturally have less raw energy in a mix than bass.
    private var derivedMids: Float {
        let guitar = audioAnalyzer.state.guitar.level * 0.6
        let vocals = audioAnalyzer.state.vocals.level * 0.4
        return min((guitar + vocals) * 1.4, 1.0)
    }
    
    /// Treble: Boosted heavily + spectral shimmer.
    private var derivedTreble: Float {
        let hiHat    = audioAnalyzer.state.hiHat.level * 0.7
        let shimmer  = audioAnalyzer.state.spectralCentroid * 0.5
        return min((hiHat + shimmer) * 1.6, 1.0)
    }
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MetalTubeView(
                waveAmp: waveAmp,
                waveFreq: waveFreq,
                radialBumps: radialBumps,
                tubeLength: tubeLength,
                globalScale: globalScale,
                chaosComplexity: chaosComplexity,
                chaosSpeed: chaosSpeed,
                chaosLayerMix: chaosLayerMix,
                audioSensitivity: sensitivity,
                bassEnergy:       derivedBass,
                midEnergy:        derivedMids,
                trebleEnergy:     derivedTreble,
                drumsEnergy:      derivedDrums
            )
            .ignoresSafeArea()
            
            // Floating Glassmorphism Deck
            VStack {
                HStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading) {
                            Text("CHAOS ENGINE")
                                .font(.system(size: 16, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                            Text("SWIFT METAL AUDIO DYNAMICS")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.gray)
                        }
                        .onTapGesture {
                            isHideControl.toggle()
                        }
                        
                        if !isHideControl {
                            controlPanel
                        }
                    }
                    .padding(18)
                    .frame(width: 300, height: isHideControl ? 50 : 500)
                    .background(Color.black.opacity(0.75).blur(radius: 0.5))
                    .cornerRadius(24)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
                    .padding()
                }
                Spacer()
            }
            .fileImporter(isPresented: $isFileImporterPresented, allowedContentTypes: [.audio]) { result in
                switch result {
                case .success(let url):
                    if url.startAccessingSecurityScopedResource() {
                        // Switch to file mode
                        if isMicActive {
                            isMicActive = false
                        }
                        audioAnalyzer.switchToFilePlayback(url: url)
                        url.stopAccessingSecurityScopedResource()
                    }
                case .failure(let error):
                    print("File selection failed: \(error.localizedDescription)")
                }
            }
            .allowsHitTesting(true)
        }
        .onDisappear {
            // Clean up when view disappears
            audioAnalyzer.stopAllAudio()
        }
    }
    
    private func customSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.cyan)
            }
            Slider(value: value, in: range)
                .accentColor(.blue)
        }
    }
    
    @ViewBuilder
    private var controlPanel: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Color.white.opacity(0.1))
            .frame(height: 1)
        
        // AUDIO FILE UPLOAD CONTROLS
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AUDIO TRACK")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.cyan)
                Spacer()
                Button(action: { isFileImporterPresented = true }) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14))
                        .foregroundColor(.blue)
                }
            }
            
            HStack(spacing: 12) {
                Button(action: {
                    if audioAnalyzer.state.isPlayingFile {
                        audioAnalyzer.pauseAudioFile()
                    } else {
                        if isMicActive { isMicActive = false }
                        audioAnalyzer.playAudioFile()
                    }
                }) {
                    Image(systemName: audioAnalyzer.state.isPlayingFile ? "pause.fill" : "play.fill")
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.blue.opacity(0.8))
                        .cornerRadius(6)
                }
                
                Text(audioAnalyzer.state.currentFileName)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        
        RoundedRectangle(cornerRadius: 1)
            .fill(Color.white.opacity(0.1))
            .frame(height: 1)
        
        // REAL-TIME MICROPHONE CONTROLS
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MIC INPUT ACTIVE")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.cyan)
                Spacer()
                Toggle("", isOn: $isMicActive)
                    .labelsHidden()
                    .toggleStyle(SwitchToggleStyle(tint: .blue))
                    .onChange(of: isMicActive) { _, active in
                        if active {
                            audioAnalyzer.switchToMicrophone()
                            sensitivity = 1.1
                        } else {
                            audioAnalyzer.stopMicrophone()
                            sensitivity = 0.1
                        }
                    }
            }
            
            VStack(alignment: .leading) {
                HStack {
                    Text("SENSITIVITY")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.gray)
                    Spacer()
                    Text("\(sensitivity, specifier: "%.2f")x")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.cyan)
                }
                Slider(value: $sensitivity, in: 0.0...3.0, step: 0.05)
                    .accentColor(.cyan)
            }
        }
        
        // SIMPLIFIED REAL-TIME VISUAL FREQUENCY BANDS
        HStack(spacing: 3) {
            let bassHeight = CGFloat(max(4.0, CGFloat(derivedBass) * 80.0))
            let midHeight = CGFloat(max(4.0, CGFloat(derivedMids) * 100.0))
            let trebleHeight = CGFloat(max(4.0, CGFloat(derivedTreble) * 140.0))
            
            RoundedRectangle(cornerRadius: 3).fill(Color.red)
                .frame(width: 25, height: bassHeight)
            
            RoundedRectangle(cornerRadius: 3).fill(Color.purple)
                .frame(width: 25, height: midHeight)
            
            RoundedRectangle(cornerRadius: 3).fill(Color.cyan)
                .frame(width: 25, height: trebleHeight)
        }
        .frame(height: 35, alignment: .bottom)
        
        RoundedRectangle(cornerRadius: 1)
            .fill(Color.white.opacity(0.1))
            .frame(height: 1)
        
        // PARAMETERS SLIDERS BLOCK
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                customSlider(title: "WAVE AMP", value: $waveAmp, range: 0.0...0.5, format: "%.3f")
                customSlider(title: "WAVE FREQ", value: $waveFreq, range: 1.0...25.0, format: "%.2f")
                customSlider(title: "RADIAL BUMPS", value: $radialBumps, range: 1.0...24.0, format: "%.0f")
                customSlider(title: "CHAOS MIX", value: $chaosLayerMix, range: 0.0...1.0, format: "%.2f")
                customSlider(title: "COMPLEXITY", value: $chaosComplexity, range: 0.1...5.0, format: "%.2f")
                customSlider(title: "CHAOS SPEED", value: $chaosSpeed, range: 0.0...3.0, format: "%.2f")
            }
        }
    }
}

#Preview {
    ChaosEngineVisualizerView()
}
