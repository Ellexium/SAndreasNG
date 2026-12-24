// Adapted from Hands on the Wheel (HOTW), copyright (c) 2026 1Matzh, with permission.
#define PFX_COMPUTE 1
#include "shaders/common/postFx/postFx.h.hlsl"

Texture2D<float4> sceneColor : register(t0);
Texture2D<float2> velocity : register(t1);
Texture2D<float4> surface : register(t2);
Texture2D<float> sceneDepth : register(t3);
cbuffer perDraw : register(b0)
{
    POSTFX_UNIFORMS;
    float blurStrength;
    float2 sceneJitterUV;
    float2 sceneColorJitterUV;
};
#include "shaders/common/postFx/postFxCompute.h.hlsl"

// Nine point-sampled taps over half the clamped velocity vector.
static const float MAX_VELOCITY_PX = 24.0;
static const float EXTRAPOLATE_STEP_PX = 4.0;
static const float DEPTH_SOFTNESS = 0.002;

struct ViewportPixels
{
    float2 size;
    float4 uvRect;
    int2 first;
    int2 last;
};

ViewportPixels viewportPixels(uint2 extent, float4 viewport)
{
    // UV 1 is one pixel past the viewport. Clamp there so a tap at a
    // split-screen seam cannot read a pixel from the adjacent player.
    ViewportPixels pixels;
    pixels.size = float2(extent);
    pixels.uvRect = viewport;
    pixels.first = int2(round(viewport.xy * pixels.size));
    pixels.last = int2(round((viewport.xy + viewport.zw) * pixels.size)) - 1;
    return pixels;
}

int2 pixelAt(float2 uv, ViewportPixels viewport)
{
    return clamp(int2(viewportCoordToRenderTarget(uv, viewport.uvRect) * viewport.size), viewport.first, viewport.last);
}

bool protectedSurface(float2 uv, ViewportPixels viewport)
{
    float a = surface[pixelAt(uv, viewport)].a;
    return abs(a - 3.0 / 255.0) < 0.002 || abs(a - 7.0 / 255.0) < 0.002;
}

float signedDepthAt(float2 bufferUV, ViewportPixels viewport)
{
    float d = sceneDepth[pixelAt(bufferUV, viewport)];
    // Native motion blur uses signed (negative) view depth, not positive GBuffer depth.
    return projParams.w * rcp(projParams.z - d);
}

float coneWeight(float dist, float velocityLenRcp)
{
    return saturate(1.0 - 0.75 * dist * velocityLenRcp);
}

float cylinderWeight(float dist, float velocityLen)
{
    float radius = max(velocityLen, 1e-4);
    return 1.0 - smoothstep(radius * 0.95, radius * 1.05, dist);
}

PFX_NUMTHREADS
void main(uint3 threadId : SV_DispatchThreadID)
{
    uint2 pixel;
    if (!postFxComputeThread(threadId, pixel))
        return;

    float2 colorUV = postFxComputeUv(threadId);
    float2 jitterDelta = sceneJitterUV - sceneColorJitterUV;
    float2 bufferUV = saturate(colorUV + jitterDelta);
    uint2 colorSize, motionSize;
    sceneColor.GetDimensions(colorSize.x, colorSize.y);
    velocity.GetDimensions(motionSize.x, motionSize.y);
    ViewportPixels colorViewport = viewportPixels(colorSize, rtParams0);
    ViewportPixels motionViewport = viewportPixels(motionSize, rtParams1);
    int2 centerPixel = pixelAt(colorUV, colorViewport);
    float4 center = sceneColor[centerPixel];
    float2 viewportSize = float2(colorSize) * rtParams0.zw;
    float2 velocityScale = viewportSize * blurStrength;
    float2 centerVelocity = velocity[pixelAt(bufferUV, motionViewport)] * velocityScale;
    float centerLen = length(centerVelocity);
    if (centerLen < 0.7)
    {
        pfxOut[pixel] = center;
        return;
    }
    // A stationary pixel needs no surface/depth reads.
    uint2 surfaceSize;
    surface.GetDimensions(surfaceSize.x, surfaceSize.y);
    ViewportPixels surfaceViewport = viewportPixels(surfaceSize, rtParams2);
    if (protectedSurface(bufferUV, surfaceViewport))
    {
        pfxOut[pixel] = center;
        return;
    }

    // One reciprocal establishes the direction before clamping its length.
    float2 axis = centerVelocity / centerLen;
    centerLen = min(centerLen, MAX_VELOCITY_PX);
    centerVelocity = axis * centerLen;
    float2 axisUV = axis / viewportSize;
    float2 motion = axisUV * centerLen;
    // The point-sampled taps lie between these endpoints. When they all read
    // the center color, their motion and depth weights cannot change it.
    if (centerLen < 2.0)
    {
        float2 halfMotion = motion * 0.5;
        if (all(pixelAt(saturate(colorUV - halfMotion), colorViewport) == centerPixel)
            && all(pixelAt(saturate(colorUV + halfMotion), colorViewport) == centerPixel))
        {
            pfxOut[pixel] = center;
            return;
        }
    }
    uint2 depthSize;
    sceneDepth.GetDimensions(depthSize.x, depthSize.y);
    ViewportPixels depthViewport = viewportPixels(depthSize, rtParams3);
    float centerDepth = signedDepthAt(bufferUV, depthViewport);
    float weight = rcp(max(centerLen * 0.1, 1.0));
    float4 total = center * weight;

    [unroll]
    for (int sampleIndex = -4; sampleIndex <= 4; ++sampleIndex)
    {
        if (sampleIndex == 0)
            continue;
        float t = sampleIndex / 8.0;
        float2 sampleUV = saturate(colorUV + motion * t);
        float2 sampleBufferUV = saturate(sampleUV + jitterDelta);
        if (protectedSurface(sampleBufferUV, surfaceViewport))
            continue;

        float sampleDepth = signedDepthAt(sampleBufferUV, depthViewport);
        float2 sampleVelocity = velocity[pixelAt(sampleBufferUV, motionViewport)] * velocityScale;
        float sampleLen = min(length(sampleVelocity), MAX_VELOCITY_PX);
        float dist = abs(t) * centerLen;

        float2 outUV = saturate(sampleUV + axisUV * (sign(t) * EXTRAPOLATE_STEP_PX));
        float outDepth = signedDepthAt(saturate(outUV + jitterDelta), depthViewport);
        float sampleDepthAtCenter = min(sampleDepth,
            sampleDepth + (sampleDepth - outDepth) * (dist / EXTRAPOLATE_STEP_PX));

        float depthScale = max(max(min(centerDepth, sampleDepth), 0.1) * DEPTH_SOFTNESS, 0.05);
        float dz = (centerDepth - sampleDepthAtCenter) / depthScale;
        float fg = saturate(1.0 - dz);
        float bg = saturate(1.0 + dz);
        float relativeLen = min(length(centerVelocity - sampleVelocity), MAX_VELOCITY_PX);
        float bgLen = min(centerLen, relativeLen);
        float velocityRatio = min(sampleLen, centerLen) / (max(sampleLen, centerLen) + 1e-4);
        float agreement = smoothstep(0.0, 0.3, velocityRatio);
        float coplanar = min(fg, bg);

        float w = fg * coneWeight(dist, rcp(max(sampleLen, 1e-4)))
                + bg * coneWeight(dist, rcp(max(bgLen, 1e-4)))
                + 2.0 * fg * bg * lerp(1.0, agreement, coplanar)
                    * cylinderWeight(dist, sampleLen) * cylinderWeight(dist, centerLen);

        if (w > 0.0)
        {
            total += sceneColor[pixelAt(sampleUV, colorViewport)] * w;
            weight += w;
        }
    }
    pfxOut[pixel] = total / weight;
}
