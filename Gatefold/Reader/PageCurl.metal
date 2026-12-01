#include <metal_stdlib>
using namespace metal;

// A page curl: the page wraps around a cylinder whose axis follows the finger.
//
// Drawn by the app's own pipeline (`CurlRenderer`), built off the main thread, not as a SwiftUI layer effect:
// SwiftUI built a layer effect's pipelines on the main thread inside the first turn's commit.
//
// The leaf's page is `top`, `size.x` wide. `back` is the destination page, whose left half shows on the back of a
// spread's turning leaf; `mirror` is 1 when the whole effect is drawn mirrored (turning backward): the leaf is the left
// page, drawn as if it were the right one, so `top` is sampled flipped and the result is flipped back.
//
// `leaf` is the part of the page that turns, as (minX, minY, maxX, maxY): the whole page, or the right page of a
// spread. `corner` is the corner being lifted and `finger` where it is now. `radius` is the cylinder's radius. `paper`
// and `ink` are the theme's background and text, `backMode` 0 shows a faint mirror of the front on the back (one
// page), 1 shows the next spread's left page there (a spread's leaf). `dark` is 1 for a dark theme: paper there is lit
// by a soft highlight along the roll instead of being darkened, so the leaf never reads as a hole.

struct CurlArgs {
    float2 size;
    float scale;
    float4 leaf;
    float2 corner;
    float2 finger;
    float radius;
    half4 paper;
    half4 ink;
    float backMode;
    float dark;
    float mirror;
    float hasBeneath;
};

struct CurlVertex {
    float4 position [[position]];
};

static bool inside(float2 p, float4 r) {
    return p.x >= r.x && p.x < r.z && p.y >= r.y && p.y < r.w;
}

/// The leaf's page as the curl sees it: in points, flipped when mirrored, transparent outside it.
struct Layer {
    texture2d<half> tex;
    float2 size;
    float mirror;

    half4 sample(float2 p) const {
        constexpr sampler s(address::clamp_to_zero, filter::linear, coord::normalized);
        float x = mirror > 0.5 ? size.x - p.x : p.x;
        return tex.sample(s, float2(x, p.y) / size);
    }
};

static half4 pageCurl(float2 position, Layer layer, constant CurlArgs &a, texture2d<half> back) {
    float w = a.size.x;
    float4 leaf = a.leaf;
    float2 corner = a.corner;
    float2 finger = a.finger;
    float radius = a.radius;
    half4 paper = a.paper;
    half4 ink = a.ink;
    float2 p = position;
    if (p.x >= w) { return half4(0); }

    float2 toCorner = corner - finger;
    float len = length(toCorner);
    if (len < 0.5) { return layer.sample(p); }

    float2 dir = toCorner / len;
    // The fold line passes through the midpoint, shifted so the curled tip lands at the finger.
    float2 mid = (corner + finger) * 0.5 - dir * (M_PI_F * radius * 0.5);
    float r = max(radius, 1.0);
    float d = dot(p - mid, dir);

    // 1. The back of the leaf, which lies on top of everything.
    if (d < r) {
        float sBack = d >= 0.0 ? r * (M_PI_F - asin(clamp(d / r, -1.0, 1.0))) : M_PI_F * r - d;
        float2 src = p + dir * (sBack - d);
        if (inside(src, leaf)) {
            half4 face;
            if (a.backMode > 0.5) {
                // A spread's leaf: its back is the next spread's left page, mirrored about the spine.
                float spine = leaf.x;
                float2 q = float2(2.0 * spine - src.x, src.y);
                float u = q.x / w;
                if (a.mirror > 0.5) { u = 1.0 - u; }
                constexpr sampler s(address::clamp_to_edge, filter::linear);
                face = back.sample(s, float2(u, q.y / leaf.w));
                if (face.a < 0.5) { face = paper; }
            } else {
                // The back of a printed page: paper a shade toward the ink, the front's words
                // showing through faintly, mirrored.
                half4 front = layer.sample(src);
                // A dark page's back is barely lighter than its paper, its words showing through more,
                // so a quick riffle reads as leaves of the same book, not grey card.
                half4 backColor = mix(paper, ink, half(a.dark > 0.5 ? 0.05 : 0.10));
                face = mix(backColor, front, half(a.dark > 0.5 ? 0.28 : 0.15));
            }
            // Light the cylinder. Where the paper rolls toward the light (its crown, d near r) it
            // catches a highlight; it settles as it lies flatter.
            float crown = d >= 0.0 ? sin(M_PI_F * 0.5 * (1.0 - d / r)) : 0.0;
            float rim = d >= 0.0 ? pow(clamp(d / r, 0.0, 1.0), 6.0) : 0.0;
            half3 rgb;
            if (a.dark > 0.5) {
                // A highlight band along the roll that falls away across the flat back, as a sheet
                // catches light where it bends, never one even lift.
                float fall = d >= 0.0 ? 0.0 : clamp(-d / (r * 6.0), 0.0, 1.0);
                rgb = face.rgb + half3(0.02 + 0.07 * crown + 0.06 * (1.0 - fall)) + half3(0.10 * rim);
            } else {
                half shade = d >= 0.0 ? half(0.88 + 0.12 * crown) : half(0.97);
                rgb = face.rgb * shade + half3(0.08 * rim);
            }
            return half4(min(rgb, half3(1.0)), 1.0);
        }
    }

    bool inLeaf = inside(p, leaf);
    if (inLeaf) {
        if (d >= r) {
            // Lifted away: show the page beneath, darkened by the leaf's cast shadow, which falls
            // off over 24 pt the way a sheet's shadow does on paper.
            // A leaf flattening as it lands (a spread's, whose roll shrinks) casts less and less.
            float t = clamp((d - r) / 24.0, 0.0, 1.0);
            half alpha = half(0.35 * (1.0 - t) * (1.0 - t) * clamp(radius / 18.0, 0.0, 1.0));
            return half4(0, 0, 0, alpha);
        }
        if (d >= 0.0) {
            // The underside of the cylinder: the front, compressed as it rolls.
            float sFront = r * asin(clamp(d / r, -1.0, 1.0));
            float2 src = p + dir * (sFront - d);
            if (inside(src, leaf)) {
                half4 front = layer.sample(src);
                half shade = half(1.0 - 0.35 * pow(d / r, 2.0));
                return half4(front.rgb * shade, front.a);
            }
            return half4(0, 0, 0, 0.18);
        }
        // Flat, but in the shadow the back of the leaf casts just past the fold line.
        half4 front = layer.sample(p);
        float edge = clamp(-d / (r * 0.9), 0.0, 1.0);
        half dim = half(1.0 - 0.12 * (1.0 - edge));
        return half4(front.rgb * dim, front.a);
    }
    return layer.sample(p);
}

/// One triangle that covers the drawable.
vertex CurlVertex curlVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    CurlVertex out;
    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
    return out;
}

/// The whole turn as the overlay showed it: paper, the page beneath (once pictured), and the curling leaf over them.
fragment half4 curlFragment(CurlVertex in [[stage_in]],
                            constant CurlArgs &a [[buffer(0)]],
                            texture2d<half> top [[texture(0)]],
                            texture2d<half> back [[texture(1)]],
                            texture2d<half> beneath [[texture(2)]]) {
    float2 s = in.position.xy / a.scale;
    float2 p = a.mirror > 0.5 ? float2(a.size.x - s.x, s.y) : s;
    half4 leaf = pageCurl(p, Layer{top, a.size, a.mirror}, a, back);
    half4 base = a.paper;
    if (a.hasBeneath > 0.5) {
        constexpr sampler s2(address::clamp_to_edge, filter::linear);
        half4 under = beneath.sample(s2, s / a.size);
        base = under + base * (1.0h - under.a);
    }
    return leaf + base * (1.0h - leaf.a);
}
