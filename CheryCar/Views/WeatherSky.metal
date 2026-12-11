// WeatherSky.metal
// 苹果天气式程序化天空：渐变 + fbm 云层缓飘 + 星星 + 太阳/月亮
// 光晕 + 雨丝/雪粒，全部在片元着色器里渲染。
//
// p1 = (云覆盖度, 云不透明度, 飘移速度, 降水类型 0无 1雨 2雪 3雷雨)
// p2 = (降水强度, 星星量, 日月 0无 1太阳 2月亮, 雾量)

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash21(float2 p) {
    p = fract(p * float2(234.34, 435.345));
    p += dot(p, p + 34.23);
    return fract(p.x * p.y);
}

static float noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1, 0));
    float c = hash21(i + float2(0, 1));
    float d = hash21(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p) {
    float v = 0.0;
    float amp = 0.55;
    float2 shift = float2(100.0);
    float2x2 rot = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 5; i++) {
        v += amp * noise(p);
        p = rot * p * 2.02 + shift;
        amp *= 0.5;
    }
    return v;
}

static float stars(float2 uv, float aspect, float time) {
    float2 p = float2(uv.x * aspect, uv.y) * 42.0;
    float2 id = floor(p);
    float2 f = fract(p) - 0.5;
    float h = hash21(id);
    float2 offset = float2(hash21(id + 7.1), hash21(id + 3.7)) - 0.5;
    float d = length(f - offset * 0.7);
    float star = smoothstep(0.10, 0.0, d) * step(0.82, h);
    float twinkle = 0.55 + 0.45 * sin(time * (1.0 + h * 2.5) + h * 40.0);
    return star * twinkle * smoothstep(0.85, 0.35, uv.y);
}

static float rainStreaks(float2 uv, float aspect, float time, float intensity) {
    float2 p = float2(uv.x * aspect + uv.y * 0.22, uv.y);
    float cols = 110.0;
    float col = floor(p.x * cols);
    float h = hash21(float2(col, 1.7));
    float speed = 0.85 + h * 0.7;
    float y = fract(p.y * 1.15 + time * speed + h * 7.0);
    float x = fract(p.x * cols) - 0.5;
    float len = 0.16 + intensity * 0.14;
    float streak = smoothstep(0.055, 0.0, abs(x))
        * smoothstep(0.0, len * 0.35, y)
        * smoothstep(len, len * 0.55, y);
    return streak * step(1.0 - intensity, hash21(float2(col, 9.3)));
}

static float snowFlakes(float2 uv, float aspect, float time, float intensity) {
    float total = 0.0;
    for (int layer = 0; layer < 3; layer++) {
        float scale = 14.0 + float(layer) * 9.0;
        float speed = 0.030 + float(layer) * 0.022;
        float2 p = float2(uv.x * aspect, uv.y) * scale;
        p.y += time * speed * scale;
        p.x += sin(time * 0.7 + uv.y * 6.0 + float(layer) * 2.0) * 0.35;
        float2 id = floor(p);
        float2 f = fract(p) - 0.5;
        float h = hash21(id + float(layer) * 17.0);
        float2 offset = float2(hash21(id + 4.2), hash21(id + 8.9)) - 0.5;
        float d = length(f - offset * 0.75);
        float r = 0.035 + h * 0.075;
        total += smoothstep(r, r * 0.25, d) * step(1.0 - intensity * 0.85, h);
    }
    return clamp(total, 0.0, 1.0);
}

[[ stitchable ]] half4 weatherSky(float2 position, half4 color,
                                  float2 size, float time,
                                  float4 skyTop, float4 skyBottom,
                                  float4 cloudColor,
                                  float4 p1, float4 p2) {
    float2 uv = position / size;
    float aspect = size.x / size.y;

    // 天空渐变
    float3 col = mix(skyTop.rgb, skyBottom.rgb, pow(uv.y, 0.75));

    // 星星（云层之下）
    if (p2.y > 0.001) {
        col += float3(0.9, 0.93, 1.0) * stars(uv, aspect, time) * p2.y;
    }

    // 太阳 / 月亮光晕（云层之下，云飘过会遮挡）
    float2 bodyPos = float2(0.79, 0.15);
    float2 d = float2((uv.x - bodyPos.x) * aspect, uv.y - bodyPos.y);
    float dist = length(d);
    if (p2.z > 0.5 && p2.z < 1.5) {
        col += float3(1.0, 0.78, 0.42) * exp(-dist * 4.2) * 0.55;
        col += float3(1.0, 0.88, 0.60) * exp(-dist * 11.0) * 0.85;
        col = mix(col, float3(1.0, 0.95, 0.82), smoothstep(0.052, 0.044, dist));
    } else if (p2.z > 1.5) {
        col += float3(0.75, 0.82, 1.0) * exp(-dist * 5.0) * 0.30;
        float disc = smoothstep(0.048, 0.042, dist);
        float cut = smoothstep(0.044, 0.038,
                               length(d - float2(0.030, -0.014)));
        col = mix(col, float3(0.93, 0.94, 0.90), disc * (1.0 - cut));
    }

    // 云层：双层 fbm + 域扭曲，缓飘
    float coverage = p1.x;
    float drift = time * p1.z;
    float2 cp = float2(uv.x * aspect, uv.y * 1.35);
    float warp = fbm(cp * 1.6 + float2(drift * 0.6, 0.0));
    float f1 = fbm(cp * 2.1 + float2(drift, warp * 0.55));
    float f2 = fbm(cp * 4.3 - float2(drift * 1.7, 0.0) + warp * 0.4);
    float density = f1 * 0.72 + f2 * 0.28;
    float cloud = smoothstep(1.0 - coverage - 0.28,
                             1.0 - coverage + 0.30, density);
    // 云体明暗：密度高处偏暗、边缘透光
    float shade = mix(1.14, 0.72, smoothstep(0.35, 0.95, density));
    float3 cloudRGB = cloudColor.rgb * shade;
    // 底部云层略收，留出车身区域的通透感
    float verticalFade = mix(1.0, 0.55, smoothstep(0.55, 1.0, uv.y));
    col = mix(col, cloudRGB, cloud * p1.y * verticalFade);

    // 雾：低频大团缓慢漫卷
    if (p2.w > 0.001) {
        float fogN = fbm(float2(uv.x * aspect, uv.y * 1.8) * 1.15
                         + float2(time * 0.014, 0.0));
        float fog = smoothstep(0.32, 0.85, fogN) * p2.w;
        col = mix(col, cloudColor.rgb * 1.06, fog);
    }

    // 降水（云层之上）
    if (p1.w > 0.5 && p1.w < 1.5) {
        float r = rainStreaks(uv, aspect, time, p2.x);
        col += float3(0.72, 0.82, 0.98) * r * 0.5;
    } else if (p1.w > 1.5 && p1.w < 2.5) {
        float s = snowFlakes(uv, aspect, time, p2.x);
        col = mix(col, float3(0.97), s * 0.9);
    } else if (p1.w > 2.5) {
        float r = rainStreaks(uv, aspect, time, p2.x);
        col += float3(0.72, 0.82, 0.98) * r * 0.55;
        // 雷电双闪
        float cycle = fract(time / 6.5);
        float flash = (cycle < 0.016) ? 0.34
                    : (cycle < 0.026) ? 0.05
                    : (cycle < 0.042) ? 0.22 : 0.0;
        col += float3(0.85, 0.88, 1.0) * flash;
    }

    return half4(half3(col), 1.0);
}
