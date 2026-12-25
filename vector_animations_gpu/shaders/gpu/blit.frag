uniform BlitParams {
  vec4 params; // (mode, alphaOrSigma, dirX, dirY)
  vec4 color0; // tint black / shadow color / cmRow0
  vec4 color1; // tint white / amount / cmRow1
  vec4 cmRow2;
  vec4 cmRow3;
  vec4 cmBias;
}
u_blit;

uniform sampler2D src_tex;
uniform sampler2D matte_tex;

in vec2 v_uv;
out vec4 frag_color;

float lumRgb(vec3 c) {
  return dot(c, vec3(0.3, 0.59, 0.11));
}

float satRgb(vec3 c) {
  return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
}

vec3 clipColor(vec3 c) {
  float l = lumRgb(c);
  float n = min(c.r, min(c.g, c.b));
  float x = max(c.r, max(c.g, c.b));
  if (n < 0.0) {
    c = l + ((c - l) * l) / max(l - n, 1e-5);
  }
  if (x > 1.0) {
    c = l + ((c - l) * (1.0 - l)) / max(x - l, 1e-5);
  }
  return c;
}

vec3 setLum(vec3 c, float l) {
  float d = l - lumRgb(c);
  return clipColor(c + vec3(d));
}

vec3 setSat(vec3 c, float s) {
  float cmin = min(c.r, min(c.g, c.b));
  float cmax = max(c.r, max(c.g, c.b));
  if (cmax <= cmin + 1e-5) {
    return vec3(0.0);
  }
  return (c - vec3(cmin)) * (s / (cmax - cmin));
}

float blendColorDodgeCh(float b, float s) {
  if (b <= 0.0) return 0.0;
  if (s >= 1.0) return 1.0;
  return min(1.0, b / max(1.0 - s, 1e-5));
}

float blendColorBurnCh(float b, float s) {
  if (b >= 1.0) return 1.0;
  if (s <= 0.0) return 0.0;
  return 1.0 - min(1.0, (1.0 - b) / max(s, 1e-5));
}

float blendHardLightCh(float b, float s) {
  return (s <= 0.5) ? (b * 2.0 * s) : (1.0 - (1.0 - b) * (1.0 - (2.0 * s - 1.0)));
}

float blendSoftLightCh(float b, float s) {
  if (s <= 0.5) {
    return b - (1.0 - 2.0 * s) * b * (1.0 - b);
  }
  float d = (b <= 0.25) ? (((16.0 * b - 12.0) * b + 4.0) * b) : sqrt(max(b, 0.0));
  return b + (2.0 * s - 1.0) * (d - b);
}

vec3 evalProgrammableBlend(int bm, vec3 cb, vec3 cs) {
  if (bm == 3) {
    // overlay = hardLight(cs, cb)
    return vec3(
        blendHardLightCh(cs.r, cb.r),
        blendHardLightCh(cs.g, cb.g),
        blendHardLightCh(cs.b, cb.b));
  } else if (bm == 4) {
    // darken
    return min(cb, cs);
  } else if (bm == 5) {
    // lighten
    return max(cb, cs);
  } else if (bm == 6) {
    // colorDodge
    return vec3(
        blendColorDodgeCh(cb.r, cs.r),
        blendColorDodgeCh(cb.g, cs.g),
        blendColorDodgeCh(cb.b, cs.b));
  } else if (bm == 7) {
    // colorBurn
    return vec3(
        blendColorBurnCh(cb.r, cs.r),
        blendColorBurnCh(cb.g, cs.g),
        blendColorBurnCh(cb.b, cs.b));
  } else if (bm == 8) {
    // hardLight
    return vec3(
        blendHardLightCh(cb.r, cs.r),
        blendHardLightCh(cb.g, cs.g),
        blendHardLightCh(cb.b, cs.b));
  } else if (bm == 9) {
    // softLight
    return vec3(
        blendSoftLightCh(cb.r, cs.r),
        blendSoftLightCh(cb.g, cs.g),
        blendSoftLightCh(cb.b, cs.b));
  } else if (bm == 10) {
    // difference
    return abs(cb - cs);
  } else if (bm == 11) {
    // exclusion
    return cb + cs - 2.0 * cb * cs;
  } else if (bm == 12) {
    // hue
    return setLum(setSat(cs, satRgb(cb)), lumRgb(cb));
  } else if (bm == 13) {
    // saturation
    return setLum(setSat(cb, satRgb(cs)), lumRgb(cb));
  } else if (bm == 14) {
    // color
    return setLum(cs, lumRgb(cb));
  } else if (bm == 15) {
    // luminosity
    return setLum(cb, lumRgb(cs));
  }
  return cs;
}

void main() {
  int mode = int(u_blit.params.x + 0.5);
  vec4 src = texture(src_tex, v_uv);
  vec4 result = src * u_blit.params.y;

  if (mode >= 100) {
    // Programmable W3C blend of premultiplied src over premultiplied backdrop (matte_tex)
    int bm = mode - 100;
    vec4 s = result;
    vec4 d = texture(matte_tex, v_uv);
    vec3 cs = (s.a > 1e-5) ? clamp(s.rgb / s.a, 0.0, 1.0) : vec3(0.0);
    vec3 cd = (d.a > 1e-5) ? clamp(d.rgb / d.a, 0.0, 1.0) : vec3(0.0);
    vec3 blended = evalProgrammableBlend(bm, cd, cs);
    vec3 outRgb = (1.0 - d.a) * s.rgb + (1.0 - s.a) * d.rgb + s.a * d.a * blended;
    float outA = s.a + d.a - s.a * d.a;
    result = vec4(outRgb, outA);
  } else if (mode >= 1 && mode <= 4) {
    // Track matte compositing: 1=alpha, 2=alphaInv, 3=luma, 4=lumaInv
    vec4 m = texture(matte_tex, v_uv);
    float mask = m.a;
    if (mode == 3 || mode == 4) {
      vec3 rgb = (m.a > 1e-5) ? (m.rgb / m.a) : vec3(0.0);
      float lum = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
      mask = lum * m.a;
    }
    if (mode == 2 || mode == 4) {
      mask = 1.0 - mask;
    }
    result = src * clamp(mask, 0.0, 1.0) * u_blit.params.y;
  } else if (mode == 5) {
    // 1D 33-tap sigma-scaled separable Gaussian blur with transparent decal edge
    float sigma = max(u_blit.params.y, 0.25);
    vec2 pixelUv = u_blit.params.zw;
    float stepPx = max(1.0, (3.0 * sigma) / 16.0);
    vec2 stepUv = pixelUv * stepPx;
    float invTwoSig2 = 1.0 / (2.0 * sigma * sigma);
    vec4 sum = vec4(0.0);
    float wSum = 0.0;
    for (int i = -16; i <= 16; i++) {
      float dist = float(i) * stepPx;
      float w = exp(-(dist * dist) * invTwoSig2);
      vec2 uv = v_uv + stepUv * float(i);
      vec4 s = (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0)
          ? vec4(0.0)
          : texture(src_tex, uv);
      sum += s * w;
      wSum += w;
    }
    result = sum / max(wSum, 1e-5);
  } else if (mode == 6) {
    // Two-color luminance tint
    vec3 rgb = (src.a > 1e-5) ? (src.rgb / src.a) : vec3(0.0);
    float lum = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 tinted = mix(u_blit.color0.rgb, u_blit.color1.rgb, lum);
    vec3 outRgb = mix(rgb, tinted, u_blit.color1.a);
    result = vec4(outRgb * src.a, src.a) * u_blit.params.y;
  } else if (mode == 7) {
    // Shadow tint (srcIn color0) with optional UV offset in params.zw (decal edge)
    vec2 shUv = v_uv - u_blit.params.zw;
    vec4 shSrc = (shUv.x < 0.0 || shUv.x > 1.0 || shUv.y < 0.0 || shUv.y > 1.0)
        ? vec4(0.0)
        : texture(src_tex, shUv);
    result = vec4(u_blit.color0.rgb * u_blit.color0.a, u_blit.color0.a) * shSrc.a * u_blit.params.y;
  } else if (mode == 8) {
    // Solid fill overlay (srcATop color0)
    vec3 srcRgb = (src.a > 1e-5) ? (src.rgb / src.a) : vec3(0.0);
    vec3 outRgb = mix(srcRgb, u_blit.color0.rgb, u_blit.color0.a);
    result = vec4(outRgb * src.a, src.a) * u_blit.params.y;
  } else if (mode == 9) {
    // Color matrix approximation (RGB scale in color0.rgb, bias in color1.rgb, alpha in color0.a)
    vec3 srcRgb = (src.a > 1e-5) ? (src.rgb / src.a) : vec3(0.0);
    vec3 outRgb = clamp(srcRgb * u_blit.color0.rgb + u_blit.color1.rgb, 0.0, 1.0);
    float outA = clamp(src.a * u_blit.color0.a, 0.0, 1.0);
    result = vec4(outRgb * outA, outA) * u_blit.params.y;
  } else if (mode == 10) {
    // Full 4x5 color matrix (rows in color0/color1/cmRow2/cmRow3, bias in cmBias)
    vec4 unpremul = (src.a > 1e-5) ? vec4(src.rgb / src.a, src.a) : vec4(0.0);
    vec4 outC = clamp(
        vec4(
            dot(u_blit.color0, unpremul) + u_blit.cmBias.r,
            dot(u_blit.color1, unpremul) + u_blit.cmBias.g,
            dot(u_blit.cmRow2, unpremul) + u_blit.cmBias.b,
            dot(u_blit.cmRow3, unpremul) + u_blit.cmBias.a),
        0.0,
        1.0);
    result = vec4(outC.rgb * outC.a, outC.a) * u_blit.params.y;
  }

  frag_color = result;
}
