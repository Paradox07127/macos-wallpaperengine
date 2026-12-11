#pragma once

#include <metal_stdlib>

struct WallpaperTransitionUniforms {
    float progress;
    float time;
    float aspect;
    float seed;
    float2 origin;
    float2 regionOrigin;
    float2 regionSize;
    float canvasAspect;
};

struct WallpaperTransitionVertexOut {
    float4 position [[position]];
    float2 uv;
};

// Must stay custom: callers pass edge0 > edge1, which metal::smoothstep leaves undefined.
static inline float transitionSmooth(float a, float b, float x) {
    float t = metal::clamp((x - a) / (b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float transitionEaseInOut(float x) {
    float t = metal::clamp(x, 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float transitionEaseOut(float x) {
    float t = metal::clamp(x, 0.0f, 1.0f);
    return 1.0f - (1.0f - t) * (1.0f - t);
}
