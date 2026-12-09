// The recording indicator's icons: small lit solids raymarched as signed distance fields in setup units, shaded with
// one light from the upper left and thresholded with a 4 x 4 Bayer matrix at device pixels. Lit dots are ink at full
// opacity; all others are transparent, so the capsule shows through. A port of the build specification's Appendix A.
// Object ids: none 0, microphone 1, microphoneSlash 2, sparkle 3, clipboard 4, clipboardCrossed 5, check 6, lock 7,
// keyboard 8, returnKey 9, progressRing 10.
#include <metal_stdlib>
using namespace metal;

struct IndicatorIconUniforms {
    float2 region;        // region size in device pixels
    float scale;          // device pixels per point
    float pixelOffset;    // half a pixel at 1x so features land on whole pixels
    int objectA;
    int objectB;
    float2 centerA;       // points from the region centre, y up
    float2 centerB;
    float yawA;
    float yawB;
    float sizeA;
    float sizeB;
    float mixAmount;      // the share of dots that show solid B rather than solid A
    float presence;       // dot-by-dot visibility
    float spin;           // where the waiting ring's lit arc has turned to, in turns clockwise from the top
    float padding;
    float4 ink;
};

constant float PI = 3.14159265;
// One stroke for the whole set: half its width, half its depth and the rounding of its front edge.
constant float STROKE = 0.85, DEPTH = 1.4, BEVEL = 0.62;
// Part brightness: lines and rims, rounded solids, key glyphs, and the unlit track of the waiting ring.
constant float LINE = 1.2, SOLID = 1.12, GLYPH = 1.3, TRACK = 0.2;
constant float BOARD = 0.55, RAISED = 1.15;
constant float ARC = 0.32;
constant int BAYER[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};

static float hashPixel(float2 p) {
    p = fract(p * float2(443.897, 441.423));
    p += dot(p, p.yx + 19.19);
    return fract((p.x + p.y) * p.x);
}
static float bayer(float2 f) {
    int x = int(fmod(f.x, 4.0)), y = int(fmod(f.y, 4.0));
    return (float(BAYER[y * 4 + x]) + 0.5) / 16.0;
}
static float3 rotY(float3 p, float a) { float c = cos(a), s = sin(a); return float3(c * p.x + s * p.z, p.y, -s * p.x + c * p.z); }
static float sdCapsuleY(float3 p, float h, float r) { p.y -= clamp(p.y, -h, h); return length(p) - r; }
static float sdRoundBox(float3 p, float3 b, float r) { float3 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r; }
static float segment2(float2 p, float2 a, float2 b) { float2 pa = p - a, ba = b - a; float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0); return length(pa - ba * h); }
static float roundRect2(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }
static float rhombus2(float2 p, float2 b) {
    p = abs(p); float h = clamp((-2.0 * dot(p, b) + dot(b, b)) / dot(b, b), -1.0, 1.0);
    float d = length(p - 0.5 * b * float2(1.0 - h, 1.0 + h)); return d * sign(p.x * b.y + p.y * b.x - b.x * b.y);
}
static float triangle2(float2 p, float2 p0, float2 p1, float2 p2) {
    float2 e0 = p1 - p0, e1 = p2 - p1, e2 = p0 - p2, v0 = p - p0, v1 = p - p1, v2 = p - p2;
    float2 q0 = v0 - e0 * clamp(dot(v0, e0) / dot(e0, e0), 0.0, 1.0), q1 = v1 - e1 * clamp(dot(v1, e1) / dot(e1, e1), 0.0, 1.0), q2 = v2 - e2 * clamp(dot(v2, e2) / dot(e2, e2), 0.0, 1.0);
    float s = sign(e0.x * e2.y - e0.y * e2.x);
    float2 d = min(min(float2(dot(q0, q0), s * (v0.x * e0.y - v0.y * e0.x)), float2(dot(q1, q1), s * (v1.x * e1.y - v1.y * e1.x))), float2(dot(q2, q2), s * (v2.x * e2.y - v2.y * e2.x)));
    return -sqrt(d.x) * sign(d.y);
}
// A flat-faced solid from a 2D shape: its front and back faces at the given half depth, the edges between rounded.
static float extrude(float shape, float z, float halfDepth, float bevel) { float2 w = float2(shape + bevel, abs(z) - halfDepth + bevel); return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - bevel; }
// Every line and rim of the set: a band of one width along a path, given as the distance to that path.
static float stroke(float pathDistance, float z) { return extrude(pathDistance - STROKE, z, DEPTH, BEVEL); }
// Each icon returns its distance and the brightness of the part nearest the point.
static float2 nearest(float2 a, float2 b) { return a.x < b.x ? a : b; }

// A rounded head inside a yoke, on a stem and a foot.
static float2 microphone(float3 p) {
    float head = sdCapsuleY(p - float3(0.0, 3.3, 0.0), 2.1, 3.4);
    float2 q = p.xy - float2(0.0, 1.2);
    float yoke = q.y < 0.0 ? abs(length(q) - 5.8) : length(float2(abs(q.x) - 5.8, q.y - min(q.y, 1.6)));
    float stand = min(yoke, min(segment2(p.xy, float2(0.0, -4.6), float2(0.0, -7.7)), segment2(p.xy, float2(-3.6, -7.7), float2(3.6, -7.7))));
    return nearest(float2(head, SOLID), float2(stroke(stand, p.z), LINE));
}
// The same microphone, crossed out: the slash cuts a clear gap through it, so the two never touch.
static float2 microphoneSlash(float3 p) {
    float slash = segment2(p.xy, float2(-6.9, 8.5), float2(6.9, -8.5));
    float2 body = microphone(p); body.x = max(body.x, STROKE + 1.3 - slash);
    return nearest(body, float2(stroke(slash, p.z), LINE));
}
// A four-point star, deepest at its centre so it catches the light like a cut stone, and a small one beside it.
static float star(float3 p) {
    float shape = min(rhombus2(p.xy, float2(9.0, 2.5)), rhombus2(p.xy, float2(2.5, 9.0)));
    return extrude(shape, p.z, 0.5 + 1.2 * clamp(1.0 - length(p.xy) / 7.5, 0.0, 1.0), 0.4);
}
static float2 sparkle(float3 p) {
    float large = star(p + float3(1.4, 1.4, 0.0));
    float small = star((p - float3(6.7, 6.7, 0.0)) / 0.42) * 0.42;
    return float2(min(large, small), SOLID);
}
// Setup's clipboard: a solid mid-tone board under a bright clip, with bright marks raised on its face.
static float2 clipboardFrame(float3 p) {
    float board = sdRoundBox(p - float3(0.0, -0.9, 0.0), float3(6.6, 8.4, 0.95), 1.3);
    float clip = sdRoundBox(p - float3(0.0, 7.4, 0.55), float3(3.1, 1.6, 1.25), 0.8);
    return nearest(float2(board, BOARD), float2(clip, RAISED));
}
// Three lines of text on the board.
static float2 clipboard(float3 p) {
    float lines = min(sdRoundBox(p - float3(0.0, 2.6, 0.95), float3(4.0, 0.5, 0.4), 0.35), sdRoundBox(p - float3(0.0, -0.8, 0.95), float3(4.0, 0.5, 0.4), 0.35));
    lines = min(lines, sdRoundBox(p - float3(-1.2, -4.2, 0.95), float3(2.8, 0.5, 0.4), 0.35));
    return nearest(clipboardFrame(p), float2(lines - 0.04, RAISED));
}
// A raised cross where the lines were.
static float2 clipboardCrossed(float3 p) {
    float2 q = p.xy - float2(0.0, -0.9);
    float cross = min(segment2(q, float2(-3.0, 3.0), float2(3.0, -3.0)), segment2(q, float2(-3.0, -3.0), float2(3.0, 3.0)));
    return nearest(clipboardFrame(p), float2(extrude(cross - 0.75, p.z - 0.95, 0.4, 0.35) - 0.04, RAISED));
}
static float2 check(float3 p) { return float2(stroke(min(segment2(p.xy, float2(-6.4, -0.7), float2(-2.2, -4.9)), segment2(p.xy, float2(-2.2, -4.9), float2(6.6, 4.9))), p.z), LINE); }
// A stroked shackle into a solid body with a keyhole cut through it.
static float2 lock(float3 p) {
    float2 q = p.xy - float2(0.0, 2.4);
    float shackle = q.y > 0.0 ? abs(length(q) - 3.7) : length(float2(abs(q.x) - 3.7, q.y - max(q.y, -2.6)));
    float body = sdRoundBox(p - float3(0.0, -2.6, 0.0), float3(6.3, 4.6, 2.0), 2.0);
    float keyhole = min(length(p.xy - float2(0.0, -1.9)) - 1.25, segment2(p.xy, float2(0.0, -1.9), float2(0.0, -4.3)) - 0.65);
    return nearest(float2(max(body, -keyhole), SOLID), float2(stroke(shackle, p.z), LINE));
}
// An outlined keyboard: two rows of four keys over a space bar. Keys are dots a little finer than the stroke.
static float2 keyboard(float3 p) {
    float rim = stroke(abs(roundRect2(p.xy, float2(8.4, 6.0), 2.4)), p.z);
    float2 cell = float2(p.x - clamp(3.0 * floor(p.x / 3.0) + 1.5, -4.5, 4.5), p.y - clamp(2.6 * floor(p.y / 2.6 + 0.5), 0.0, 2.6));
    float keys = extrude(length(cell) - 0.72, p.z, DEPTH, 0.5);
    float space = stroke(segment2(p.xy, float2(-3.0, -2.9), float2(3.0, -2.9)), p.z);
    return float2(min(rim, min(keys, space)), LINE);
}
// An outlined key with the return arrow: bright rim, brighter glyph, dark inside.
static float2 returnKey(float3 p) {
    float rim = stroke(abs(roundRect2(p.xy, float2(7.8, 7.8), 3.0)), p.z);
    float2 q = p.xy - float2(0.2, 0.0);
    float shaft = stroke(min(segment2(q, float2(4.0, 3.7), float2(4.0, -1.7)), segment2(q, float2(4.0, -1.7), float2(-2.0, -1.7))), p.z);
    float head = extrude(triangle2(q, float2(-5.4, -1.7), float2(-1.6, 1.6), float2(-1.6, -5.0)), p.z, DEPTH, BEVEL);
    return nearest(float2(rim, LINE), float2(min(shaft, head), GLYPH));
}
// The waiting ring: a dim track with a lit arc turning clockwise, brightest at its head and fading along its tail.
// It claims no share: the app cannot report how far the model load has got.
static float2 progressRing(float3 p, float spin) {
    float behind = fract(spin - atan2(p.x, p.y) / (2.0 * PI));
    float tone = behind < ARC ? mix(LINE, TRACK, smoothstep(0.0, ARC, behind)) : TRACK;
    return float2(stroke(abs(length(p.xy) - 7.4), p.z), tone);
}
static float2 icon(int id, float3 p, float spin) {
    if (id == 1) return microphone(p);
    if (id == 2) return microphoneSlash(p);
    if (id == 3) return sparkle(p);
    if (id == 4) return clipboard(p);
    if (id == 5) return clipboardCrossed(p);
    if (id == 6) return check(p);
    if (id == 7) return lock(p);
    if (id == 8) return keyboard(p);
    if (id == 9) return returnKey(p);
    if (id == 10) return progressRing(p, spin);
    return float2(length(p) + 3.0, 1.0);
}

struct Scene {
    constant IndicatorIconUniforms &u;
    bool pickB;

    float3 localA(float3 p) const { return rotY(p - float3(u.centerA, 0.0), u.yawA) / u.sizeA; }
    float3 localB(float3 p) const { return rotY(p - float3(u.centerB, 0.0), u.yawB) / u.sizeB; }
    float distance(float3 p) const {
        return pickB ? icon(u.objectB, localB(p), u.spin).x * u.sizeB : icon(u.objectA, localA(p), u.spin).x * u.sizeA;
    }
    float albedo(float3 p) const { return pickB ? icon(u.objectB, localB(p), u.spin).y : icon(u.objectA, localA(p), u.spin).y; }
    float3 normalAt(float3 p) const {
        const float2 k = float2(1.0, -1.0); const float e = 0.015;
        return normalize(k.xyy * distance(p + k.xyy * e) + k.yyx * distance(p + k.yyx * e) + k.yxy * distance(p + k.yxy * e) + k.xxx * distance(p + k.xxx * e));
    }
};

struct IndicatorIconVertex { float4 position [[position]]; };

vertex IndicatorIconVertex indicatorIconVertex(uint index [[vertex_id]]) {
    const float2 corners[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
    return {float4(corners[index], 0, 1)};
}

fragment float4 indicatorIconFragment(IndicatorIconVertex in [[stage_in]], constant IndicatorIconUniforms &u [[buffer(0)]]) {
    // The playground's fragment coordinates count up from the bottom, as WebGL's do; the dot grid follows them.
    float2 f = float2(in.position.x, u.region.y - in.position.y);
    float2 pt = (f - u.region * 0.5) / u.scale - float2(u.pixelOffset);
    if (hashPixel(floor(f)) >= u.presence) return float4(0.0);
    Scene scene{u, step(hashPixel(floor(f) + float2(31.0, 57.0)), u.mixAmount) > 0.5};

    float pitch = 0.16; float3 rd = float3(0.0, -sin(pitch), -cos(pitch)), up = float3(0.0, cos(pitch), -sin(pitch));
    float3 ro = float3(pt.x, 0.0, 0.0) + up * pt.y - rd * 24.0;
    float t = 0.0, d = 1.0; bool hit = false;
    for (int i = 0; i < 80; i++) { float3 p = ro + rd * t; d = scene.distance(p); if (d < 0.01) { hit = true; break; } t += d * 0.85; if (t > 48.0) break; }

    bool lit = false;
    if (hit) {
        float3 p = ro + rd * t, n = scene.normalAt(p), light = normalize(float3(-0.45, 0.52, 0.72));
        float diffuse = max(dot(n, light), 0.0), specular = pow(max(dot(reflect(-light, n), -rd), 0.0), 14.0);
        lit = 0.1 + 1.08 * diffuse * scene.albedo(p) + 0.25 * specular > bayer(f);
    }
    // Premultiplied: lit dots are ink at full opacity.
    return lit ? float4(u.ink.rgb, 1.0) : float4(0.0);
}
