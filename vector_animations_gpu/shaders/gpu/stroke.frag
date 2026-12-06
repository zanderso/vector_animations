uniform sampler2D grad_lut;

in vec2 v_local_pos;
in vec2 v_offset;
in vec4 v_arc;  // (normArc [0..1], rawArc, normDenom, isClosed)
in vec4 v_color;
in vec4 v_grad;
in vec4 v_trim; // (trimStart, trimEnd, dashOffset, dashPeriod)
in vec4 v_meta; // (gradRowV, gradKindAndTile, dashOn, capSignedHalfW)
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
  float capCov = 1.0;
  float totalLen = v_arc.z;
  bool isClosed = v_arc.w > 0.5;
  // On open-path start/end cap fans, `v_arc.y` extends past `[0, totalLen]` by
  // the outward tangent projection, so subtracting `capOutward^2` recovers the
  // exact squared perpendicular distance to the centerline.
  float capOutward = isClosed
      ? 0.0
      : max(max(0.0, -v_arc.y), max(0.0, v_arc.y - totalLen));
  float dPerpSq = max(0.0, dot(v_offset, v_offset) - capOutward * capOutward);

  // TrimPath clipping (with smooth fwidth-antialiased analytic round/square end caps)
  float ts = v_trim.x;
  float te = v_trim.y;
  if (ts > 0.0 || te < 1.0) {
    if ((ts >= 1.0 && te <= 0.0) || (ts <= te && (te - ts) <= 1e-4)) {
      discard;
    }
    float s = v_arc.x;
    bool keep;
    if (isClosed) {
      keep = (ts <= te) ? (s >= ts && s <= te) : (s >= ts || (te > 1e-5 && s <= te));
    } else {
      bool atStart = ts <= 1e-5;
      bool atEnd = te >= 1.0 - 1e-5;
      if (ts <= te) {
        keep = (atStart || s >= ts) && (atEnd || s <= te);
      } else {
        keep = (s >= ts) || (te > 1e-5 && s <= te);
      }
    }
    if (!keep) {
      float capHalfW = v_meta.w;
      float absCap = abs(capHalfW);
      if (absCap > 1e-4) {
        float dNorm = 1e6;
        if (isClosed) {
          float ds = abs(s - ts);
          ds = min(ds, 1.0 - ds);
          float de = abs(s - te);
          de = min(de, 1.0 - de);
          dNorm = min(ds, de);
        } else {
          if (ts > 1e-5) {
            dNorm = min(dNorm, abs(s - ts));
          }
          if (te < 1.0 - 1e-5 && (ts <= te || te > 1e-5)) {
            dNorm = min(dNorm, abs(s - te));
          }
        }
        float dAlong = dNorm * totalLen;
        if (capHalfW > 0.0) {
          float dist = sqrt(dAlong * dAlong + dPerpSq);
          float aa = max(fwidth(dist), 1e-4);
          float cov = 1.0 - smoothstep(absCap - aa * 0.5, absCap + aa * 0.5, dist);
          if (cov <= 1e-3) discard;
          capCov *= cov;
        } else {
          float aa = max(fwidth(dAlong), 1e-4);
          float cov = 1.0 - smoothstep(absCap - aa * 0.5, absCap + aa * 0.5, dAlong);
          if (cov <= 1e-3) discard;
          capCov *= cov;
        }
      } else {
        discard;
      }
    }
  }

  // Animated dash clipping (with exact analytic round/square caps including open-path endpoints)
  float period = v_trim.w;
  if (period > 1e-4) {
    float dashOn = v_meta.z;
    if (dashOn <= 1e-4) {
      discard;
    }
    float evalArc = isClosed ? v_arc.y : clamp(v_arc.y, 0.0, totalLen);
    float phase = mod(evalArc + v_trim.z, period);
    if (phase < 0.0) phase += period;
    bool inGap = phase >= dashOn;
    if (inGap || capOutward > 1e-4) {
      float capHalfW = v_meta.w;
      float absCap = abs(capHalfW);
      if (inGap && absCap <= 1e-4) {
        discard;
      }
      if (inGap) {
        float dAlong = 1e6;
        if (!isClosed && v_arc.y < 0.0) {
          float nextStart = period - phase;
          if (nextStart < totalLen - 1e-4) {
            dAlong = nextStart - v_arc.y;
          }
        } else if (!isClosed && v_arc.y > totalLen) {
          float prevDist = phase - dashOn;
          if (totalLen - prevDist > 1e-4) {
            dAlong = prevDist + (v_arc.y - totalLen);
          }
        } else {
          float prevDist = phase - dashOn;
          float nextDist = period - phase;
          float prevEnd = v_arc.y - prevDist;
          float nextStart = v_arc.y + nextDist;
          if (isClosed || prevEnd > 1e-4) {
            dAlong = min(dAlong, prevDist);
          }
          if (isClosed || nextStart < totalLen - 1e-4) {
            dAlong = min(dAlong, nextDist);
          }
        }
        if (capHalfW > 0.0) {
          float dist = sqrt(dAlong * dAlong + dPerpSq);
          float aa = max(fwidth(dist), 1e-4);
          float cov = 1.0 - smoothstep(absCap - aa * 0.5, absCap + aa * 0.5, dist);
          if (cov <= 1e-3) discard;
          capCov *= cov;
        } else {
          float aa = max(fwidth(dAlong), 1e-4);
          float cov = 1.0 - smoothstep(absCap - aa * 0.5, absCap + aa * 0.5, dAlong);
          if (cov <= 1e-3) discard;
          capCov *= cov;
        }
      }
    }
  }

  vec4 col = v_color;
  if (v_meta.x >= 0.0) {
    float kt = floor(v_meta.y + 0.5);
    float q8 = floor(kt / 8.0);
    int gKind = int(kt - q8 * 8.0 + 0.5);
    int tileMode = int(q8 - floor(q8 / 4.0) * 4.0 + 0.5);
    float t = 0.0;
    if (gKind == 0) {
      vec2 a = v_grad.xy;
      vec2 ab = v_grad.zw - a;
      float lenSq = max(dot(ab, ab), 1e-6);
      t = dot(v_local_pos - a, ab) / lenSq;
    } else if (gKind == 1) {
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
  float a = clamp(col.a * v_alpha * capCov, 0.0, 1.0);
  frag_color = vec4(col.rgb * a, a);
}
