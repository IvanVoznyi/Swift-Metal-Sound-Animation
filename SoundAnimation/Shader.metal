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
    float3 vertexPosition = in.position;
    vertexPosition.z *= uniforms.tubeLength;
    
    // 2. Convert to Polar Coordinates
    float polarAngle = atan2(vertexPosition.y, vertexPosition.x);
    float initialRadius = length(vertexPosition.xy);
    
    // --- SEAM FIX 1: CYCLIC Z ---
    // Maps the Z-space to a seamless cosine wave so the front and back of the tube connect perfectly.
    float normalizedZ = (in.position.z + BaseZOffset) * ZNormalizationScale;
    float seamlessZ = cos(normalizedZ * TwoPi);

    // --- SEAM FIX 2: INTEGER THETA LOOP ---
    float discreteRadialBumps = round(uniforms.radialBumps);
    if (discreteRadialBumps < MinimumBumps) discreteRadialBumps = MinimumBumps;
    
    // 3. THE ORGANIC CHAOS MATH
    
    // State 1: Standard, Structured Geometric Distortion
    float bulgeFrequency = uniforms.lengthWaveFreq;
    float bulgeAmplitude = uniforms.lengthWaveAmp;
    float bulgeDistortion = sin(seamlessZ * bulgeFrequency - uniforms.time * StandardTimeScale) * bulgeAmplitude;
    
    float ridgeFrequency = uniforms.lengthWaveFreq * RidgeFreqMultiplier;
    float ridgeAmplitude = uniforms.lengthWaveAmp * RidgeAmpMultiplier;
    float ridgeDistortion = cos(polarAngle * discreteRadialBumps + seamlessZ * ridgeFrequency + uniforms.time) * ridgeAmplitude;
    
    float structuredDisplacement = bulgeDistortion + ridgeDistortion;

    // State 2: Layered Organic Turbulence
    float globalComplexity = uniforms.chaosComplexity;
    float globalSpeed = uniforms.chaosSpeed;
    
    // --- Turbulence Layer 1 (Low Frequency, Large Wave) ---
    float layer1Time = (uniforms.time * Chaos1TimeScale * globalSpeed);
    float layer1Frequency = round(uniforms.radialBumps * Chaos1FreqMultiplier * globalComplexity);
    if (layer1Frequency < MinimumBumps) layer1Frequency = MinimumBumps;
    
    float layer1Amplitude = uniforms.lengthWaveAmp * Chaos1AmpMultiplier;
    float turbulenceLayer1 = sin(polarAngle * layer1Frequency + seamlessZ * Chaos1ZPhase + layer1Time) * layer1Amplitude;
    
    // --- Turbulence Layer 2 (Mid Frequency, Medium Wave) ---
    float layer2Time = (uniforms.time * Chaos2TimeScale * globalSpeed);
    float layer2Frequency = round(uniforms.radialBumps * Chaos2FreqMultiplier * globalComplexity);
    if (layer2Frequency < MinimumBumps) layer2Frequency = MinimumBumps;
    
    float layer2Amplitude = uniforms.lengthWaveAmp * Chaos2AmpMultiplier;
    float turbulenceLayer2 = cos(polarAngle * layer2Frequency - seamlessZ * Chaos2ZPhase - layer2Time) * layer2Amplitude;
    
    // --- Turbulence Layer 3 (High Frequency, Micro Detail) ---
    float layer3Time = (uniforms.time * Chaos3TimeScale * globalSpeed);
    float layer3Frequency = round(uniforms.radialBumps * Chaos3FreqMultiplier * globalComplexity);
    if (layer3Frequency < MinimumBumps) layer3Frequency = MinimumBumps;
    
    float layer3Amplitude = uniforms.lengthWaveAmp * Chaos3AmpMultiplier;
    
    float turbulenceLayer3 = sin(polarAngle * layer3Frequency + seamlessZ * Chaos3ZPhaseA + layer3Time) *
                             cos(polarAngle * Chaos3ThetaScaleB + seamlessZ * Chaos3ZPhaseB - layer2Time) *
                             sin(polarAngle * Chaos3ThetaScaleC - layer3Time) * layer3Amplitude;
                    
    float totalTurbulence = turbulenceLayer1 + turbulenceLayer2 + turbulenceLayer3;

    // The Master Mix
    float finalDisplacement = mix(structuredDisplacement, totalTurbulence, uniforms.chaosLayerMix);
                        
    // 4. Apply the dynamic displacement to the geometry
    float displacedRadius = initialRadius + finalDisplacement;
    vertexPosition.x = displacedRadius * cos(polarAngle);
    vertexPosition.y = displacedRadius * sin(polarAngle);
    
    // 5. GLOBAL SCALE
    vertexPosition *= uniforms.globalScale;
    
    // 6. Project to the screen
    // Note: 1.0 represents the standard W component for 3D point projection
    out.position = uniforms.modelViewProjectionMatrix * float4(vertexPosition, 1.0);
    out.localPosition = vertexPosition;
    
    return out;
}

// MARK: - Fragment Shader (Dual Buffer Layout Selector)
fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             constant Uniforms &uniforms [[buffer(1)]],
                             constant float &layerType   [[buffer(2)]]) {
    
    // Soft Pastel Gradients
    float gradientBlendFactor = (in.localPosition.x + ColorMixSpatialShift) * ColorMixSpatialScale;
    float3 blendedBaseColor = mix(uniforms.colorPrimary, uniforms.colorSecondary, gradientBlendFactor);

    if (layerType == LayerTypeSilk) {
        // --- SILK LAYER SETTINGS ---
        return float4(blendedBaseColor, SilkAlpha);
    } else {
        // --- RING LINES LAYER SETTINGS ---
        return float4(blendedBaseColor, WireAlpha);
    }
}
