#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 localPosition;
};

// Expanded Uniforms to match the Swift controls
struct Uniforms {
    float4x4 modelViewProjectionMatrix;
    float time;
    float lengthWaveAmp;
    float lengthWaveFreq;
    float radialBumps;
    float tubeLength;
    float globalScale;
    
    // NEW: We expanded these for the organic chaos math
    // chaosComplexity: 1.0 to 10.0 (default 1.0)
    // chaosSpeed: 1.0 to 5.0 (default 1.0)
    // chaosLayerMix: 0.0 to 1.0 (default 0.0)
    float chaosComplexity;
    float chaosSpeed;
    float chaosLayerMix;
};

// MARK: - Vertex Shader (The High-Frequency Chaos Engine)
vertex VertexOut vertexMain(VertexIn in [[stage_in]],
                            constant Uniforms &uniforms [[buffer(1)]]) {
    VertexOut out;
    
    // 1. Get the original point and stretch its Z-axis length!
    float3 pos = in.position;
    pos.z *= uniforms.tubeLength;
    
    // 2. Convert to Polar Coordinates
    float theta = atan2(pos.y, pos.x);
    float baseRadius = length(pos.xy);
    
    // 3. THE ORGANIC CHAOS MATH
    // We stack multiple high-frequency layers based on prime numbers
    // to create a non-repeating, complex mesh of fibers.
    
    // State 1: Standard, Uniform Wobble (Low complexity)
    float baseBulgeFreq = uniforms.lengthWaveFreq;
    float baseBulgeAmp = uniforms.lengthWaveAmp;
    float wobbleBulge = sin(pos.z * baseBulgeFreq - uniforms.time * 2.0) * baseBulgeAmp;
    
    float baseRidgeFreq = uniforms.lengthWaveFreq * 1.5;
    float baseRidgeAmp = uniforms.lengthWaveAmp * 0.4;
    float wobbleRidges = cos(theta * uniforms.radialBumps + pos.z * baseRidgeFreq + uniforms.time) * baseRidgeAmp;
    float standardWobble = wobbleBulge + wobbleRidges;

    // State 2: Layered Organic Chaos (High complexity)
    // We use your sliders to modulate the frequencies and speed globally.
    float globalComplexityFactor = uniforms.chaosComplexity;
    float globalSpeedFactor = uniforms.chaosSpeed;
    
    // --- Turbulence Layer 1: Slow, big, twisted ridges ---
    float t1 = (uniforms.time * 0.8 * globalSpeedFactor);
    float f1 = (uniforms.radialBumps * 0.7 * globalComplexityFactor);
    float chaos1Amp = uniforms.lengthWaveAmp * 0.8;
    float chaos1 = sin(theta * f1 + pos.z * 3.1 + t1) * chaos1Amp;
    
    // --- Turbulence Layer 2: Fast, tight ripples ---
    float t2 = (uniforms.time * 1.5 * globalSpeedFactor);
    float f2 = (uniforms.radialBumps * 1.3 * globalComplexityFactor);
    float chaos2Amp = uniforms.lengthWaveAmp * 0.4;
    float chaos2 = cos(theta * f2 - pos.z * 7.3 - t2) * chaos2Amp;
    
    // --- Turbulence Layer 3: The chaotic fibers (highest complexity) ---
    float t3 = (uniforms.time * 2.5 * globalSpeedFactor);
    float f3 = (uniforms.radialBumps * 2.1 * globalComplexityFactor);
    float chaos3Amp = uniforms.lengthWaveAmp * 0.15;
    // We blend multiple prime-number frequencies together for the chaos
    float chaos3 = sin(theta * f3 + pos.z * 11.7 + t3) * cos(theta * 3.1 + pos.z * 13.1 - t2) *
                   sin(theta * 19.3 - t3) * chaos3Amp;
                   
    // Stack the layers together
    float totalChaos = chaos1 + chaos2 + chaos3;

    // --- The Master Mix: Smoothly blend from standard to organic chaotic state ---
    // You can move the 'chaosLayerMix' slider from 0.0 to 1.0 to find the perfect mix
    float combinedWobble = mix(standardWobble, totalChaos, uniforms.chaosLayerMix);
                   
    // 4. Apply the dynamic distortion
    float newRadius = baseRadius + combinedWobble;
    pos.x = newRadius * cos(theta);
    pos.y = newRadius * sin(theta);
    
    // 5. GLOBAL SCALE: Shrink or grow the entire object
    pos *= uniforms.globalScale;
    
    // 6. Project to the screen
    out.position = uniforms.modelViewProjectionMatrix * float4(pos, 1.0);
    out.localPosition = pos;
    
    return out;
}

// MARK: - Fragment Shader
fragment float4 fragmentMain(VertexOut in [[stage_in]]) {
    float3 deepPurple = float3(0.5, 0.1, 1.0);
    float3 brightPeach = float3(1.0, 0.6, 0.3);
    
    float mixFactor = (in.localPosition.x + 1.0) * 0.5;
    float3 wireColor = mix(deepPurple, brightPeach, mixFactor);
    
    return float4(wireColor, 1.0);
}
