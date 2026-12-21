#include <metal_stdlib>
using namespace metal;

// Project a twisting strip into the illustration's bounds. At each fold the two edges trade places.
[[ stitchable ]] half4 soundRibbon(float2 position, half4 source, float4 bounds, float dark) {
    float2 uv = (position - bounds.xy) / bounds.zw;
    float x = uv.x;
    float twist = 6.7 * x - 0.68;
    float center = 0.5 + 0.196 * sin(7.85 * x - 0.35) + 0.052 * sin(13.0 * x + 0.9);
    float width = 0.275 * cos(twist) * (0.72 + 0.28 * sin(M_PI_F * x));
    float dist = uv.y - center;
    float halfWidth = sqrt(width * width + 0.00055);
    float v = dist / halfWidth;
    float side = clamp(v, -1.0, 1.0) * width / halfWidth;
    float edge = 1.0 - smoothstep(0.81, 1.0, abs(v));
    float fade = smoothstep(0.0, 0.14, x) * smoothstep(0.0, 0.14, 1.0 - x);

    float u = x + 0.065 * side + 0.03 * sin(twist);
    float3 color = mix(float3(0.19, 0.26, 1.0), float3(0.63, 0.19, 0.99), smoothstep(0.04, 0.34, u));
    color = mix(color, float3(1.0, 0.14, 0.44), smoothstep(0.27, 0.54, u));
    color = mix(color, float3(1.0, 0.34, 0.055), smoothstep(0.47, 0.72, u));
    color = mix(color, float3(1.0, 0.76, 0.19), smoothstep(0.68, 0.98, u));

    float facing = cos(twist + 0.28 * side);
    float gloss = pow(saturate(1.0 - abs(side - 0.57 * sin(twist + 0.4))), 5.0);
    float bands = side * min(bounds.w * 0.135, 32.0);
    float grain = cos(2.0 * M_PI_F * bands) * (1.0 - smoothstep(0.22, 0.65, fwidth(bands)));
    color *= 0.94 + 0.09 * facing + 0.14 * grain;
    color = mix(color, float3(1.0), 0.34 * gloss + 0.18 * (1.0 - abs(facing)) + 0.09 * dark);
    float glow = exp(-18.0 * dist * dist);
    float alpha = fade * (edge * (0.83 + 0.09 * grain) + 0.075 * glow);
    color = mix(float3(0.88, 0.38, 0.47), color, smoothstep(0.0, 0.45, edge));
    return half4(half3(saturate(color)), 1.0h) * half(alpha) * source.a;
}
