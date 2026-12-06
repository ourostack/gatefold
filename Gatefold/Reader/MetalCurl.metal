#include <metal_stdlib>
using namespace metal;

// The page curl on a Metal layer (gatefold#1048): the same curl as `pageCurl` (PageCurl.metal), drawn by the GPU from
// textures uploaded once per turn, with the page beneath composited under it, so main draws nothing frame by frame.
//
// Everything is in points, as SwiftUI's shader is: `position` is a pixel's centre divided by the scale. The leaf's own
// maths runs in the effect's space, which is mirrored for a backward turn as `CurlOverlay`'s `scaleEffect(x: -1)` mirrors
// it; the page beneath is drawn unmirrored under it, as `CurlOverlay`'s ZStack draws it.

struct CurlUniforms {
    float2 size;          // the page, in points
    float scale;          // pixels per point
    float mirror;         // 1 turning backward
    float4 leaf;          // the part that turns, in effect space: (minX, minY, maxX, maxY)
    float2 corner;        // in effect space
    float2 finger;        // in effect space
    float radius;
    float backMode;       // 1: a spread's leaf, whose back is `back`
    float dark;
    float topFramed;      // 1: `top` is only the web view's picture, at `topFrame` on the paper
    float4 topFrame;      // (minX, minY, maxX, maxY), unmirrored
    float beneathKind;    // 0: paper only, 1: the whole page, 2: the web view's picture at `beneathFrame` on the paper
    float4 beneathFrame;  // (minX, minY, maxX, maxY), unmirrored
    float4 paper;         // premultiplied, as SwiftUI passes a colour
    float4 ink;
};

struct CurlVertexOut {
    float4 position [[position]];
};

// One triangle that covers the drawable.
vertex CurlVertexOut metalCurlVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    CurlVertexOut out;
    out.position = float4(p * float2(2, -2) + float2(-1, 1), 0, 1);
    return out;
}

static bool inside(float2 p, float4 r) {
    return p.x >= r.x && p.x < r.z && p.y >= r.y && p.y < r.w;
}

constexpr sampler linearClamp(address::clamp_to_edge, filter::linear);

// A picture drawn on the paper: the whole page, or only its frame with the paper around it.
static half4 onPaper(texture2d<half> picture, float2 u, float framed, float4 frame, float2 size, half4 paper) {
    if (framed > 0.5) {
        if (!inside(u, frame)) { return paper; }
        float2 uv = (u - frame.xy) / (frame.zw - frame.xy);
        half4 c = picture.sample(linearClamp, uv);
        return c + paper * (1.0h - c.a);
    }
    return picture.sample(linearClamp, u / size);
}

// `CurlOverlay`'s `page(top)` as the shader's layer samples it, at a point in effect space. SwiftUI's layer is
// transparent past its edges, and its linear sample there mixes the edge pixel with that: so a sample within a pixel
// of the edge fades by how far past the last pixel's centre it is, and one further out is transparent. The underside
// samples past the page's edge as it rolls (up to 42 levels apart along the roll without this, MetalCurlTests).
static half4 layer(texture2d<half> top, float2 s, constant CurlUniforms &k, half4 paper) {
    float2 u = k.mirror > 0.5 ? float2(k.size.x - s.x, s.y) : s;
    float2 px = u * k.scale;
    float2 edge = k.size * k.scale;
    float2 cover = clamp(px + 0.5, 0.0, 1.0) * clamp(edge + 0.5 - px, 0.0, 1.0);
    return onPaper(top, u, k.topFramed, k.topFrame, k.size, paper) * half(cover.x * cover.y);
}

fragment half4 metalCurlFragment(CurlVertexOut in [[stage_in]],
                                 constant CurlUniforms &k [[buffer(0)]],
                                 texture2d<half> top [[texture(0)]],
                                 texture2d<half> beneath [[texture(1)]],
                                 texture2d<half> back [[texture(2)]]) {
    float2 screen = in.position.xy / k.scale;
    float w = k.size.x;
    half4 paper = half4(k.paper);
    half4 ink = half4(k.ink);

    // The page beneath, as the ZStack draws it under the curl.
    half4 under = k.beneathKind < 0.5 ? paper
        : onPaper(beneath, screen, k.beneathKind > 1.5 ? 1.0 : 0.0, k.beneathFrame, k.size, paper);

    // The leaf, in effect space. The layer it samples is `page(top)` mirrored with it (`layer`).
    float2 p = k.mirror > 0.5 ? float2(w - screen.x, screen.y) : screen;

    half4 c;
    float2 toCorner = k.corner - k.finger;
    float len = length(toCorner);
    if (p.x >= w) {
        c = half4(0);
    } else if (len < 0.5) {
        c = layer(top, p, k, paper);
    } else {
        float2 dir = toCorner / len;
        float2 mid = (k.corner + k.finger) * 0.5 - dir * (M_PI_F * k.radius * 0.5);
        float r = max(k.radius, 1.0);
        float d = dot(p - mid, dir);
        bool done = false;
        // 1. The back of the leaf, which lies on top of everything.
        if (d < r) {
            float sBack = d >= 0.0 ? r * (M_PI_F - asin(clamp(d / r, -1.0, 1.0))) : M_PI_F * r - d;
            float2 src = p + dir * (sBack - d);
            if (inside(src, k.leaf)) {
                half4 face;
                if (k.backMode > 0.5) {
                    float spine = k.leaf.x;
                    float2 q = float2(2.0 * spine - src.x, src.y);
                    float u = q.x / w;
                    if (k.mirror > 0.5) { u = 1.0 - u; }
                    face = back.sample(linearClamp, float2(u, q.y / k.leaf.w));
                    if (face.a < 0.5) { face = paper; }
                } else {
                    half4 front = layer(top, src, k, paper);
                    half4 backColor = mix(paper, ink, half(k.dark > 0.5 ? 0.05 : 0.10));
                    face = mix(backColor, front, half(k.dark > 0.5 ? 0.28 : 0.15));
                }
                float crown = d >= 0.0 ? sin(M_PI_F * 0.5 * (1.0 - d / r)) : 0.0;
                float rim = d >= 0.0 ? pow(clamp(d / r, 0.0, 1.0), 6.0) : 0.0;
                half3 rgb;
                if (k.dark > 0.5) {
                    float fall = d >= 0.0 ? 0.0 : clamp(-d / (r * 6.0), 0.0, 1.0);
                    rgb = face.rgb + half3(0.02 + 0.07 * crown + 0.06 * (1.0 - fall)) + half3(0.10 * rim);
                } else {
                    half shade = d >= 0.0 ? half(0.88 + 0.12 * crown) : half(0.97);
                    rgb = face.rgb * shade + half3(0.08 * rim);
                }
                c = half4(min(rgb, half3(1.0)), 1.0);
                done = true;
            }
        }
        if (!done) {
            if (inside(p, k.leaf)) {
                if (d >= r) {
                    float t = clamp((d - r) / 24.0, 0.0, 1.0);
                    half a = half(0.35 * (1.0 - t) * (1.0 - t) * clamp(k.radius / 18.0, 0.0, 1.0));
                    c = half4(0, 0, 0, a);
                } else if (d >= 0.0) {
                    float sFront = r * asin(clamp(d / r, -1.0, 1.0));
                    float2 src = p + dir * (sFront - d);
                    if (inside(src, k.leaf)) {
                        half4 front = layer(top, src, k, paper);
                        half shade = half(1.0 - 0.35 * pow(d / r, 2.0));
                        c = half4(front.rgb * shade, front.a);
                    } else {
                        c = half4(0, 0, 0, 0.18);
                    }
                } else {
                    half4 front = layer(top, p, k, paper);
                    float edge = clamp(-d / (r * 0.9), 0.0, 1.0);
                    half dim = half(1.0 - 0.12 * (1.0 - edge));
                    c = half4(front.rgb * dim, front.a);
                }
            } else {
                c = layer(top, p, k, paper);
            }
        }
    }
    // Premultiplied, over the page beneath; the drawable is opaque.
    half4 out = c + under * (1.0h - c.a);
    return half4(out.rgb, 1.0h);
}
