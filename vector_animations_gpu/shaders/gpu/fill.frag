uniform sampler2D grad_lut;

in vec2 v_local_pos;
in vec4 v_color;
in vec4 v_grad;
in vec4 v_meta;
in float v_alpha;

out vec4 frag_color;

float applyTileMode(float t, int tileMode) {
  if (tileMode == 1) {
    return fract(t);
  } else if (tileMode == 2) {
    float m = mod(t, 2.0);
    return (m > 1.0) ? (2.0 - m) : m;
  }
  return clamp(t, 0.0, 1.0);
}

void main() {
  vec4 col = v_color;
  if (v_meta.x >= 0.0) {
    float kt = floor(v_meta.y + 0.5);
    float q8 = floor(kt / 8.0);
    int gKind = int(kt - q8 * 8.0 + 0.5);
    int tileMode = int(q8 - floor(q8 / 4.0) * 4.0 + 0.5);
    float t = 0.0;
    if (gKind == 0) {
      // Linear gradient
      vec2 a = v_grad.xy;
      vec2 ab = v_grad.zw - a;
      float lenSq = max(dot(ab, ab), 1e-6);
      t = dot(v_local_pos - a, ab) / lenSq;
    } else if (gKind == 1) {
      // Radial gradient: (cx, cy, radius, focalOffsetX), focalOffsetY in v_color.w
      float rad = max(v_grad.z, 1e-5);
      vec2 fOff = vec2(v_grad.w, v_color.w);
      float fLenSq = dot(fOff, fOff);
      if (fLenSq < 1e-6) {
        t = length(v_local_pos - v_grad.xy) / rad;
      } else {
        vec2 d = v_local_pos - (v_grad.xy + fOff);
        float a = max(rad * rad - fLenSq, 1e-6);
        float b = dot(d, fOff);
        float q = dot(d, d);
        t = (b + sqrt(max(b * b + a * q, 0.0))) / a;
      }
    } else {
      // Sweep gradient
      vec2 d = v_local_pos - v_grad.xy;
      float ang = atan(d.y, d.x);
      if (ang < 0.0) ang += 6.2831853;
      float span = max(v_grad.w - v_grad.z, 1e-5);
      t = (ang - v_grad.z) / span;
    }
    if (tileMode == 3 && (t < 0.0 || t > 1.0)) {
      col = vec4(0.0);
    } else {
      float u = applyTileMode(t, tileMode);
      vec4 c0 = texture(grad_lut, vec2(u, v_meta.x));
      if (v_color.z > 1e-4 && v_color.y >= 0.0) {
        vec4 c1 = texture(grad_lut, vec2(u, v_color.y));
        col = mix(c0, c1, clamp(v_color.z, 0.0, 1.0));
      } else {
        col = c0;
      }
    }
  }
  float a = clamp(col.a * v_alpha, 0.0, 1.0);
  frag_color = vec4(col.rgb * a, a);
}
