#version 460 core

#include <flutter/runtime_effect.glsl>

// After Effects / Lottie two-color luminance tint fragment shader.
// Maps source pixel luminance between uBlackColor and uWhiteColor blended by uAmount.

uniform vec2 uSize;
uniform vec4 uBlackColor;
uniform vec4 uWhiteColor;
uniform float uAmount;
uniform sampler2D uSource;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / max(uSize, vec2(1.0));
  vec4 src = texture(uSource, uv);
  vec3 rgb = src.a > 0.0001 ? (src.rgb / src.a) : vec3(0.0);
  float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
  vec4 tinted = mix(uBlackColor, uWhiteColor, clamp(luma, 0.0, 1.0));
  float amt = clamp(uAmount, 0.0, 1.0);
  vec3 finalRgb = mix(rgb, tinted.rgb, amt);
  float finalAlpha = src.a * mix(1.0, tinted.a, amt);
  fragColor = src.a > 0.0001 ? vec4(finalRgb * finalAlpha, finalAlpha) : vec4(0.0);
}
