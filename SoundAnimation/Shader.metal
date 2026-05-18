#include <metal_stdlib>
using namespace metal;

// MARK: - Mathematical & Geometry Constants
constant float TwoPi = 2.0 * M_PI_F; // 2.0 * Pi
constant float BaseZOffset = 0.25; // Original Z space bounds (-0.25 to 0.25)
constant float ZNormalizationScale = 2.0;
constant float MinimumBumps = 1.0;

// MARK: - Standard Wobble Constants
constant float StandardTimeScale = 2.0;
constant float RidgeFreqMultiplier = 1.5;
constant float RidgeAmpMultiplier = 0.4;

// MARK: - Chaos Layer 1 Constants (Low Frequency, Large Amplitude)
constant float Chaos1TimeScale = 0.8;
constant float Chaos1FreqMultiplier = 0.7;
constant float Chaos1AmpMultiplier = 0.8;
constant float Chaos1ZPhase = 3.1;

// MARK: - Chaos Layer 2 Constants (Mid Frequency, Medium Amplitude)
constant float Chaos2TimeScale = 1.5;
constant float Chaos2FreqMultiplier = 1.3;
constant float Chaos2AmpMultiplier = 0.4;
constant float Chaos2ZPhase = 7.3;

// MARK: - Chaos Layer 3 Constants (High Frequency, Low Amplitude)
constant float Chaos3TimeScale = 2.5;
constant float Chaos3FreqMultiplier = 2.1;
constant float Chaos3AmpMultiplier = 0.15;
constant float Chaos3ZPhaseA = 11.7;
constant float Chaos3ThetaScaleB = 3.0;
constant float Chaos3ZPhaseB = 13.1;
constant float Chaos3ThetaScaleC = 19.0;

// MARK: - Fragment Appearance Constants
constant float ColorMixSpatialShift = 1.0; // Shifts X from [-1, 1] range
constant float ColorMixSpatialScale = 0.5; // Scales X to [0, 1] range

constant float LayerTypeSilk = 0.0;
constant float SilkAlpha = 0.008;
constant float WireAlpha = 0.05;


// MARK: - Data Structures
struct VertexIn {
    float3 position [[attribute(0)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 localPosition;
};

struct Uniforms {
    float4x4 modelViewProjectionMatrix;
    float time;
    float lengthWaveAmp;
    float lengthWaveFreq;
    float radialBumps;
    float tubeLength;
    float globalScale;

    float chaosComplexity;
    float chaosSpeed;
    float chaosLayerMix;
    
    float3 colorPrimary;
    float3 colorSecondary;
};

// MARK: - Vertex Shader (The High-Frequency Chaos Engine)
vertex VertexOut vertexMain(VertexIn in [[stage_in]],
                            constant Uniforms &uniforms [[buffer(1)]]) {
    VertexOut out;
    
    // 1. Get the original point and stretch its Z-axis length
    float3 pos = in.position;
    pos.z *= uniforms.tubeLength;
    
    // 2. Convert to Polar Coordinates
    float theta = atan2(pos.y, pos.x);
    float baseRadius = length(pos.xy);
    
    // --- SEAM FIX 1: CYCLIC Z ---
    float zNormalized = (in.position.z + BaseZOffset) * ZNormalizationScale;
    float cyclicZ = cos(zNormalized * TwoPi);

    // --- SEAM FIX 2: INTEGER THETA LOOP ---
    float baseRadialInt = round(uniforms.radialBumps);
    if (baseRadialInt < MinimumBumps) baseRadialInt = MinimumBumps;
    
    // 3. THE ORGANIC CHAOS MATH
    // State 1: Standard, Uniform Wobble
    float baseBulgeFreq = uniforms.lengthWaveFreq;
    float baseBulgeAmp = uniforms.lengthWaveAmp;
    float wobbleBulge = sin(cyclicZ * baseBulgeFreq - uniforms.time * StandardTimeScale) * baseBulgeAmp;
    
    float baseRidgeFreq = uniforms.lengthWaveFreq * RidgeFreqMultiplier;
    float baseRidgeAmp = uniforms.lengthWaveAmp * RidgeAmpMultiplier;
    float wobbleRidges = cos(theta * baseRadialInt + cyclicZ * baseRidgeFreq + uniforms.time) * baseRidgeAmp;
    float standardWobble = wobbleBulge + wobbleRidges;

    // State 2: Layered Organic Chaos
    float globalComplexityFactor = uniforms.chaosComplexity;
    float globalSpeedFactor = uniforms.chaosSpeed;
    
    // --- Turbulence Layer 1 ---
    float t1 = (uniforms.time * Chaos1TimeScale * globalSpeedFactor);
    float f1 = round(uniforms.radialBumps * Chaos1FreqMultiplier * globalComplexityFactor);
    if (f1 < MinimumBumps) f1 = MinimumBumps;
    float chaos1Amp = uniforms.lengthWaveAmp * Chaos1AmpMultiplier;
    float chaos1 = sin(theta * f1 + cyclicZ * Chaos1ZPhase + t1) * chaos1Amp;
    
    // --- Turbulence Layer 2 ---
    float t2 = (uniforms.time * Chaos2TimeScale * globalSpeedFactor);
    float f2 = round(uniforms.radialBumps * Chaos2FreqMultiplier * globalComplexityFactor);
    if (f2 < MinimumBumps) f2 = MinimumBumps;
    float chaos2Amp = uniforms.lengthWaveAmp * Chaos2AmpMultiplier;
    float chaos2 = cos(theta * f2 - cyclicZ * Chaos2ZPhase - t2) * chaos2Amp;
    
    // --- Turbulence Layer 3 ---
    float t3 = (uniforms.time * Chaos3TimeScale * globalSpeedFactor);
    float f3 = round(uniforms.radialBumps * Chaos3FreqMultiplier * globalComplexityFactor);
    if (f3 < MinimumBumps) f3 = MinimumBumps;
    float chaos3Amp = uniforms.lengthWaveAmp * Chaos3AmpMultiplier;
    
    float chaos3 = sin(theta * f3 + cyclicZ * Chaos3ZPhaseA + t3) *
                   cos(theta * Chaos3ThetaScaleB + cyclicZ * Chaos3ZPhaseB - t2) *
                   sin(theta * Chaos3ThetaScaleC - t3) * chaos3Amp;
                    
    float totalChaos = chaos1 + chaos2 + chaos3;

    // The Master Mix
    float combinedWobble = mix(standardWobble, totalChaos, uniforms.chaosLayerMix);
                        
    // 4. Apply the dynamic distortion
    float newRadius = baseRadius + combinedWobble;
    pos.x = newRadius * cos(theta);
    pos.y = newRadius * sin(theta);
    
    // 5. GLOBAL SCALE
    pos *= uniforms.globalScale;
    
    // 6. Project to the screen
    // Note: 1.0 represents the standard W component for 3D point projection
    out.position = uniforms.modelViewProjectionMatrix * float4(pos, 1.0);
    out.localPosition = pos;
    
    return out;
}

// MARK: - Fragment Shader (Dual Buffer Layout Selector)
fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             constant Uniforms &uniforms [[buffer(1)]],
                             constant float &layerType   [[buffer(2)]]) {
    
    // Soft Pastel Gradients
    float mixFactor = (in.localPosition.x + ColorMixSpatialShift) * ColorMixSpatialScale;
    float3 baseColor = mix(uniforms.colorPrimary, uniforms.colorSecondary, mixFactor);

    if (layerType == LayerTypeSilk) {
        // --- SILK LAYER SETTINGS ---
        return float4(baseColor, SilkAlpha);
    } else {
        // --- RING LINES LAYER SETTINGS ---
        return float4(baseColor, WireAlpha);
    }
}
