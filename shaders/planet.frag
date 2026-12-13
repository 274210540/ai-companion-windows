#include <flutter/runtime_effect.glsl>

uniform vec2 atlasCenter;
uniform vec2 atlasRadius;
uniform float phase;
uniform float opacity;
uniform sampler2D atlas;
out vec4 fragColor;

void main() {
  // The canvas maps the visible disc to [-1, 1] and faces its light toward the sun.
  vec2 p = FlutterFragCoord().xy;
  vec3 n = vec3(p, sqrt(max(0.0, 1.0 - dot(p, p))));
  float c = cos(phase), s = sin(phase);
  vec3 local = vec3(c*n.x - s*n.z, n.y, s*n.x + c*n.z);

  // Blend orthogonal projections on the rotating sphere, avoiding a seam at the poles.
  vec3 weights = local * local;
  vec3 a = texture(atlas, atlasCenter + atlasRadius * local.zy).rgb;
  vec3 b = texture(atlas, atlasCenter + atlasRadius * local.xz).rgb;
  vec3 d = texture(atlas, atlasCenter + atlasRadius * local.xy).rgb;
  vec3 surface = a * weights.x + b * weights.y + d * weights.z;
  float sun = dot(n, normalize(vec3(-0.74, -0.65, 0.39)));
  float diffuse = smoothstep(-0.36, 0.9, sun);
  float rim = pow(1.0 - n.z, 2.8);
  vec3 color = surface * (0.25 + 1.07 * diffuse)
             + vec3(0.58, 0.78, 1.0) * rim * (0.18 + 0.62 * diffuse);
  fragColor = vec4(min(color, vec3(1.0)) * opacity, opacity);
}
