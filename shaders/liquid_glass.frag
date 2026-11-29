#version 460 core
// Liquid Glass for one rounded surface, run on the GPU as a backdrop filter.
//
// The surface is a slab with a quarter-round bevel, described by a signed
// distance field. One set of surface normals drives everything: Snell
// refraction of the backdrop at both faces of the slab, and a Fresnel-weighted
// mirror of a simple lit room, pointer included. The backdrop arrives
// frosted once, rim and face alike, so the rim lenses the same blurred
// image the face shows: one material, not a frosted panel with a gasket.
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
uniform float u_scatter;   // rim scatter radius at the outer edge, pixels
uniform vec3 u_pointer;    // pointer x, y in texture pixels; z = strength
uniform vec4 u_tint_color; // tokenized tint RGB + active flag (a > 0.5)
uniform float u_specular_ambient; // room ambient; negative uses the built-in default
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

// Glass lookups stay inside the surface: the engine only frosts the backdrop
// under the clip, and a tap past the edge would read unfrosted, or empty,
// texels that then show through as a hard-edged patch of sharp backdrop.
vec4 tapIn(vec2 px) {
  return tap(clamp(px, u_rect.xy + 0.5, u_rect.xy + u_rect.zw - 0.5));
}

float schlick(float cosTheta, float f0) {
  return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  vec4 outColor = vec4(0.0);

  if (u_mode > 1.5 && u_mode < 2.5) {
    outColor = vec4(fract(fc / 100.0), u_size.x / 4000.0, 1.0);
  } else {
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
      outColor = vec4(bg.rgb * (1.0 - shade), bg.a + (1.0 - bg.a) * shade);
    } else {
      // Inside another offscreen pass (a fade) the surface's place is unknown:
      // tint what is there and leave spatial optics out.
      bool tintOnly = u_mode > 0.5;

      // Quarter-round bevel: the surface is vertical at the edge and flat once
      // `u_bevel` in. This normal is the one geometry everything below shares.
      float depth = max(-d, 0.0);
      float across = clamp(depth / max(u_bevel, 1.0), 0.0, 1.0);
      // Eased into the flat face with zero slope and zero curvature change at
      // `u_bevel`, so the lensing fades into the face without a kink.
      float slope = tintOnly ? 0.0 : 0.98 * pow(1.0 - across, 2.0);
      // Which way is out. Only the rim uses it: inside the shape it flips
      // along the medial axis (a bar's mid-line, the diagonals in from each
      // corner), so nothing on the face may depend on it.
      vec2 outward = vec2(0.0);
      if (!tintOnly) {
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
      // A slab cannot be thinner than nothing: a negative thickness would
      // bend light outward, past the edge.
      float thickness = max(u_thickness, 0.0);
      vec2 shift = inside.xy / max(-inside.z, 1e-3) * thickness;
      vec3 leaving = refract(inside, vec3(0.0, 0.0, 1.0), u_ior);
      if (dot(leaving, leaving) > 1e-6) {
        // At the critical angle the outgoing ray becomes tangent to the back
        // face. Fade its screen-space projection before total internal
        // reflection, instead of abruptly dropping a large displacement.
        float exitCos = max(-leaving.z, 0.0);
        float exitWeight = smoothstep(0.0, 0.25, exitCos);
        shift += leaving.xy / max(exitCos, 0.08) *
            (thickness * kGap * exitWeight);
      }

      // The backdrop arrives frosted by one blur over the whole surface. The
      // rim adds a little scatter where it bends light hardest, so the
      // squeezed image there stays as soft as the face; it eases to nothing
      // with the slope, so there is no line where it ends.
      float scatter = u_scatter * slope;
      vec4 at = tintOnly ? tap(fc) : tapIn(fc + shift);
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
          sum += tapIn(fc + shift + rad * vec2(cos(ang), sin(ang)));
        }
        mid = sum / float(kTaps);
      }
      // The backdrop is premultiplied and may be see-through (window glass
      // behind the view): keep its alpha so the slab never turns opaque there.
      float alpha = mid.a;
      vec3 col = mid.rgb;
      if (dot(shift, shift) > 0.25 && alpha > 1e-4) {
        // Dispersion: red bends a little less than green, blue a little more.
        // The input is already frosted, so single samples agree with the
        // scattered average up to the rim's own scatter; damp them by that
        // and keep premultiplied [0, alpha] bounds.
        vec4 tapR = tapIn(fc + shift * 0.90);
        vec4 tapB = tapIn(fc + shift * 1.10);
        float dispMix = 1.0 / (1.0 + 0.08 * scatter * scatter);
        float rDelta = (tapR.r / max(tapR.a, 1e-4) - at.r / max(at.a, 1e-4)) * alpha;
        float bDelta = (tapB.b / max(tapB.a, 1e-4) - at.b / max(at.a, 1e-4)) * alpha;
        col.r += rDelta * dispMix;
        col.b += bDelta * dispMix;
      }
      col = clamp(col, 0.0, alpha);

      // Vibrancy, then one tint for the whole slab, rim included, that
      // thickens over content that clashes with the foreground so text on
      // the glass keeps its contrast.
      float lum = luma(col) / max(alpha, 1e-4);
      col = clamp(mix(vec3(lum * alpha), col, 1.25), 0.0, alpha);
      vec3 defaultTint = mix(vec3(0.985, 0.990, 1.0), vec3(0.085, 0.095, 0.122), u_dark);
      vec3 tintColor = u_tint_color.a > 0.5 ? u_tint_color.rgb : defaultTint;
      float busy = smoothstep(0.15, 0.75, lum);
      float clash = mix(1.0 - busy, busy, u_dark);
      float lowScale = mix(0.82, 1.0, smoothstep(0.70, 0.90, u_tint));
      float baseTint = u_tint * mix(lowScale, 1.38, clash);
      float wcagFloor = mix(0.62, 0.68, u_dark) * smoothstep(0.0, 0.15, u_tint) * clash;
      float tint = clamp(max(baseTint, wcagFloor), 0.0, 0.96);
      col = mix(col, tintColor, tint);
      alpha = mix(alpha, 1.0, tint);

      // Edge darkening: a faint absorption where the slab is steepest, not
      // an outline.
      float edge = tintOnly ? 0.0 : slope * slope;
      col *= 1.0 - edge * mix(0.07, 0.03, u_dark);

      // Reflection: the top face mirrors a simple room, by as much as Fresnel
      // says a surface that steep reflects. Even in tintOnly mode, keep the
      // flat-face ambient/room Fresnel reflection so fades never snap.
      float f0 = pow((u_ior - 1.0) / (u_ior + 1.0), 2.0);
      vec3 up = reflect(view, n);
      // u_dark is a 0/1 flag; select rather than mix so the default equals
      // the spec's 0.14 / 0.55 bit for bit.
      float ambientBase = u_specular_ambient >= 0.0
          ? u_specular_ambient
          : (u_dark > 0.5 ? 0.14 : 0.55);
      float ambient = ambientBase * (0.70 + 0.30 * clamp(-up.y, 0.0, 1.0));
      vec3 keyDir = normalize(vec3(-0.45, -0.80, 0.75));
      float key = 6.0 * pow(max(dot(up, keyDir), 0.0), 9.0);
      float fill = 2.0 *
          pow(max(dot(up, normalize(vec3(0.50, 0.80, 0.55))), 0.0), 7.0);
      float lamp = 0.0;
      float rim = 0.0;
      if (!tintOnly) {
        vec2 toPointer = u_pointer.xy - fc;
        float reach = max(u_bevel * 14.0, 1.0);
        // Reaches nothing past 2.5 reaches, so the app need not redraw for a
        // pointer that far from every surface.
        float fade = clamp(1.0 - dot(toPointer, toPointer) / (6.25 * reach * reach), 0.0, 1.0);
        vec3 lampDir = normalize(vec3(toPointer, reach * 0.06));
        vec3 upInner = reflect(view, vec3(-n.xy, n.z));
        // Bevel only: on the flat face it would put a white dot under the cursor.
        lamp = 26.0 * u_pointer.z * fade * fade * smoothstep(0.05, 0.40, slope) *
            (pow(max(dot(up, lampDir), 0.0), 40.0) +
             0.45 * pow(max(dot(upInner, lampDir), 0.0), 40.0));
        // The edge itself: a thin line where the key light grazes the rim,
        // brightest facing the light and fainter opposite, where it comes
        // back through the slab.
        vec2 keyXY = normalize(keyDir.xy);
        float facing = dot(outward, keyXY);
        float line = exp(-depth / max(u_bevel * 0.07, 0.5));
        // A soft sheen carries the same light across the face, so rim and
        // face read as lit together: a plain linear ramp toward the lit
        // corner, smooth everywhere in the shape.
        float toward = dot(p / max(halfSize, vec2(1.0)), keyXY) /
            (abs(keyXY.x) + abs(keyXY.y));
        float sheen = 0.5 + 0.5 * toward;
        rim = line * (0.55 * pow(max(facing, 0.0), 1.5) + 0.22 * pow(max(-facing, 0.0), 1.5)) +
            0.05 * sheen * sheen;
      }
      // Compressed, so a strong light rolls off toward white instead of
      // clipping to it.
      float highlight = 1.0 - exp(-schlick(n.z, f0) * (ambient + key + fill + lamp) - rim);
      // The mirror is laid over the slab, so it adds coverage by the same share.
      vec3 room = mix(vec3(1.0), vec3(0.86, 0.91, 1.0), u_dark);
      col = mix(col, room, highlight);
      alpha = mix(alpha, 1.0, highlight);

      outColor = vec4(clamp(col, 0.0, alpha), alpha);
    }
  }

  frag_color = outColor;
}
