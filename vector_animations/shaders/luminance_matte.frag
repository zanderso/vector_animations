#version 460 core

#include <flutter/runtime_effect.glsl>

// ITU-R BT.709 luminance matte fragment shader for Lottie / SVG track mattes.
// Samples a matte texture and converts RGB luminance modulated by alpha into
// an alpha mask (optionally inverted when uInverted > 0.5).

uniform vec2 uSize;
uniform float uInverted;
uniform sampler2D uSource;
uniform sampler2D uMatte;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / max(uSize, vec2(1.0));
  vec4 src = texture(uSource, uv);
  vec4 matte = texture(uMatte, uv);

  // Convert premultiplied RGB to unpremultiplied before BT.709 luma.
  vec3 rgb = matte.a > 0.0001 ? matte.rgb / matte.a : vec3(0.0);
  float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722)) * matte.a;
  float mask = uInverted > 0.5 ? (1.0 - luma) : luma;
  fragColor = src * clamp(mask, 0.0, 1.0);
}
