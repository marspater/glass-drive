#version 460 core
// Liquid Glass for one rounded surface, run on the GPU as a backdrop filter.
//
// The surface is a slab with a quarter-round bevel, described by a signed
// distance field. One set of surface normals drives everything: Snell
// refraction of the backdrop at both faces of the slab, and a Fresnel-weighted
// mirror of a simple lit room, pointer included. The backdrop
// arrives with the flat interior already frosted and the bevel only lightly
// blurred, so the bending is visible there.
//
// Mode 3 draws the surface's shadow instead: it darkens what lies around the
// slab, more over bright content than over dark.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 u_size;       // input texture size in pixels, set by the engine
uniform vec4 u_rect;       // surface rect in texture pixels: x, y, w, h
uniform float u_radius;    // corner radius, pixels
uniform float u_bevel;     // bevel width, pixels (shadow: blur extent)
uniform float u_thickness; // slab thickness, pixels (shadow: drop offset)
uniform float u_ior;       // index of refraction
uniform float u_dark;      // 1 dark appearance, 0 light
uniform float u_tint;      // base tint opacity (shadow: strength)
uniform float u_mode;      // 0 glass, 1 tint only, 2 coordinates, 3 shadow
uniform float u_scatter;   // interior scatter radius, pixels
uniform vec3 u_pointer;    // pointer x, y in texture pixels; z = strength
uniform sampler2D u_tex;

out vec4 frag_color;

const int kTaps = 24;
const float kGolden = 2.39996323;
const float kGap = 0.35; // air gap under the slab, in thicknesses

float sdRoundRect(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

// Every lookup stays inside the texture: near a window edge a bent or
// scattered tap would otherwise read transparent black and darken the rim.
vec4 tap(vec2 px) {
  vec2 inset = 0.5 / u_size;
  return texture(u_tex, clamp(px / u_size, inset, 1.0 - inset));
}

float schlick(float cosTheta, float f0) {
  return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  if (u_mode > 1.5 && u_mode < 2.5) {
    frag_color = vec4(fract(fc / 100.0), u_size.x / 4000.0, 1.0);
    return;
  }

  vec2 halfSize = u_rect.zw * 0.5;
  vec2 p = fc - u_rect.xy - halfSize;
  float r = min(u_radius, min(halfSize.x, halfSize.y));
  float d = sdRoundRect(p, halfSize, r);

  if (u_mode > 2.5) {
    // Shadow: only outside the slab, dropped down by u_thickness.
    vec4 bg = tap(fc);
    float dropped = sdRoundRect(p - vec2(0.0, u_thickness), halfSize, r);
    float fall = 1.0 - smoothstep(-u_bevel * 0.25, u_bevel, dropped);
    float outside = smoothstep(-1.0, 1.0, d);
    float a = max(bg.a, 1e-4);
    float shade = fall * fall * outside * u_tint *
        mix(0.35, 1.0, smoothstep(0.05, 0.75, luma(bg.rgb / a)));
    frag_color = vec4(bg.rgb * (1.0 - shade), bg.a + (1.0 - bg.a) * shade);
    return;
  }

  // Inside another offscreen pass (a fade) the surface's place is unknown:
  // tint what is there and leave the optics out.
  bool tintOnly = u_mode > 0.5;

  // Quarter-round bevel: the surface is vertical at the edge and flat once
  // `u_bevel` in. This normal is the one geometry everything below shares.
  float depth = max(-d, 0.0);
  // Eased into the flat face: a plain quarter circle stops curving at once
  // there, which reads as a faint line stamped inside the edge.
  float slope = tintOnly
      ? 0.0
      : 0.98 * pow(clamp(1.0 - depth / max(u_bevel, 1.0), 0.0, 1.0), 1.45);
  // Only the bevel faces anywhere; the flat face skips the four lookups.
  vec2 outward = vec2(0.0);
  if (slope > 0.0) {
    const float e = 1.0;
    vec2 g = vec2(
      sdRoundRect(p + vec2(e, 0.0), halfSize, r) -
          sdRoundRect(p - vec2(e, 0.0), halfSize, r),
      sdRoundRect(p + vec2(0.0, e), halfSize, r) -
          sdRoundRect(p - vec2(0.0, e), halfSize, r));
    outward = g / max(length(g), 1e-4);
  }
  vec3 n = normalize(vec3(outward * slope, sqrt(1.0 - slope * slope)));
  vec3 view = vec3(0.0, 0.0, -1.0);

  // Refraction (Snell) at both faces: a ray looking straight down bends as
  // it enters the top, crosses the slab, bends again as it leaves the flat
  // back, and crosses a short gap to the content. Past the critical angle
  // nothing leaves, and the ray lands where it met the back.
  vec3 inside = refract(view, n, 1.0 / u_ior);
  vec2 shift = inside.xy / max(-inside.z, 1e-3) * u_thickness;
  vec3 leaving = refract(inside, vec3(0.0, 0.0, 1.0), u_ior);
  if (dot(leaving, leaving) > 1e-6) {
    // At the critical angle the outgoing ray becomes tangent to the back
    // face. Fade its screen-space projection before total internal
    // reflection, instead of abruptly dropping a large displacement.
    float exitCos = max(-leaving.z, 0.0);
    float exitWeight = smoothstep(0.0, 0.25, exitCos);
    shift += leaving.xy / max(exitCos, 0.08) *
        (u_thickness * kGap * exitWeight);
  }

  // Scatter. The flat interior arrives already frosted (the engine blurs it
  // in its own pass, far cheaper per pixel than taps here), so only the
  // bevel and a short blend past it scatter in the shader: tight at the
  // edge so the refracted image stays readable, easing out to nothing where
  // the frosted interior takes over.
  float across = depth / max(u_bevel, 1.0);
  float scatter = across < 1.0
      ? u_scatter * mix(0.18, 0.45, across)
      : u_scatter * 0.45 *
          (1.0 - smoothstep(0.0, max(0.45 * u_scatter, 1e-3), depth - u_bevel));
  // With no known shape (a fade) the scatter has no bevel to follow.
  if (tintOnly) scatter = 0.0;
  vec4 at = tap((fc + shift));
  vec4 mid = at;
  if (scatter > 0.75) {
    // A rotated spiral of taps.
    float spin = 6.2831853 *
        fract(52.9829189 * fract(dot(fc, vec2(0.06711056, 0.00583715))));
    vec4 sum = vec4(0.0);
    for (int i = 0; i < kTaps; i++) {
      float fi = float(i);
      float rad = sqrt((fi + 0.5) / float(kTaps)) * scatter;
      float ang = fi * kGolden + spin;
      sum += tap((fc + shift + rad * vec2(cos(ang), sin(ang))));
    }
    mid = sum / float(kTaps);
  }
  vec3 col = mid.rgb;
  if (dot(shift, shift) > 0.25) {
    // Dispersion: red bends a little less than green, blue a little more.
    // These are single samples, not the scattered average. Suppress the
    // high-frequency correction as the scattering radius grows.
    float strength = 1.0 / (1.0 + 0.08 * scatter * scatter);
    col.r += strength * (tap(fc + shift * 0.90).r - at.r);
    col.b += strength * (tap(fc + shift * 1.10).b - at.b);
  }
  // The backdrop is premultiplied and may be see-through (window glass
  // behind the view): keep its alpha so the slab never turns opaque there.
  float alpha = mid.a;

  // Vibrancy, then a tint that thickens over content that would fight text.
  // Judged on the colour itself, not on colour times coverage: a bright but
  // see-through backdrop is still bright.
  float lum = luma(col) / max(alpha, 1e-4);
  col = mix(vec3(lum * alpha), col, 1.25);
  vec3 tintColor = mix(vec3(0.97, 0.975, 0.985), vec3(0.085, 0.095, 0.118), u_dark);
  float busy = smoothstep(0.15, 0.75, lum);
  float tint = u_tint * mix(mix(1.30, 0.80, busy), mix(0.80, 1.22, busy), u_dark);
  tint = clamp(tint, 0.0, 0.96);
  col = mix(col, tintColor, tint);
  alpha = mix(alpha, 1.0, tint);

  // Edge darkening: the slab absorbs most where the bevel is steepest.
  float edge = tintOnly ? 0.0 : exp(-depth / max(u_bevel * 0.22, 1.0));
  col *= 1.0 - edge * mix(0.20, 0.10, u_dark);

  // Reflection: the top face mirrors a simple room, by as much as Fresnel
  // says a surface that steep reflects. The room is dim, with a large soft
  // box at the upper left, a weaker one opposite, and the pointer as a low
  // lamp. On the bevel's inner face the lamp counts too, at under half
  // strength, so a cursor resting on the surface still lights its rim.
  float highlight = 0.0;
  if (!tintOnly) {
    float f0 = pow((u_ior - 1.0) / (u_ior + 1.0), 2.0);
    vec3 up = reflect(view, n);
    float ambient = 0.55 * (0.70 + 0.30 * clamp(-up.y, 0.0, 1.0));
    float key = 11.0 *
        pow(max(dot(up, normalize(vec3(-0.45, -0.80, 0.75))), 0.0), 9.0);
    float fill = 3.0 *
        pow(max(dot(up, normalize(vec3(0.50, 0.80, 0.55))), 0.0), 7.0);
    vec2 toPointer = u_pointer.xy - fc;
    float reach = max(u_bevel * 14.0, 1.0);
    // Reaches nothing past 2.5 reaches, so the app need not redraw for a
    // pointer that far from every surface.
    float fade = clamp(1.0 - dot(toPointer, toPointer) / (6.25 * reach * reach), 0.0, 1.0);
    vec3 lampDir = normalize(vec3(toPointer, reach * 0.06));
    vec3 upInner = reflect(view, vec3(-n.xy, n.z));
    // Bevel only: on the flat face it would put a white dot under the cursor.
    float lamp = 26.0 * u_pointer.z * fade * fade * smoothstep(0.05, 0.40, slope) *
        (pow(max(dot(up, lampDir), 0.0), 40.0) +
         0.45 * pow(max(dot(upInner, lampDir), 0.0), 40.0));
    // Compressed, so a strong light rolls off toward white instead of
    // clipping to it.
    highlight = 1.0 - exp(-schlick(n.z, f0) * (ambient + key + fill + lamp));
  }
  // The mirror is laid over the slab, so it adds coverage by the same share.
  vec3 room = mix(vec3(1.0), vec3(0.86, 0.91, 1.0), u_dark);
  col = mix(col, room, highlight);
  alpha = mix(alpha, 1.0, highlight);

  frag_color = vec4(clamp(col, 0.0, alpha), alpha);
}
