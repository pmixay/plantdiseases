// Bundled Metal source, shared by the device and the macOS buffer test.
// Compile once at runner creation. No optional offline Metal toolchain in CI.
enum LiveResize {
  static let source = #"""
#include <metal_stdlib>
using namespace metal;

// p[0] = upright crop, p[1] = rotation, source (601, 709, BGRA), vertical first, filter record width.
// An intermediate pixel is rounded to 8 bits after each pass, exactly as in PilResize.
inline uint3 rounded8(uint3 v) { return min((v + (1u << 21)) >> 22, uint3(255)); }

kernel void liveFirst(texture2d<float, access::read> y [[texture(0)]],
                      texture2d<float, access::read> uv [[texture(1)]],
                      device const uint *filters [[buffer(0)]],
                      device uchar4 *scratch [[buffer(1)]],
                      constant uint4 *p [[buffer(2)]],
                      uint2 gid [[thread_position_in_grid]]) {
    const uint4 roi = p[0], mode = p[1];
    const bool vertical = mode.z != 0;
    device const uint *f = filters + gid.x * mode.w;
    uint3 sum = uint3(0u);
    for (uint i = 0; i < f[1]; ++i) {
        uint2 a = roi.xy + (vertical ? uint2(gid.y, f[0]+i) : uint2(f[0]+i, gid.y));
        uint2 src = a;
        uint w = y.get_width()-1, h = y.get_height()-1;
        switch (mode.x) {
            case 1: src = uint2(a.y, h-a.x); break;
            case 2: src = uint2(w-a.x, h-a.y); break;
            case 3: src = uint2(w-a.y, a.x); break;
        }
        if (mode.y == 2u) {
            sum += uint3(round(y.read(src).rgb * 255.0f)) * f[2+i];
            continue;
        }
        float luma = round(y.read(src).r * 255.0f);
        float2 c = round(uv.read(src/2u).rg * 255.0f) - 128.0f;
        float3 rgb = luma + (mode.y != 0u
            ? float3(1.5748f*c.y, -0.187324f*c.x-0.468124f*c.y, 1.8556f*c.x)
            : float3(1.402f*c.y, -0.344136f*c.x-0.714136f*c.y, 1.772f*c.x));
        sum += uint3(clamp(rgb+0.5f, 0.0f, 255.0f)) * f[2+i];
    }
    uint3 pixel = f[1] != 0u ? rounded8(sum) : uint3(114);
    scratch[gid.x * (vertical ? roi.z : roi.w) + gid.y] = uchar4(uchar3(pixel), 255);
}

kernel void liveSecond(texture2d<float, access::write> image [[texture(0)]],
                       device const uint *filters [[buffer(0)]],
                       device const uchar4 *scratch [[buffer(1)]],
                       constant uint4 *p [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    const bool vertical = p[1].z != 0;
    const uint2 pos = vertical ? gid.yx : gid;
    device const uint *f = filters + pos.y * p[1].w;
    const uint offset = pos.x * (vertical ? p[0].z : p[0].w);
    uint3 sum = uint3(0u);
    for (uint i = 0; i < f[1]; ++i)
        sum += uint3(scratch[offset + f[0] + i].rgb) * f[2+i];
    uint3 pixel = f[1] != 0u ? rounded8(sum) : uint3(114);
    image.write(float4(float3(pixel)/255.0f, 1.0f), gid);
}
"""#
}
