#include <CoreImage/CoreImage.h>

using namespace metal;
using namespace coreimage;

extern "C" {

float4 studioHDRLimit(sample_t pixel, float ceiling) {
    float4 color = unpremultiply(pixel);
    float peak = max(color.r, max(color.g, color.b));
    // 同比例限制 RGB，保留高光色相。
    return premultiply(float4(color.rgb * min(1.0f, ceiling / max(0.0001f, peak)), color.a));
}

float4 studioSDRTone(sample_t pixel, float4 tone, float whites, float saturation, float toneMap) {
    float4 color = unpremultiply(pixel);
    float3 rgb = max(color.rgb, float3(0.0f));
    if (toneMap > 0.5f) {
        // 把扩展高光连续压入 SDR 白点下方，保留中暗部对比。
        float peak = max(rgb.r, max(rgb.g, rgb.b));
        float excess = max(0.0f, peak - 0.5f);
        float mapped = 0.5f + 0.5f * excess / (0.5f + excess);
        rgb *= min(1.0f, mapped / max(0.0001f, peak));
    }
    float3 weights = float3(0.2126f, 0.7152f, 0.0722f);
    rgb *= exp2(tone.x);
    rgb = (rgb - 0.18f) * (1.0f + tone.y) + 0.18f;
    float y = clamp(dot(rgb, weights), 0.0f, 1.0f);
    float high = smoothstep(0.32f, 0.80f, y);
    float dark = 1.0f - smoothstep(0.05f, 0.50f, y);
    float white = smoothstep(0.62f, 1.0f, y);
    rgb += tone.z * high * 0.20f + tone.w * dark * (0.08f + y * 0.35f) + whites * white * 0.24f;
    float gray = dot(rgb, weights);
    rgb = float3(gray) + (rgb - gray) * (1.0f + saturation * high);
    return premultiply(float4(max(rgb, float3(0.0f)), color.a));
}

float4 studioDetail(sample_t original, sample_t other, float amount, float grain) {
    float3 delta = mix(original.rgb - other.rgb, other.rgb - 0.5f, grain);
    return float4(max(original.rgb + delta * amount, float3(0.0f)), original.a);
}

float4 studioChroma(sample_t original, sample_t blurred, float amount) {
    float3 weights = float3(0.2126f, 0.7152f, 0.0722f);
    float3 fixedColor = blurred.rgb + dot(original.rgb - blurred.rgb, weights);
    return float4(mix(original.rgb, fixedColor, amount), original.a);
}

float4 studioFringe(sample_t red, sample_t original, sample_t blue) {
    return float4(red.r, original.g, blue.b, original.a);
}

float4 studioRange(sample_t pixel, float low, float high) {
    float y = dot(pixel.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    float a = low <= 0.001f ? 1.0f : smoothstep(low - 0.07f, low, y);
    float b = high >= 0.999f ? 1.0f : 1.0f - smoothstep(high, high + 0.07f, y);
    return float4(float3(a * b), 1.0f);
}

float4 studioRangeColor(sample_t pixel, float3 reference, float width) {
    float distanceFromReference = distance(linear_to_srgb(pixel.rgb), reference);
    return float4(float3(1.0f - smoothstep(width * 0.5f, width, distanceFromReference)), 1.0f);
}

float4 studioSky(sample_t pixel, float base, float height, destination output) {
    float3 color = linear_to_srgb(pixel.rgb);
    float blue = smoothstep(0.02f, 0.17f, color.b - color.r) * smoothstep(0.16f, 0.52f, color.b);
    float cloud = smoothstep(0.65f, 0.93f, min(color.r, min(color.g, color.b))) * 0.65f;
    float upper = smoothstep(0.35f, 0.72f, (output.coord().y - base) / height);
    return float4(float3(max(blue, cloud) * upper), 1.0f);
}

float4 studioHeal(sample_t sourceTexture, sample_t lowSource, sample_t lowTarget, float strength) {
    float3 color = sourceTexture.rgb + (lowTarget.rgb - lowSource.rgb) * strength;
    return float4(max(float3(0.0f), color), sourceTexture.a);
}

float4 studioLensHighlights(sample_t pixel, float boost) {
    float3 value = pixel.rgb + max(float3(0.0f), pixel.rgb - 0.45f) * boost * 0.8f;
    return float4(value, pixel.a);
}

float4 studioPolygon(sample_t a, sample_t b, sample_t c, sample_t d, sample_t e, sample_t f, sample_t center) {
    return (a + b + c + d + e + f + center * 2.0f) / 8.0f;
}

float4 studioRing(sample_t large, sample_t small) {
    return float4(max(float3(0.0f), large.rgb * 1.6f - small.rgb * 0.6f), large.a);
}

}
