#version 460 core
// Custom Liquid Glass convex lens shader for circular video-card play buttons.
//
// Models a domed crystal droplet over a video thumbnail:
//   - Spherical center magnification smoothly transitioning into a steep
//     meniscus bevel at the rim.
//   - Snell refraction with subtle RGB chromatic dispersion along the rim.
//   - Adaptive dark-crystal absorption over bright video frames so the white
//     play glyph stays legible while remaining jewel-clear over dark frames.
//   - Fresnel specular reflections, upper-left key crescent, opposing caustic
//     rim glow, and pointer-reactive highlight (off under Reduce Motion).
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 u_size;      // 0-1: input texture size in physical pixels (engine)
uniform vec4 u_rect;      // 2-5: circle bounding box in physical pixels (x, y, w, h)
uniform float u_ior;      // 6: index of refraction (e.g. 1.52)
uniform float u_strength; // 7: lens refraction curvature strength (0..1)
uniform float u_mode;     // 8: 0 full convex lens, 1 offscreen tint-only (fade)
uniform vec3 u_pointer;   // 9-11: pointer x, y in physical pixels; z = active
uniform sampler2D u_tex;

out vec4 frag_color;

float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

vec4 tap(vec2 px) {
  vec2 safeSize = max(u_size, vec2(1.0));
  vec2 inset = 0.5 / safeSize;
  return texture(u_tex, clamp(px / safeSize, inset, 1.0 - inset));
}

// Keep refracted samples inside the clipped circle's frosted backdrop box.
vec4 tapIn(vec2 px) {
  vec2 lo = u_rect.xy + 0.5;
  vec2 hi = max(u_rect.xy + u_rect.zw - 0.5, lo);
  return tap(clamp(px, lo, hi));
}

float schlick(float cosTheta, float f0) {
  return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  vec2 halfSize = max(u_rect.zw * 0.5, vec2(1.0));
  vec2 center = u_rect.xy + halfSize;
  float radius = max(min(halfSize.x, halfSize.y), 1.0);

  vec2 rel = fc - center;
  vec2 v = rel / radius;
  float r = length(v);
  float clampedR = clamp(r, 0.0, 1.0);

  bool tintOnly = u_mode > 0.5;
  float strength = clamp(u_strength, 0.0, 1.0);

  // Convex droplet profile: gentle dome across the center, steeper meniscus
  // bevel toward the circular rim.
  float dome = (0.24 * clampedR + 0.74 * pow(clampedR, 3.0)) * strength;
  float slope = tintOnly ? 0.0 : clamp(dome, 0.0, 0.96);
  vec2 outward = r > 1e-4 ? (v / r) : vec2(0.0);
  vec3 n = normalize(vec3(outward * slope, sqrt(max(1.0 - slope * slope, 1e-4))));
  vec3 view = vec3(0.0, 0.0, -1.0);

  // Snell refraction through the convex droplet.
  float ior = max(u_ior, 1.01);
  vec3 inside = refract(view, n, 1.0 / ior);
  float opticalDepth = radius * 0.68;
  vec2 shift = tintOnly
      ? vec2(0.0)
      : (inside.xy / max(-inside.z, 0.14)) * opticalDepth;

  // Sample refracted backdrop with subtle RGB chromatic dispersion on the rim.
  vec4 centerTap = tintOnly ? tap(fc) : tapIn(fc + shift);
  float alpha = centerTap.a;
  vec3 col = centerTap.rgb;
  if (!tintOnly && dot(shift, shift) > 0.15 && alpha > 1e-4) {
    float disp = 0.09 * smoothstep(0.30, 1.0, clampedR);
    vec4 tapR = tapIn(fc + shift * (1.0 - disp));
    vec4 tapB = tapIn(fc + shift * (1.0 + disp));
    float rNorm = tapR.r / max(tapR.a, 1e-4);
    float gNorm = centerTap.g / max(alpha, 1e-4);
    float bNorm = tapB.b / max(tapB.a, 1e-4);
    col = vec3(rNorm, gNorm, bNorm) * alpha;
  }
  col = clamp(col, 0.0, alpha);

  // Gentle vibrancy so video frames glow through the glass droplet.
  float lum = luma(col) / max(alpha, 1e-4);
  col = clamp(mix(vec3(lum * alpha), col, 1.20), 0.0, alpha);

  // Adaptive dark crystal absorption: stays jewel-clear over dark footage and
  // deepens smoothly over bright footage so the white play icon stays crisp.
  float brightFrame = smoothstep(0.22, 0.82, lum);
  float tint = mix(0.24, 0.54, brightFrame);
  vec3 crystalTint = vec3(0.055, 0.068, 0.095);
  col = mix(col, crystalTint, tint);
  alpha = mix(alpha, 1.0, tint);

  // Subtle rim absorption for liquid depth near the outer edge.
  if (!tintOnly) {
    col *= 1.0 - 0.10 * slope * slope;
  }

  // Fresnel reflections, upper-left specular crescent, opposing caustic bounce,
  // and pointer-reactive lamp.
  float f0 = pow((ior - 1.0) / (ior + 1.0), 2.0);
  vec3 up = reflect(view, n);
  vec3 keyDir = normalize(vec3(-0.48, -0.78, 0.72));
  vec3 fillDir = normalize(vec3(0.52, 0.76, 0.54));

  float ambient = 0.18 * (0.65 + 0.35 * clamp(-up.y, 0.0, 1.0));
  float key = 5.4 * pow(max(dot(up, keyDir), 0.0), 10.0);
  float fill = 1.9 * pow(max(dot(up, fillDir), 0.0), 7.0);

  float lamp = 0.0;
  float rim = 0.0;
  if (!tintOnly) {
    vec2 toPointer = u_pointer.xy - fc;
    float reach = max(radius * 4.5, 1.0);
    float fade = clamp(
        1.0 - dot(toPointer, toPointer) / (6.25 * reach * reach), 0.0, 1.0);
    vec3 lampDir = normalize(vec3(toPointer, reach * 0.12));
    vec3 upInner = reflect(view, vec3(-n.xy, n.z));
    lamp = 18.0 * u_pointer.z * fade * fade * smoothstep(0.08, 0.55, slope) *
        (pow(max(dot(up, lampDir), 0.0), 28.0) +
         0.45 * pow(max(dot(upInner, lampDir), 0.0), 28.0));

    // Specular meniscus ring: bright crescent facing the key light, softer
    // internal caustic bounce on the opposite rim.
    vec2 keyXY = normalize(keyDir.xy);
    float facing = dot(outward, keyXY);
    float edgeDepth = max(radius - length(rel), 0.0);
    float rimLine = exp(-edgeDepth / max(radius * 0.085, 0.75));
    float crescent = 0.62 * pow(max(facing, 0.0), 1.4);
    float caustic = 0.28 * pow(max(-facing, 0.0), 1.6);
    float domeSheen = 0.07 * pow(0.5 + 0.5 * clamp(dot(v, keyXY), -1.0, 1.0), 2.0);
    rim = rimLine * (crescent + caustic) + domeSheen;
  }

  float highlight =
      1.0 - exp(-schlick(n.z, f0) * (ambient + key + fill + lamp) - rim);
  vec3 specularLight = vec3(0.95, 0.975, 1.0);
  col = mix(col, specularLight, highlight);
  alpha = mix(alpha, 1.0, highlight);

  frag_color = vec4(clamp(col, 0.0, alpha), alpha);
}
