#version 460 core
// EXPERIMENT, dev builds only (--dart-define=GLASS_RT=true): Liquid Glass as
// a small Monte Carlo path tracer in the fragment shader.
//
// The scene is a solid slab with a flat back, a flat top and a quarter-round
// bevel, hovering a short gap above the window's content. Each pixel averages
// kPaths light paths on the bevel, traced backwards from the eye (the flat
// face has a closed form and is not sampled):
//   - the top face splits each path by Fresnel into a mirror bounce (which
//     sees the room's lights, or, off the steep rim, the content beside the
//     slab) and a refracted path into the glass;
//   - inside, the path runs to the back face, where it splits by Fresnel
//     again: most leaves toward the content, the rest (all of it past the
//     critical angle) reflects and may bounce between the faces, up to
//     kBounces times in all;
//   - Beer-Lambert absorption follows the distance travelled in the glass;
//   - each path carries one of three wavelengths with its own index of
//     refraction, which is where the colour fringes come from;
//   - a slightly rough top face and a frosted back face spread the paths.
// It is not hardware ray tracing, and nothing accumulates between frames.
//
// Uniform slots, the tint-only, coordinate and shadow modes match
// liquid_glass.frag, so the same Dart code drives either shader.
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
uniform float u_scatter;   // back-face scatter radius, pixels
uniform vec3 u_pointer;    // pointer x, y in texture pixels; z = strength
uniform vec4 u_tint_color; // tokenized tint RGB + active flag (a > 0.5)
uniform float u_specular_ambient; // room ambient; negative uses the built-in default
uniform sampler2D u_tex;

out vec4 frag_color;

const int kPaths = 15;  // per pixel, per frame; a multiple of the 3 wavelengths
const int kBounces = 3;
const float kGolden = 2.39996323;
const float kTopRoughness = 0.035; // spread of the top face's normals
const float kGap = 0.6;            // air gap under the slab, in thicknesses
const float kDispersion = 0.02;    // index step between wavelengths

float sdRoundRect(vec2 p, vec2 halfSize, float r) {
  vec2 q = abs(p) - halfSize + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// Signed distance to the slab's outline at a window position.
float field(vec2 w) {
  vec2 hs = u_rect.zw * 0.5;
  return sdRoundRect(w - u_rect.xy - hs, hs, min(u_radius, min(hs.x, hs.y)));
}

// Which way is out of the outline at a window position.
vec2 outwardAt(vec2 w) {
  const float e = 1.0;
  vec2 g = vec2(field(w + vec2(e, 0.0)) - field(w - vec2(e, 0.0)),
                field(w + vec2(0.0, e)) - field(w - vec2(0.0, e)));
  return g / max(length(g), 1e-4);
}

float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

// Every lookup stays inside the texture: near a window edge a bent or
// scattered tap would otherwise read transparent black and darken the rim.
vec4 tap(vec2 px) {
  vec2 inset = 0.5 / u_size;
  return texture(u_tex, clamp(px / u_size, inset, 1.0 - inset));
}

// How steep the top face is `depth` in from the outline: 1 at the edge,
// 0 on the flat. The bevel is a quarter circle of radius `bevel`.
float steepness(float depth, float bevel) {
  return clamp(1.0 - depth / bevel, 0.0, 0.98);
}

// Height of the top face above the back face.
float topHeight(float steep, float bevel) {
  return u_thickness - bevel + bevel * sqrt(1.0 - steep * steep);
}

float schlick(float cosTheta, float f0) {
  return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

// Light arriving from the room in direction `dir` (z toward the viewer): a
// dim room, a large soft box at the upper left, a weaker fill opposite it,
// and the pointer as a low lamp. The boxes are wide, as windows are, so the
// bevel carries a band of light and not a pinpoint.
vec3 room(vec3 dir, vec2 toPointer, float reach, float onBevel) {
  float ambientBase = u_specular_ambient >= 0.0 ? u_specular_ambient : mix(0.55, 0.14, u_dark);
  float ambient = ambientBase * (0.55 + 0.45 * clamp(-dir.y, 0.0, 1.0));
  float key = 11.0 *
      pow(max(dot(dir, normalize(vec3(-0.45, -0.80, 0.75))), 0.0), 9.0);
  float fill = 3.0 *
      pow(max(dot(dir, normalize(vec3(0.50, 0.80, 0.55))), 0.0), 7.0);
  // Reaches nothing past 2.5 reaches, so the app need not redraw for a
  // pointer that far from every surface.
  float fade = clamp(1.0 - dot(toPointer, toPointer) / (6.25 * reach * reach), 0.0, 1.0);
  float near = u_pointer.z * fade * fade;
  // Bevel only: on the flat face a lamp overhead is a white dot under the
  // cursor.
  float lamp = 26.0 * near * onBevel *
      pow(max(dot(dir, normalize(vec3(toPointer, reach * 0.06))), 0.0), 40.0);
  return vec3(ambient + key + fill + lamp) *
      mix(vec3(1.0), vec3(0.86, 0.91, 1.0), u_dark);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  float d = field(fc);
  vec4 outColor = vec4(0.0);

  if (u_mode > 1.5 && u_mode < 2.5) {
    outColor = vec4(fract(fc / 100.0), u_size.x / 4000.0, 1.0);
  } else if (u_mode > 2.5) {
    // Shadow: only outside the slab, dropped down by u_thickness.
    vec4 bg = tap(fc);
    float dropped = field(fc - vec2(0.0, u_thickness));
    float fall = 1.0 - smoothstep(-u_bevel * 0.25, u_bevel, dropped);
    float outside = smoothstep(-1.0, 1.0, d);
    float a = max(bg.a, 1e-4);
    float shade = fall * fall * outside * u_tint *
        mix(0.35, 1.0, smoothstep(0.05, 0.75, luma(bg.rgb / a)));
    outColor = vec4(bg.rgb * (1.0 - shade), bg.a + (1.0 - bg.a) * shade);
  } else {
    // Inside another offscreen pass (a fade) the surface's place is unknown:
    // treat the slab as flat everywhere, so only scatter and tint remain.
    bool tintOnly = u_mode > 0.5;

    float safeThickness = max(u_thickness, 1e-4);
    float bevel = max(min(u_bevel, u_thickness), 1.0);
    float depth = max(-d, 0.0);
    float steep = tintOnly ? 0.0 : steepness(depth, bevel);
    vec2 outward = steep > 0.0 ? outwardAt(fc) : vec2(0.0);
    vec3 n = normalize(vec3(outward * steep, sqrt(1.0 - steep * steep)));
    float z0 = topHeight(steep, bevel);
    float gap = u_thickness * kGap;
    float onBevel = smoothstep(0.05, 0.40, steep);
    vec2 toPointer = u_pointer.xy - fc;
    float reach = max(u_bevel * 14.0, 1.0);
    // Back-face scatter. The flat interior arrives already frosted (the engine blurs it
    // in its own pass, far cheaper per pixel than taps here), so only the
    // bevel and a short blend past it scatter in the shader: tight at the
    // edge so the refracted image stays readable, easing out to nothing where
    // the frosted interior takes over.
    float across = depth / bevel;
    float scatter = across < 1.0
        ? u_scatter * mix(0.18, 0.45, across)
        : u_scatter * 0.45 *
            (1.0 - smoothstep(0.0, max(0.45 * u_scatter, 1e-3), depth - bevel));
    // Smoky in dark mode, nearly clear in light: absorbed per thickness.
    vec3 absorb = mix(vec3(0.050, 0.045, 0.040), vec3(0.16, 0.14, 0.11), u_dark);

    float noise = fract(52.9829189 * fract(dot(fc, vec2(0.06711056, 0.00583715))));
    float spin = 6.2831853 * noise;

    // With no known shape (a fade) the scatter has no bevel to follow.
    if (tintOnly) scatter = 0.0;

    vec3 defaultTint = mix(vec3(0.985, 0.990, 1.0), vec3(0.085, 0.095, 0.122), u_dark);
    vec3 tintColor = u_tint_color.a > 0.5 ? u_tint_color.rgb : defaultTint;

    if (steep <= 0.0) {
      // On the flat every path runs the same way: straight down, straight
      // out, differing only in where the frosted back sends it. That has a
      // closed form, so the path budget goes to the bevel, where paths differ.
      float f0 = pow((u_ior - 1.0) / (u_ior + 1.0), 2.0);
      float bounce = f0;
      vec4 seen = tap(fc);
      if (scatter > 0.75) {
        seen = vec4(0.0);
        for (int i = 0; i < kPaths; i++) {
          float fi = float(i);
          float ang = fi * kGolden + spin;
          seen += tap((fc + scatter * sqrt((fi + 0.5) / float(kPaths)) *
              vec2(cos(ang), sin(ang))));
        }
        seen /= float(kPaths);
      }
      float keep = 1.0 - bounce;
      vec3 straight = clamp(seen.rgb * exp(-absorb) * keep, 0.0, seen.a * keep);
      vec3 glint = room(vec3(0.0, 0.0, 1.0), toPointer, reach, 0.0) * bounce;
      // Judged on the colour itself, not on colour times coverage.
      float cover = max(seen.a * keep, 1e-4);
      float lum = luma(straight) / cover;
      vec3 c = clamp(mix(vec3(lum * cover), straight, 1.25), 0.0, seen.a * keep);
      float busy = smoothstep(0.15, 0.75, lum);
      float clash = mix(1.0 - busy, busy, u_dark);
      float lowScale = mix(0.82, 1.0, smoothstep(0.70, 0.90, u_tint));
      float baseTint = u_tint * mix(lowScale, 1.38, clash);
      float wcagFloor = mix(0.62, 0.68, u_dark) * smoothstep(0.0, 0.15, u_tint) * clash;
      float tint = clamp(max(baseTint, wcagFloor), 0.0, 0.96);
      c = mix(c, tintColor * keep, tint) + glint;
      float a = clamp(mix(seen.a * keep, keep, tint) + bounce, 0.0, 1.0);
      outColor = vec4(clamp(c, 0.0, a), a);
    } else {

  vec3 view = vec3(0.0, 0.0, -1.0);
  vec4 through = vec4(0.0); // refracted paths
  vec4 mirror = vec4(0.0);  // mirror bounces off the top face
  float kept = 0.0;         // share of light that went through

  for (int i = 0; i < kPaths; i++) {
    float fi = float(i);
    float ang = fi * kGolden + spin;
    vec2 disc = sqrt((fi + 0.5) / float(kPaths)) * vec2(cos(ang), sin(ang));
    float xi = fract(fi * 0.61803399 + noise);

    // One wavelength per path; together the three weights sum to white.
    float band = mod(fi, 3.0);
    float ior = u_ior + (band - 1.0) * kDispersion;
    vec3 weight = vec3(0.6) + 1.2 * vec3(
        step(band, 0.5), step(0.5, band) * step(band, 1.5), step(1.5, band));
    float f0 = pow((ior - 1.0) / (ior + 1.0), 2.0);

    // Top face, with a microfacet drawn from its roughness. The three
    // wavelengths of a triplet share one facet: with a facet each, one
    // colour can catch a bright light the others miss, and a white
    // highlight comes out speckled with colour.
    float triplet = floor(fi / 3.0);
    float turn = triplet * kGolden + 1.7 * spin;
    vec2 facet = sqrt((triplet + 0.5) / float(kPaths / 3)) *
        vec2(cos(turn), sin(turn));
    vec3 m = normalize(vec3(n.xy + kTopRoughness * facet, n.z));
    float fresnel = tintOnly ? 0.0 : schlick(m.z, f0);

    // Mirror branch: up into the room, or down onto the content beside the
    // slab when the face is steep enough to throw the ray below the horizon.
    vec4 mirrored = vec4(0.0);
    if (fresnel > 0.0) {
      vec3 up = reflect(view, m);
      if (up.z > 0.0) {
        mirrored = vec4(room(up, toPointer, reach, onBevel), 1.0);
      } else {
        vec2 land = fc + up.xy / max(-up.z, 0.08) * (z0 + gap);
        mirrored = tap(land);
      }
    }

    // Refracted branch: follow the path through the glass. `banded` gathers
    // light in this path's wavelength, `white` light gathered for the whole
    // triplet, and `carry` is the share of the path still travelling.
    vec3 dir = refract(view, m, 1.0 / ior);
    vec3 pos = vec3(fc, z0);
    float travelled = 0.0;
    vec4 banded = vec4(0.0);
    vec4 white = vec4(0.0);
    float carry = 1.0;
    bool forTriplet = false;
    bool alive = true;
    for (int b = 0; b < kBounces; b++) {
      if (alive) {
        xi = fract(xi * 1.61803399 + 0.27182818);
        vec4 found = vec4(0.0);
        bool out_ = false;
        if (dir.z < 0.0) {
          // Down to the back face.
          float t = pos.z / max(-dir.z, 0.05);
          vec2 q = pos.xy + dir.xy * t;
          travelled += t;
          float over = field(q);
          if (over > 0.0) {
            // Crossed the side wall on the way: it pipes the light back in.
            // The wall's direction is taken where the path met it, since
            // round a corner it is not the one at the entry pixel.
            vec2 wall = outwardAt(q);
            q -= 2.0 * over * wall;
            dir.xy -= 2.0 * max(dot(dir.xy, wall), 0.0) * wall;
          }
          pos = vec3(q, 0.0);
          vec3 leaving = refract(dir, vec3(0.0, 0.0, 1.0), ior);
          bool trapped = dot(leaving, leaving) < 1e-6;
          float back = trapped ? 1.0 : schlick(-leaving.z, f0);
          // Out through the frosted back, across the gap, onto the content.
          vec2 land = q + leaving.xy / max(-leaving.z, 0.08) * gap +
              scatter * disc;
          if (b == 0 && !trapped) {
            // First meeting with the back face: split by Fresnel, as at the
            // top, instead of tossing a coin. A coin toss here is what
            // stipples the bevel. One path in three then follows the
            // reflected share upward on behalf of its triplet.
            vec4 lit = tap(land);
            banded += vec4(lit.rgb * exp(-absorb * travelled / safeThickness),
                           lit.a) * (1.0 - back);
            // The middle wavelength, whose index is the unshifted one.
            if (band > 0.5 && band < 1.5) {
              carry = 3.0 * back;
              forTriplet = true;
              dir.z = -dir.z;
            } else {
              alive = false;
            }
          } else if (xi < back) {
            dir.z = -dir.z; // total internal reflection, or a lucky bounce
          } else {
            found = tap(land);
            out_ = true;
          }
        } else {
          // Up to the top face from inside: bisect for where it is met.
          float lo = 0.0;
          float hi = (u_thickness - pos.z) / max(dir.z, 0.05);
          for (int s = 0; s < 8; s++) {
            float mid = 0.5 * (lo + hi);
            vec3 at = pos + dir * mid;
            float inside = -field(at.xy);
            bool below = inside > 0.0 &&
                at.z < topHeight(steepness(inside, bevel), bevel);
            lo = below ? mid : lo;
            hi = below ? hi : mid;
          }
          pos += dir * hi;
          travelled += hi;
          float st = steepness(max(-field(pos.xy), 0.0), bevel);
          vec3 nt = normalize(vec3(outwardAt(pos.xy) * st, sqrt(1.0 - st * st)));
          vec3 leaving = refract(dir, -nt, ior);
          bool trapped = dot(leaving, leaving) < 1e-6;
          float top = trapped ? 1.0 : schlick(dot(leaving, nt), f0);
          if (xi < top) {
            dir = reflect(dir, nt);
          } else {
            // Out into the room: this is room light the slab carried here.
            // Clamped, or one lucky path at the soft box is a white speck.
            found = vec4(min(room(leaving, toPointer, reach, onBevel), vec3(2.0)), 1.0);
            out_ = true;
          }
        }
        if (out_) {
          found = vec4(found.rgb * exp(-absorb * travelled / safeThickness), found.a) * carry;
          if (forTriplet) {
            white += found;
          } else {
            banded += found;
          }
          alive = false;
        }
      }
    }
    if (alive) {
      // Still inside after the last bounce: let it out where it stands. Left
      // as absorbed it would put opaque black specks on the steepest rim.
      vec4 last = tap(pos.xy);
      last = vec4(last.rgb * exp(-absorb * travelled / safeThickness), last.a) * carry;
      if (forTriplet) {
        white += last;
      } else {
        banded += last;
      }
    }

    through += (vec4(banded.rgb * weight, banded.a) + white) * (1.0 - fresnel);
    mirror += vec4(mirrored.rgb * weight, mirrored.a) * fresnel;
    kept += 1.0 - fresnel;
  }
  through /= float(kPaths);
  mirror /= float(kPaths);
  kept /= float(kPaths);

      // The backdrop is premultiplied and may be see-through (window glass
      // behind the view): keep its alpha so the slab never turns opaque there.
      float alpha = through.a;
      vec3 col = clamp(through.rgb, 0.0, alpha);

      // Vibrancy, then a thin coat of tint on what came through the glass,
      // thicker over content that would fight text. Reflections sit on top of
      // the coat. The optics above stay physical; this keeps labels readable.
      float lum = luma(col) / max(alpha, 1e-4);
      col = clamp(mix(vec3(lum * alpha), col, 1.25), 0.0, alpha);
      float busy = smoothstep(0.15, 0.75, lum);
      float clash = mix(1.0 - busy, busy, u_dark);
      float interior = smoothstep(0.25, 0.95, across);
      float lowScale = mix(0.82, 1.0, smoothstep(0.70, 0.90, u_tint));
      float baseTint = u_tint * mix(lowScale, 1.38, clash);
      float wcagFloor = mix(0.62, 0.68, u_dark) * smoothstep(0.0, 0.15, u_tint) * clash * interior;
      float tint = clamp(max(baseTint, wcagFloor), 0.0, 0.96);
      col = mix(col, tintColor * kept, tint) + mirror.rgb;
      alpha = clamp(mix(alpha, kept, tint) + mirror.a, 0.0, 1.0);

      outColor = vec4(clamp(col, 0.0, alpha), alpha);
    }
  }

  frag_color = outColor;
}
