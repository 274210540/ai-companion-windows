#include <flutter/runtime_effect.glsl>

uniform float phase;
uniform float seed;
uniform float opacity;
uniform float highlight;
uniform vec2 lightDir;
uniform vec3 core;
uniform vec3 deep;
uniform vec3 rim;
out vec4 fragColor;

void main() {
  vec2 p = FlutterFragCoord().xy;
  float r = length(p);
  vec3 n = vec3(p, sqrt(max(0.0, 1.0 - dot(p, p))));
  // Rotate the volume, keeping the light and the glass shell in view space.
  float c = cos(phase), s = sin(phase);
  vec2 v = vec2(.93*p.x-.37*p.y, .37*p.x+.93*p.y);
  vec3 q = vec3(c*v.x - s*n.z, v.y, s*v.x + c*n.z);
  vec3 w = q + .25*sin(3.7*q.yzx+seed) + .09*cos(7.3*q.zxy-seed);
  float veil = 4.8*w.y + 2.4*w.z + seed + sin(3.0*w.x);
  float cloud = .5 + .28*sin(veil) + .14*cos(2.2*veil+4.0*w.x) + .08*sin(4.0*veil-2.0*w.z);
  float dust = pow(max(0.0, sin(43.0*q.x+seed)*cos(37.0*q.y)*sin(31.0*q.z)), 10.0);
  vec3 light = normalize(vec3(lightDir, .56));
  float facing = dot(n,light);
  float diffuse = smoothstep(-.8, .97, facing);
  float fresnel = pow(1.0-n.z, 1.65);
  float gleam = pow(max(0.0,dot(n,normalize(light+vec3(0,0,1)))), 48.0);
  float inner = exp(-65.0*(r-.84)*(r-.84));
  vec3 col = mix(deep, core, .12 + .45*cloud + .35*diffuse);
  col += core * (.14*inner + .09*n.z + .08*highlight);
  col = mix(col, rim, .15*cloud*cloud + .54*fresnel + .25*inner*diffuse);
  col += rim * (.42*gleam + .32*dust + .10*pow(max(0.0,-facing),3.0));
  float alpha = opacity * (.87 + .13*r) * (1.0-smoothstep(.94,1.0,r));
  fragColor = vec4(min(vec3(1.0),col)*alpha,alpha);
}
