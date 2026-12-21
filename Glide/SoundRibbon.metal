#include <metal_stdlib>
using namespace metal;

// Project a twisting strip into the illustration's bounds. At each fold the two edges trade places.
// The palettes are the website ribbon's (public/apps/glide-palette-*.webp), darkened the way its shader shows them.
[[ stitchable ]] half4 soundRibbon(float2 position, half4 source, float4 bounds, texture2d<half> palette) {
    float2 uv = (position - bounds.xy) / bounds.zw;
    float x = uv.x;
    float twist = 6.3 * x - 0.72;
    float center = 0.5 + 0.165 * sin(7.6 * x - 0.35) + 0.045 * sin(13.0 * x + 0.9);
    float width = 0.29 * cos(twist) * (0.74 + 0.26 * sin(M_PI_F * x));
    float halfWidth = sqrt(width * width + 0.0006);
    float v = (uv.y - center) / halfWidth;
    float side = clamp(v, -1.0, 1.0) * width / halfWidth;
    float along = x + 0.05 * side;

    // Colour varies across the ribbon as well as along it, so it runs in streaks that swap sides at each fold.
    constexpr sampler soft(filter::linear, address::mirrored_repeat);
    float3 color = float3(palette.sample(soft, float2(0.03 + 0.6 * along, 0.5 + 0.5 * side)).rgb);

    float facing = abs(cos(twist));
    float bands = side * min(bounds.w * 0.135, 32.0);
    float lines = cos(2.0 * M_PI_F * bands) * (1.0 - smoothstep(0.22, 0.65, fwidth(bands)));
    color = color * (0.92 + 0.08 * facing) * (1.0 + 0.07 * lines) + 0.1 * pow(1.0 - facing, 2.8);

    float ends = smoothstep(0.05, 0.2, along) * smoothstep(0.05, 0.2, 1.0 - along);
    float alpha = ends * (1.0 - smoothstep(0.7, 1.0, abs(v)));
    return half4(half3(saturate(color)), 1.0h) * half(alpha) * source.a;
}
