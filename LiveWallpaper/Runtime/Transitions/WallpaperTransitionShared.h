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

static inline WallpaperTransitionVertexOut transitionFullscreenVertex(uint vertexID) {
    float2 corner = float2(float((vertexID << 1) & 2u), float(vertexID & 2u));
    WallpaperTransitionVertexOut out;
    out.position = float4(corner * 2.0f - 1.0f, 0.0f, 1.0f);
    out.uv = corner;
    return out;
}

static inline float transitionHash(float2 p) {
    p = metal::fract(p * float2(123.34f, 456.21f));
    p += metal::dot(p, p + 45.32f);
    return metal::fract(p.x * p.y);
}

static inline float2 transitionHash2(float2 p) {
    float n = transitionHash(p);
    return float2(n, transitionHash(p + n));
}

static inline float2 transitionAspect(float2 uv, constant WallpaperTransitionUniforms &u) {
    return float2(uv.x * u.aspect, uv.y);
}

// Like transitionAspect, but on the canvas shared by every display, in canvas heights.
static inline float2 transitionCanvasPoint(float2 uv, constant WallpaperTransitionUniforms &u) {
    return u.regionOrigin + uv * u.regionSize;
}
