#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 localPosition;
    float waveIntensity; // <-- ADD THIS LINE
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
    
    // 1. Get the original point and stretch its Z-axis length
    float3 pos = in.position;
    pos.z *= uniforms.tubeLength;
    
    // 2. Convert to Polar Coordinates
    float theta = atan2(pos.y, pos.x);
    float baseRadius = length(pos.xy);
    
    // --- SEAM FIX 1: CYCLIC Z ---
    // Your Swift code generates a cylinder with length 0.5 (Z goes from -0.25 to 0.25).
    // We normalize this to a 0.0 to 1.0 range, then wrap it in a cosine wave so
    // the front and back edges of the cylinder match perfectly.
    float zNormalized = (in.position.z + 0.25) * 2.0;
    float cyclicZ = cos(zNormalized * 2.0 * 3.14159265);

    // --- SEAM FIX 2: INTEGER THETA LOOP ---
    // Every frequency multiplier attached to 'theta' MUST be an integer.
    float baseRadialInt = round(uniforms.radialBumps);
    if (baseRadialInt < 1.0) baseRadialInt = 1.0;
    
    // 3. THE ORGANIC CHAOS MATH
    // State 1: Standard, Uniform Wobble
    float baseBulgeFreq = uniforms.lengthWaveFreq;
    float baseBulgeAmp = uniforms.lengthWaveAmp;
    float wobbleBulge = sin(cyclicZ * baseBulgeFreq - uniforms.time * 2.0) * baseBulgeAmp;
    
    float baseRidgeFreq = uniforms.lengthWaveFreq * 1.5;
    float baseRidgeAmp = uniforms.lengthWaveAmp * 0.4;
    float wobbleRidges = cos(theta * baseRadialInt + cyclicZ * baseRidgeFreq + uniforms.time) * baseRidgeAmp;
    float standardWobble = wobbleBulge + wobbleRidges;

    // State 2: Layered Organic Chaos
    float globalComplexityFactor = uniforms.chaosComplexity;
    float globalSpeedFactor = uniforms.chaosSpeed;
    
    // --- Turbulence Layer 1 ---
    float t1 = (uniforms.time * 0.8 * globalSpeedFactor);
    float f1 = round(uniforms.radialBumps * 0.7 * globalComplexityFactor);
    if (f1 < 1.0) f1 = 1.0;
    float chaos1Amp = uniforms.lengthWaveAmp * 0.8;
    float chaos1 = sin(theta * f1 + cyclicZ * 3.1 + t1) * chaos1Amp;
    
    // --- Turbulence Layer 2 ---
    float t2 = (uniforms.time * 1.5 * globalSpeedFactor);
    float f2 = round(uniforms.radialBumps * 1.3 * globalComplexityFactor);
    if (f2 < 1.0) f2 = 1.0;
    float chaos2Amp = uniforms.lengthWaveAmp * 0.4;
    float chaos2 = cos(theta * f2 - cyclicZ * 7.3 - t2) * chaos2Amp;
    
    // --- Turbulence Layer 3 ---
    float t3 = (uniforms.time * 2.5 * globalSpeedFactor);
    float f3 = round(uniforms.radialBumps * 2.1 * globalComplexityFactor);
    if (f3 < 1.0) f3 = 1.0;
    float chaos3Amp = uniforms.lengthWaveAmp * 0.15;
    
    // Note: The hardcoded multipliers inside this function (3.0, 19.0) are also integers now.
    float chaos3 = sin(theta * f3 + cyclicZ * 11.7 + t3) * cos(theta * 3.0 + cyclicZ * 13.1 - t2) * sin(theta * 19.0 - t3) * chaos3Amp;
                   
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
    out.position = uniforms.modelViewProjectionMatrix * float4(pos, 1.0);
    out.localPosition = pos;
    
    out.waveIntensity = combinedWobble;
    
    return out;
}

// MARK: - Fragment Shader (Dual Buffer Layout Selector)
fragment float4 fragmentMain(VertexOut in [[stage_in]],
                             constant Uniforms &uniforms [[buffer(1)]],
                             constant float &layerType   [[buffer(2)]]) {
    
    // Soft Pastel Gradients
    float3 softLavender = float3(0.7, 0.6, 1.0);
    float3 softPeach = float3(1.0, 0.8, 0.7);
    float mixFactor = (in.localPosition.x + 1.0) * 0.5;
    float3 baseColor = mix(softLavender, softPeach, mixFactor);
    
    if (layerType == 0.0) {
        // --- SILK LAYER SETTINGS ---
        // Give the background solid mesh an incredibly soft, faint opacity sheet
        float silkAlpha = 0.008;
        return float4(baseColor, silkAlpha);
        
    } else {
        // --- RING LINES LAYER SETTINGS ---
        // Give the individual 2350 x 1450 strands a slightly higher,
        // distinct alpha so they act like sharp fibers on top of the silk fog
        float wireAlpha = 0.03;
        return float4(baseColor, wireAlpha);
    }
}
