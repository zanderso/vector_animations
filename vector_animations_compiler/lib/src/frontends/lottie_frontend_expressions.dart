// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of 'lottie_frontend.dart';

// ---------------------------------------------------------------------------
// Compile-time After Effects / Bodymovin JS Expression Subset
// ---------------------------------------------------------------------------

String? _propExpression(Object? rawProp) {
  if (rawProp is! Map<String, Object?>) return null;
  final Object? x = rawProp['x'];
  if (x is! String) return null;
  final String trimmed = x.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int _exprSeedSalt(
  TrackTargetKind kind,
  int targetId,
  AnimatedProperty prop,
  int compIdx,
) =>
    ((compIdx + 1) * 0x165667B1) ^
    ((kind.index + 1) * 0x27D4EB2D) ^
    ((targetId + 1) * 0x1B873593) ^
    ((prop.index + 1) * 0x2C1B3C6D);

enum _ExprPropKind { scalar, vec2, color }

// ---------------------------------------------------------------------------
// Public baking entrypoints called by property parsers
// ---------------------------------------------------------------------------

List<IrKeyframe>? _tryBakeScalarExpression(
  Map<String, Object?> prop, {
  required double scale,
  required double offset,
  required int seedSalt,
  required _LottieContext ctx,
}) {
  final List<(double, List<double>)>? raw = _bakeExpressionSamples(
    prop,
    _ExprPropKind.scalar,
    seedSalt: seedSalt,
    ctx: ctx,
  );
  if (raw == null) return null;
  final List<(double, double)> scaled = <(double, double)>[
    for (final (double f, List<double> v) in raw) (f, offset + v[0] * scale),
  ];
  final double staticScaled = offset + _staticScalar(prop, 0.0) * scale;
  final List<(double, double)> reduced = _reduceScalarSamples(scaled);
  if (_isConstantScalar(reduced, staticScaled) && !_isAnimatedProp(prop)) {
    return const <IrKeyframe>[];
  }
  return <IrKeyframe>[
    for (final (double f, double v) in reduced)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.scalar,
        interpolation: InterpolationMode.linear,
        scalarValue: v,
      ),
  ];
}

bool _tryEmitBakedVec2Track(
  Map<String, Object?> rawProp,
  _TrackTarget target,
  AnimatedProperty property,
  double scale,
  _LottieContext ctx,
) {
  if (_propExpression(rawProp) == null) return false;
  final List<IrKeyframe>? baked = _tryBakeVec2Expression(
    rawProp,
    scale: scale,
    seedSalt: _exprSeedSalt(target.kind, target.id, property, target.compIdx),
    ctx: ctx,
  );
  if (baked == null) return false;
  _addIrTrack(ctx, target, property, KeyframeValueType.vec2, baked);
  return true;
}

List<IrKeyframe>? _tryBakeVec2Expression(
  Map<String, Object?> prop, {
  required double scale,
  required int seedSalt,
  required _LottieContext ctx,
}) {
  final List<(double, List<double>)>? raw = _bakeExpressionSamples(
    prop,
    _ExprPropKind.vec2,
    seedSalt: seedSalt,
    ctx: ctx,
  );
  if (raw == null) return null;
  final List<(double, double, double)> scaled = <(double, double, double)>[
    for (final (double f, List<double> v) in raw)
      (f, v[0] * scale, v[1] * scale),
  ];
  final (double sx, double sy) = _staticVec2(prop, 0.0, 0.0);
  final List<(double, double, double)> reduced = _reduceVec2Samples(scaled);
  if (_isConstantVec2(reduced, sx * scale, sy * scale) &&
      !_isAnimatedProp(prop)) {
    return const <IrKeyframe>[];
  }
  return <IrKeyframe>[
    for (final (double f, double x, double y) in reduced)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.vec2,
        interpolation: InterpolationMode.linear,
        vec2X: x,
        vec2Y: y,
      ),
  ];
}

(List<IrKeyframe>, List<IrKeyframe>)? _tryBakeVec2AsScalarExpressions(
  Map<String, Object?> prop, {
  required double scale,
  required double offsetX,
  required double offsetY,
  required int seedSalt,
  required _LottieContext ctx,
}) {
  final List<(double, List<double>)>? raw = _bakeExpressionSamples(
    prop,
    _ExprPropKind.vec2,
    seedSalt: seedSalt,
    ctx: ctx,
  );
  if (raw == null) return null;
  final (double sx, double sy) = _staticVec2(prop, 0.0, 0.0);
  final bool wasAnim = _isAnimatedProp(prop);
  final List<(double, double)> xRed = _reduceScalarSamples(<(double, double)>[
    for (final (double f, List<double> v) in raw) (f, offsetX + v[0] * scale),
  ]);
  final List<(double, double)> yRed = _reduceScalarSamples(<(double, double)>[
    for (final (double f, List<double> v) in raw) (f, offsetY + v[1] * scale),
  ]);
  final List<IrKeyframe> xKfs =
      (_isConstantScalar(xRed, offsetX + sx * scale) && !wasAnim)
          ? const <IrKeyframe>[]
          : <IrKeyframe>[
              for (final (double f, double v) in xRed)
                IrKeyframe(
                  frame: f,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.linear,
                  scalarValue: v,
                ),
            ];
  final List<IrKeyframe> yKfs =
      (_isConstantScalar(yRed, offsetY + sy * scale) && !wasAnim)
          ? const <IrKeyframe>[]
          : <IrKeyframe>[
              for (final (double f, double v) in yRed)
                IrKeyframe(
                  frame: f,
                  valueType: KeyframeValueType.scalar,
                  interpolation: InterpolationMode.linear,
                  scalarValue: v,
                ),
            ];
  return (xKfs, yKfs);
}

List<IrKeyframe>? _tryBakeColorExpression(
  Map<String, Object?> prop, {
  required int seedSalt,
  required _LottieContext ctx,
}) {
  final List<(double, List<double>)>? raw = _bakeExpressionSamples(
    prop,
    _ExprPropKind.color,
    seedSalt: seedSalt,
    ctx: ctx,
  );
  if (raw == null) return null;
  final List<(double, int)> colors = <(double, int)>[
    for (final (double f, List<double> v) in raw) (f, _exprVecToArgb(v)),
  ];
  final List<(double, int)> reduced = _reduceColorSamples(colors);
  final int staticColor = _staticColor(prop, 0xFFFFFFFF);
  if (_isConstantColor(reduced, staticColor) && !_isAnimatedProp(prop)) {
    return const <IrKeyframe>[];
  }
  return <IrKeyframe>[
    for (final (double f, int c) in reduced)
      IrKeyframe(
        frame: f,
        valueType: KeyframeValueType.color,
        interpolation: InterpolationMode.linear,
        colorValue: c,
      ),
  ];
}

int _exprVecToArgb(List<double> v) {
  final double r = (v.isNotEmpty ? v[0] : 0.0).clamp(0.0, 1.0);
  final double g = (v.length > 1 ? v[1] : 0.0).clamp(0.0, 1.0);
  final double b = (v.length > 2 ? v[2] : 0.0).clamp(0.0, 1.0);
  final double a = (v.length > 3 ? v[3] : 1.0).clamp(0.0, 1.0);
  return ((a * 255.0).round() << 24) |
      ((r * 255.0).round() << 16) |
      ((g * 255.0).round() << 8) |
      (b * 255.0).round();
}

// ---------------------------------------------------------------------------
// Sampling & Ramer-Douglas-Peucker linear keyframe reduction
// ---------------------------------------------------------------------------

List<(double, List<double>)>? _bakeExpressionSamples(
  Map<String, Object?> prop,
  _ExprPropKind kind, {
  required int seedSalt,
  required _LottieContext ctx,
}) {
  final String? source = _propExpression(prop);
  if (source == null) return null;
  final List<_ExprToken>? tokens = _tokenizeExpression(source);
  if (tokens == null || tokens.isEmpty) return null;
  final List<_ExprStmt>? program = _ExprParser(tokens).parseProgram();
  if (program == null || program.isEmpty) return null;

  final (double startFrame, double endFrame)? range =
      _resolveExpressionFrameRange(ctx);
  if (range == null) return null;

  final double fps = ctx.anim.fps > 0.0 ? ctx.anim.fps : 60.0;
  final _ExprBaseProp baseProp = _ExprBaseProp(prop, kind, fps);
  final List<double> sampleFrames =
      _buildExpressionSampleFrames(range.$1, range.$2, baseProp.keyFrames);
  if (sampleFrames.length < 2) return null;

  final int seed = (ctx.currentLayerIndex * 0x27D4EB2D) ^
      seedSalt ^
      ((++ctx.expressionSeedCounter) * 0x165667B1);
  final _ExprEvaluator evaluator = _ExprEvaluator(
    baseProp: baseProp,
    fps: fps,
    layerIndex: ctx.currentLayerIndex,
    seed: seed & 0x7FFFFFFF,
  );

  final List<(double, List<double>)> samples = <(double, List<double>)>[];
  for (final double frame in sampleFrames) {
    final _ExprVal? result = evaluator.evaluate(program, frame);
    final List<double>? coerced = _coerceExprResult(result, kind);
    if (coerced == null) return null;
    samples.add((frame, coerced));
  }
  return samples;
}

(double, double)? _resolveExpressionFrameRange(_LottieContext ctx) {
  final double compIn = ctx.anim.inPoint;
  final double compOut = ctx.anim.outPoint;
  double start = ctx.currentLayerInFrame;
  double end = ctx.currentLayerOutFrame;
  if (ctx.currentCompIdx == ctx.rootCompIdx && compOut > compIn) {
    start = math.max(start, compIn);
    end = math.min(end, compOut);
  }
  if (end <= start) {
    start = compIn;
    end = compOut;
  }
  return end > start ? (start, end) : null;
}

List<double> _buildExpressionSampleFrames(
  double startFrame,
  double endFrame,
  List<double> keyFrames,
) {
  const int maxSamples = 600;
  final double span = endFrame - startFrame;
  final double step = span <= maxSamples ? 1.0 : span / maxSamples;
  final List<double> raw = <double>[startFrame, endFrame];
  for (double f = startFrame + step; f < endFrame - 1e-4; f += step) {
    raw.add(f);
  }
  for (final double kf in keyFrames) {
    if (kf > startFrame + 1e-4 && kf < endFrame - 1e-4) {
      raw.add(kf);
    }
  }
  raw.sort();
  final List<double> deduped = <double>[raw.first];
  for (int i = 1; i < raw.length; i++) {
    if (raw[i] - deduped.last > 1e-4) deduped.add(raw[i]);
  }
  return deduped;
}

List<double>? _coerceExprResult(_ExprVal? val, _ExprPropKind kind) {
  switch ((kind, val)) {
    case (_ExprPropKind.scalar, _ExprNum(:final double v)) when v.isFinite:
      return <double>[v];
    case (_ExprPropKind.scalar, _ExprVec(:final List<double> v))
        when v.isNotEmpty && v[0].isFinite:
      return <double>[v[0]];
    case (_ExprPropKind.vec2, _ExprVec(:final List<double> v))
        when v.length >= 2 && v[0].isFinite && v[1].isFinite:
      return <double>[v[0], v[1]];
    case (_ExprPropKind.color, _ExprVec(:final List<double> v))
        when v.length >= 3 && v.every((double e) => e.isFinite):
      return <double>[v[0], v[1], v[2], v.length >= 4 ? v[3] : 1.0];
    default:
      return null;
  }
}

List<T> _rdpReduce<T>(
  List<T> points,
  double Function(T p, T a, T b) errorFn,
  double tolerance,
) {
  if (points.length <= 2) return points;
  final List<bool> keep = List<bool>.filled(points.length, false);
  keep[0] = true;
  keep[points.length - 1] = true;
  final List<(int, int)> stack = <(int, int)>[(0, points.length - 1)];
  while (stack.isNotEmpty) {
    final (int lo, int hi) = stack.removeLast();
    if (hi - lo <= 1) continue;
    int bestIdx = -1;
    double bestErr = tolerance;
    final T a = points[lo];
    final T b = points[hi];
    for (int i = lo + 1; i < hi; i++) {
      final double err = errorFn(points[i], a, b);
      if (err > bestErr) {
        bestErr = err;
        bestIdx = i;
      }
    }
    if (bestIdx >= 0) {
      keep[bestIdx] = true;
      stack.add((lo, bestIdx));
      stack.add((bestIdx, hi));
    }
  }
  return <T>[
    for (int i = 0; i < points.length; i++)
      if (keep[i]) points[i],
  ];
}

List<(double, double)> _reduceScalarSamples(List<(double, double)> pts) {
  double lo = pts.first.$2;
  double hi = lo;
  for (final (double _, double v) in pts) {
    if (v < lo) lo = v;
    if (v > hi) hi = v;
  }
  final double tol = math.max(1e-4, (hi - lo) * 5e-4);
  return _rdpReduce<(double, double)>(
    pts,
    ((double, double) p, (double, double) a, (double, double) b) {
      final double span = b.$1 - a.$1;
      final double u = span > 1e-6 ? (p.$1 - a.$1) / span : 0.0;
      return (p.$2 - (a.$2 + (b.$2 - a.$2) * u)).abs();
    },
    tol,
  );
}

List<(double, double, double)> _reduceVec2Samples(
  List<(double, double, double)> pts,
) {
  double minX = pts.first.$2, maxX = minX;
  double minY = pts.first.$3, maxY = minY;
  for (final (double _, double x, double y) in pts) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  final double range = math.max(maxX - minX, maxY - minY);
  final double tol = math.max(1e-3, range * 5e-4);
  return _rdpReduce<(double, double, double)>(
    pts,
    (
      (double, double, double) p,
      (double, double, double) a,
      (double, double, double) b,
    ) {
      final double span = b.$1 - a.$1;
      final double u = span > 1e-6 ? (p.$1 - a.$1) / span : 0.0;
      final double dx = p.$2 - (a.$2 + (b.$2 - a.$2) * u);
      final double dy = p.$3 - (a.$3 + (b.$3 - a.$3) * u);
      return math.sqrt(dx * dx + dy * dy);
    },
    tol,
  );
}

List<(double, int)> _reduceColorSamples(List<(double, int)> pts) =>
    _rdpReduce<(double, int)>(
      pts,
      ((double, int) p, (double, int) a, (double, int) b) {
        final double span = b.$1 - a.$1;
        final double u = span > 1e-6 ? (p.$1 - a.$1) / span : 0.0;
        final int interp = _lerpArgbColor(a.$2, b.$2, u);
        double maxDiff = 0.0;
        for (final int sh in const <int>[24, 16, 8, 0]) {
          final double d = (((p.$2 >>> sh) & 0xFF) - ((interp >>> sh) & 0xFF))
              .abs()
              .toDouble();
          if (d > maxDiff) maxDiff = d;
        }
        return maxDiff;
      },
      1.0,
    );

bool _isConstantScalar(List<(double, double)> pts, double target) =>
    pts.every(((double, double) p) => (p.$2 - target).abs() <= 1e-4);

bool _isConstantVec2(
  List<(double, double, double)> pts,
  double tx,
  double ty,
) =>
    pts.every(
      ((double, double, double) p) =>
          (p.$2 - tx).abs() <= 1e-4 && (p.$3 - ty).abs() <= 1e-4,
    );

bool _isConstantColor(List<(double, int)> pts, int target) =>
    pts.every(((double, int) p) => p.$2 == target);

// ---------------------------------------------------------------------------
// Base property wrapper for value / valueAtTime / numKeys / key(n) / loops
// ---------------------------------------------------------------------------

final class _ExprBaseProp {
  _ExprBaseProp(this.rawProp, this.kind, this.fps) {
    final List<Object?>? rawKfs = _animatedRawKeyframes(rawProp);
    if (rawKfs != null) {
      for (final _RawKeyframeEntry kf
          in _iterRawKeyframes(rawKfs, allowPrevNullFallback: true)) {
        keyFrames.add(kf.frame);
        keyValues.add(_parseKeyVal(kf.src));
      }
    }
    staticVal = _parseStaticVal();
  }

  final Map<String, Object?> rawProp;
  final _ExprPropKind kind;
  final double fps;
  final List<double> keyFrames = <double>[];
  final List<_ExprVal> keyValues = <_ExprVal>[];
  late final _ExprVal staticVal;

  int get numKeys => keyFrames.length;

  _ExprVal _parseStaticVal() => switch (kind) {
        _ExprPropKind.scalar => _ExprNum(_staticScalar(rawProp, 0.0)),
        _ExprPropKind.vec2 => () {
            final (double x, double y) = _staticVec2(rawProp, 0.0, 0.0);
            return _ExprVec(<double>[x, y]);
          }(),
        _ExprPropKind.color =>
          _argbToExprVec(_staticColor(rawProp, 0xFFFFFFFF)),
      };

  _ExprVal _parseKeyVal(Object? src) => switch (kind) {
        _ExprPropKind.scalar => _ExprNum(_extractFirstNum(src, 0.0)),
        _ExprPropKind.vec2 => () {
            final (double x, double y) = _extractVec2(src, 0.0, 0.0);
            return _ExprVec(<double>[x, y]);
          }(),
        _ExprPropKind.color => _argbToExprVec(_colorFromArray(src, 0xFFFFFFFF)),
      };

  _ExprVal evalAtFrame(double frame) => switch (kind) {
        _ExprPropKind.scalar => _ExprNum(
            _sampleAnimatedScalar(rawProp, frame, (staticVal as _ExprNum).v),
          ),
        _ExprPropKind.vec2 => () {
            final List<double> sv = (staticVal as _ExprVec).v;
            final (double x, double y) =
                _sampleAnimatedVec2(rawProp, frame, sv[0], sv[1]);
            return _ExprVec(<double>[x, y]);
          }(),
        _ExprPropKind.color => _argbToExprVec(
            _sampleAnimatedColor(
              rawProp,
              frame,
              _exprVecToArgb((staticVal as _ExprVec).v),
            ),
          ),
      };

  _ExprKey? keyAtOneBased(int n) {
    final int idx = n - 1;
    if (idx < 0 || idx >= keyFrames.length) return null;
    return _ExprKey(
      index: n,
      time: keyFrames[idx] / fps,
      value: keyValues[idx],
    );
  }
}

_ExprVec _argbToExprVec(int argb) => _ExprVec(<double>[
      ((argb >>> 16) & 0xFF) / 255.0,
      ((argb >>> 8) & 0xFF) / 255.0,
      (argb & 0xFF) / 255.0,
      ((argb >>> 24) & 0xFF) / 255.0,
    ]);

// ---------------------------------------------------------------------------
// Lexer
// ---------------------------------------------------------------------------

enum _TokKind {
  num,
  str,
  ident,
  lparen,
  rparen,
  lbracket,
  rbracket,
  lbrace,
  rbrace,
  comma,
  semi,
  dot,
  qmark,
  colon,
  plus,
  minus,
  star,
  slash,
  percent,
  bang,
  assign,
  plusAssign,
  minusAssign,
  starAssign,
  slashAssign,
  eq,
  neq,
  lt,
  lte,
  gt,
  gte,
  and,
  or,
  eof,
}

final class _ExprToken {
  const _ExprToken(this.kind, this.text, {this.numVal = 0.0});

  final _TokKind kind;
  final String text;
  final double numVal;
}

List<_ExprToken>? _tokenizeExpression(String src) {
  final List<_ExprToken> out = <_ExprToken>[];
  int i = 0;
  final int n = src.length;
  while (i < n) {
    final int? skipped = _skipWsAndComments(src, i);
    if (skipped == null) return null;
    i = skipped;
    if (i >= n) break;
    final (int nextIdx, _ExprToken tok)? scanned = _scanNextToken(src, i);
    if (scanned == null) return null;
    out.add(scanned.$2);
    i = scanned.$1;
  }
  out.add(const _ExprToken(_TokKind.eof, ''));
  return out;
}

int? _skipWsAndComments(String src, int start) {
  int i = start;
  final int n = src.length;
  while (i < n) {
    final int c = src.codeUnitAt(i);
    if (_isWs(c)) {
      i++;
      continue;
    }
    if (c != 0x2F || i + 1 >= n) return i;
    final int next = src.codeUnitAt(i + 1);
    if (next == 0x2F) {
      i = _skipLineComment(src, i + 2);
    } else if (next == 0x2A) {
      final int? after = _skipBlockComment(src, i + 2);
      if (after == null) return null;
      i = after;
    } else {
      return i;
    }
  }
  return i;
}

bool _isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
bool _isIdentStart(int c) =>
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x61 && c <= 0x7A) ||
    c == 0x5F ||
    c == 0x24;
bool _isIdentCont(int c) => _isIdentStart(c) || _isDigit(c);

int _skipLineComment(String src, int i) {
  while (i < src.length && src.codeUnitAt(i) != 0x0A) {
    i++;
  }
  return i;
}

int? _skipBlockComment(String src, int i) {
  final int end = src.indexOf('*/', i);
  return end < 0 ? null : end + 2;
}

(int, _ExprToken)? _scanNextToken(String src, int i) {
  final int c = src.codeUnitAt(i);
  if (_isDigit(c) ||
      (c == 0x2E && i + 1 < src.length && _isDigit(src.codeUnitAt(i + 1)))) {
    return _scanNumberToken(src, i);
  }
  if (c == 0x22 || c == 0x27) return _scanStringToken(src, i, c);
  if (_isIdentStart(c)) return _scanIdentToken(src, i);
  return _scanPunctOrOpToken(src, i);
}

int _scanDigits(String src, int i) {
  while (i < src.length && _isDigit(src.codeUnitAt(i))) {
    i++;
  }
  return i;
}

(int, _ExprToken)? _scanNumberToken(String src, int start) {
  final int n = src.length;
  int i = _scanDigits(src, start);
  if (i < n && src.codeUnitAt(i) == 0x2E) {
    i = _scanDigits(src, i + 1);
  }
  if (i < n && (src.codeUnitAt(i) == 0x65 || src.codeUnitAt(i) == 0x45)) {
    i++;
    if (i < n && (src.codeUnitAt(i) == 0x2B || src.codeUnitAt(i) == 0x2D)) {
      i++;
    }
    i = _scanDigits(src, i);
  }
  final String lex = src.substring(start, i);
  final double? parsed = double.tryParse(lex);
  if (parsed == null) return null;
  return (i, _ExprToken(_TokKind.num, lex, numVal: parsed));
}

(int, _ExprToken)? _scanStringToken(String src, int start, int quote) {
  final StringBuffer buf = StringBuffer();
  int i = start + 1;
  while (i < src.length) {
    final int c = src.codeUnitAt(i);
    if (c == quote) {
      return (i + 1, _ExprToken(_TokKind.str, buf.toString()));
    }
    if (c == 0x5C && i + 1 < src.length) {
      i++;
      final int esc = src.codeUnitAt(i);
      buf.write(switch (esc) {
        0x6E => '\n',
        0x72 => '\r',
        0x74 => '\t',
        _ => String.fromCharCode(esc),
      });
      i++;
      continue;
    }
    buf.writeCharCode(c);
    i++;
  }
  return null;
}

(int, _ExprToken) _scanIdentToken(String src, int start) {
  int i = start + 1;
  while (i < src.length && _isIdentCont(src.codeUnitAt(i))) {
    i++;
  }
  return (i, _ExprToken(_TokKind.ident, src.substring(start, i)));
}

(int, _ExprToken)? _scanPunctOrOpToken(String src, int i) {
  final String rest = src.substring(i);
  const List<(String, _TokKind)> multi = <(String, _TokKind)>[
    ('===', _TokKind.eq),
    ('!==', _TokKind.neq),
    ('==', _TokKind.eq),
    ('!=', _TokKind.neq),
    ('<=', _TokKind.lte),
    ('>=', _TokKind.gte),
    ('&&', _TokKind.and),
    ('||', _TokKind.or),
    ('+=', _TokKind.plusAssign),
    ('-=', _TokKind.minusAssign),
    ('*=', _TokKind.starAssign),
    ('/=', _TokKind.slashAssign),
  ];
  for (final (String op, _TokKind kind) in multi) {
    if (rest.startsWith(op)) {
      return (i + op.length, _ExprToken(kind, op));
    }
  }
  final _TokKind? single = _singleCharTokenKind(src.codeUnitAt(i));
  if (single == null) return null;
  return (i + 1, _ExprToken(single, src[i]));
}

_TokKind? _singleCharTokenKind(int c) => switch (c) {
      0x28 => _TokKind.lparen,
      0x29 => _TokKind.rparen,
      0x5B => _TokKind.lbracket,
      0x5D => _TokKind.rbracket,
      0x7B => _TokKind.lbrace,
      0x7D => _TokKind.rbrace,
      0x2C => _TokKind.comma,
      0x3B => _TokKind.semi,
      0x2E => _TokKind.dot,
      0x3F => _TokKind.qmark,
      0x3A => _TokKind.colon,
      0x2B => _TokKind.plus,
      0x2D => _TokKind.minus,
      0x2A => _TokKind.star,
      0x2F => _TokKind.slash,
      0x25 => _TokKind.percent,
      0x21 => _TokKind.bang,
      0x3D => _TokKind.assign,
      0x3C => _TokKind.lt,
      0x3E => _TokKind.gt,
      _ => null,
    };

// ---------------------------------------------------------------------------
// AST
// ---------------------------------------------------------------------------

sealed class _ExprStmt {
  const _ExprStmt();
}

final class _VarDeclStmt extends _ExprStmt {
  const _VarDeclStmt(this.decls);
  final List<(String name, _ExprNode? init)> decls;
}

final class _ReturnStmt extends _ExprStmt {
  const _ReturnStmt(this.expr);
  final _ExprNode expr;
}

final class _IfStmt extends _ExprStmt {
  const _IfStmt(this.cond, this.thenBranch, this.elseBranch);
  final _ExprNode cond;
  final _ExprStmt thenBranch;
  final _ExprStmt? elseBranch;
}

final class _BlockStmt extends _ExprStmt {
  const _BlockStmt(this.stmts);
  final List<_ExprStmt> stmts;
}

final class _ExprOnlyStmt extends _ExprStmt {
  const _ExprOnlyStmt(this.expr);
  final _ExprNode expr;
}

sealed class _ExprNode {
  const _ExprNode();
}

final class _NumLitNode extends _ExprNode {
  const _NumLitNode(this.v);
  final double v;
}

final class _StrLitNode extends _ExprNode {
  const _StrLitNode(this.v);
  final String v;
}

final class _BoolLitNode extends _ExprNode {
  const _BoolLitNode(this.v);
  final bool v;
}

final class _IdentNode extends _ExprNode {
  const _IdentNode(this.name);
  final String name;
}

final class _ArrayLitNode extends _ExprNode {
  const _ArrayLitNode(this.elements);
  final List<_ExprNode> elements;
}

final class _AssignNode extends _ExprNode {
  const _AssignNode(this.name, this.op, this.rhs);
  final String name;
  final _TokKind op;
  final _ExprNode rhs;
}

final class _UnaryNode extends _ExprNode {
  const _UnaryNode(this.op, this.operand);
  final _TokKind op;
  final _ExprNode operand;
}

final class _BinaryNode extends _ExprNode {
  const _BinaryNode(this.op, this.left, this.right);
  final _TokKind op;
  final _ExprNode left;
  final _ExprNode right;
}

final class _TernaryNode extends _ExprNode {
  const _TernaryNode(this.cond, this.thenExpr, this.elseExpr);
  final _ExprNode cond;
  final _ExprNode thenExpr;
  final _ExprNode elseExpr;
}

final class _CallNode extends _ExprNode {
  const _CallNode(this.callee, this.args);
  final _ExprNode callee;
  final List<_ExprNode> args;
}

final class _IndexNode extends _ExprNode {
  const _IndexNode(this.target, this.index);
  final _ExprNode target;
  final _ExprNode index;
}

final class _MemberNode extends _ExprNode {
  const _MemberNode(this.target, this.member);
  final _ExprNode target;
  final String member;
}

// ---------------------------------------------------------------------------
// Recursive-descent parser
// ---------------------------------------------------------------------------

final class _ExprParser {
  _ExprParser(this._tokens);

  final List<_ExprToken> _tokens;
  int _pos = 0;

  _ExprToken get _cur => _tokens[_pos];
  bool get _atEnd => _cur.kind == _TokKind.eof;

  _ExprToken _advance() => _tokens[_pos++];

  bool _match(_TokKind kind) {
    if (_cur.kind != kind) return false;
    _pos++;
    return true;
  }

  bool _matchKeyword(String kw) {
    if (_cur.kind == _TokKind.ident && _cur.text == kw) {
      _pos++;
      return true;
    }
    return false;
  }

  List<_ExprStmt>? parseProgram() {
    final List<_ExprStmt> stmts = <_ExprStmt>[];
    while (!_atEnd) {
      if (_match(_TokKind.semi)) continue;
      final _ExprStmt? stmt = _parseStmt();
      if (stmt == null) return null;
      stmts.add(stmt);
    }
    return stmts;
  }

  _ExprStmt? _parseStmt() {
    if (_matchKeyword('var') ||
        _matchKeyword('let') ||
        _matchKeyword('const')) {
      return _parseVarDecl();
    }
    if (_matchKeyword('return')) {
      final _ExprNode? expr = _parseExpr();
      if (expr == null) return null;
      _match(_TokKind.semi);
      return _ReturnStmt(expr);
    }
    if (_matchKeyword('if')) return _parseIfStmt();
    if (_match(_TokKind.lbrace)) return _parseBlockStmt();
    final _ExprNode? expr = _parseExpr();
    if (expr == null) return null;
    _match(_TokKind.semi);
    return _ExprOnlyStmt(expr);
  }

  _ExprStmt? _parseVarDecl() {
    final List<(String, _ExprNode?)> decls = <(String, _ExprNode?)>[];
    do {
      if (_cur.kind != _TokKind.ident) return null;
      final String name = _advance().text;
      _ExprNode? init;
      if (_match(_TokKind.assign)) {
        init = _parseExpr();
        if (init == null) return null;
      }
      decls.add((name, init));
    } while (_match(_TokKind.comma));
    _match(_TokKind.semi);
    return _VarDeclStmt(decls);
  }

  _ExprStmt? _parseIfStmt() {
    if (!_match(_TokKind.lparen)) return null;
    final _ExprNode? cond = _parseExpr();
    if (cond == null || !_match(_TokKind.rparen)) return null;
    final _ExprStmt? thenBranch = _parseStmt();
    if (thenBranch == null) return null;
    _ExprStmt? elseBranch;
    if (_matchKeyword('else')) {
      elseBranch = _parseStmt();
      if (elseBranch == null) return null;
    }
    return _IfStmt(cond, thenBranch, elseBranch);
  }

  _ExprStmt? _parseBlockStmt() {
    final List<_ExprStmt> stmts = <_ExprStmt>[];
    while (!_atEnd && _cur.kind != _TokKind.rbrace) {
      if (_match(_TokKind.semi)) continue;
      final _ExprStmt? stmt = _parseStmt();
      if (stmt == null) return null;
      stmts.add(stmt);
    }
    if (!_match(_TokKind.rbrace)) return null;
    return _BlockStmt(stmts);
  }

  _ExprNode? _parseExpr() => _parseAssign();

  _ExprNode? _parseAssign() {
    final _ExprNode? left = _parseTernary();
    if (left == null) return null;
    if (_isAssignOp(_cur.kind)) {
      if (left is! _IdentNode) return null;
      final _TokKind op = _advance().kind;
      final _ExprNode? rhs = _parseAssign();
      if (rhs == null) return null;
      return _AssignNode(left.name, op, rhs);
    }
    return left;
  }

  bool _isAssignOp(_TokKind k) =>
      k == _TokKind.assign ||
      k == _TokKind.plusAssign ||
      k == _TokKind.minusAssign ||
      k == _TokKind.starAssign ||
      k == _TokKind.slashAssign;

  _ExprNode? _parseTernary() {
    final _ExprNode? cond = _parseOr();
    if (cond == null) return null;
    if (!_match(_TokKind.qmark)) return cond;
    final _ExprNode? thenExpr = _parseAssign();
    if (thenExpr == null || !_match(_TokKind.colon)) return null;
    final _ExprNode? elseExpr = _parseAssign();
    if (elseExpr == null) return null;
    return _TernaryNode(cond, thenExpr, elseExpr);
  }

  _ExprNode? _parseLeftAssoc(
    _ExprNode? Function() nextLevel,
    bool Function(_TokKind) matchOp,
  ) {
    final _ExprNode? first = nextLevel();
    if (first == null) return null;
    _ExprNode left = first;
    while (matchOp(_cur.kind)) {
      final _TokKind op = _advance().kind;
      final _ExprNode? right = nextLevel();
      if (right == null) return null;
      left = _BinaryNode(op, left, right);
    }
    return left;
  }

  _ExprNode? _parseOr() =>
      _parseLeftAssoc(_parseAnd, (_TokKind k) => k == _TokKind.or);

  _ExprNode? _parseAnd() =>
      _parseLeftAssoc(_parseEq, (_TokKind k) => k == _TokKind.and);

  _ExprNode? _parseEq() => _parseLeftAssoc(
        _parseCmp,
        (_TokKind k) => k == _TokKind.eq || k == _TokKind.neq,
      );

  _ExprNode? _parseCmp() => _parseLeftAssoc(
        _parseAdd,
        (_TokKind k) =>
            k == _TokKind.lt ||
            k == _TokKind.lte ||
            k == _TokKind.gt ||
            k == _TokKind.gte,
      );

  _ExprNode? _parseAdd() => _parseLeftAssoc(
        _parseMul,
        (_TokKind k) => k == _TokKind.plus || k == _TokKind.minus,
      );

  _ExprNode? _parseMul() => _parseLeftAssoc(
        _parseUnary,
        (_TokKind k) =>
            k == _TokKind.star || k == _TokKind.slash || k == _TokKind.percent,
      );

  _ExprNode? _parseUnary() {
    if (_cur.kind == _TokKind.minus ||
        _cur.kind == _TokKind.plus ||
        _cur.kind == _TokKind.bang) {
      final _TokKind op = _advance().kind;
      final _ExprNode? operand = _parseUnary();
      return operand == null ? null : _UnaryNode(op, operand);
    }
    return _parsePostfix();
  }

  _ExprNode? _parsePostfix() {
    final _ExprNode? first = _parsePrimary();
    if (first == null) return null;
    _ExprNode expr = first;
    while (_isPostfixStart(_cur.kind)) {
      final _ExprNode? next = _parsePostfixStep(expr);
      if (next == null) return null;
      expr = next;
    }
    return expr;
  }

  bool _isPostfixStart(_TokKind k) =>
      k == _TokKind.lparen || k == _TokKind.lbracket || k == _TokKind.dot;

  _ExprNode? _parsePostfixStep(_ExprNode target) {
    if (_match(_TokKind.lparen)) {
      final List<_ExprNode>? args = _parseArgList();
      return args == null ? null : _CallNode(target, args);
    }
    if (_match(_TokKind.lbracket)) {
      final _ExprNode? idx = _parseExpr();
      if (idx == null || !_match(_TokKind.rbracket)) return null;
      return _IndexNode(target, idx);
    }
    _advance(); // '.'
    return _cur.kind == _TokKind.ident
        ? _MemberNode(target, _advance().text)
        : null;
  }

  List<_ExprNode>? _parseArgList() {
    final List<_ExprNode> args = <_ExprNode>[];
    if (_match(_TokKind.rparen)) return args;
    do {
      final _ExprNode? arg = _parseExpr();
      if (arg == null) return null;
      args.add(arg);
    } while (_match(_TokKind.comma));
    return _match(_TokKind.rparen) ? args : null;
  }

  _ExprNode? _parsePrimary() {
    final _ExprToken tok = _cur;
    switch (tok.kind) {
      case _TokKind.num:
        _advance();
        return _NumLitNode(tok.numVal);
      case _TokKind.str:
        _advance();
        return _StrLitNode(tok.text);
      case _TokKind.ident:
        _advance();
        if (tok.text == 'true') return const _BoolLitNode(true);
        if (tok.text == 'false') return const _BoolLitNode(false);
        return _IdentNode(tok.text);
      case _TokKind.lbracket:
        return _parseArrayLit();
      case _TokKind.lparen:
        _advance();
        final _ExprNode? inner = _parseExpr();
        return (inner != null && _match(_TokKind.rparen)) ? inner : null;
      default:
        return null;
    }
  }

  _ExprNode? _parseArrayLit() {
    _advance(); // '['
    final List<_ExprNode> elems = <_ExprNode>[];
    if (_match(_TokKind.rbracket)) return _ArrayLitNode(elems);
    do {
      if (_cur.kind == _TokKind.rbracket) break;
      final _ExprNode? elem = _parseExpr();
      if (elem == null) return null;
      elems.add(elem);
    } while (_match(_TokKind.comma));
    return _match(_TokKind.rbracket) ? _ArrayLitNode(elems) : null;
  }
}

// ---------------------------------------------------------------------------
// Runtime values & evaluator
// ---------------------------------------------------------------------------

sealed class _ExprVal {
  const _ExprVal();
}

final class _ExprNum extends _ExprVal {
  const _ExprNum(this.v);
  final double v;
}

final class _ExprStr extends _ExprVal {
  const _ExprStr(this.v);
  final String v;
}

final class _ExprBool extends _ExprVal {
  const _ExprBool(this.v);
  final bool v;
}

final class _ExprVec extends _ExprVal {
  const _ExprVec(this.v);
  final List<double> v;
}

final class _ExprKey extends _ExprVal {
  const _ExprKey({
    required this.index,
    required this.time,
    required this.value,
  });

  final int index;
  final double time;
  final _ExprVal value;
}

final class _ExprNamespace extends _ExprVal {
  const _ExprNamespace(this.kind);
  final String kind; // 'Math' or 'thisProperty'
}

final class _ExprEvaluator {
  _ExprEvaluator({
    required this.baseProp,
    required this.fps,
    required this.layerIndex,
    required this.seed,
  });

  final _ExprBaseProp baseProp;
  final double fps;
  final int layerIndex;
  final int seed;

  final Map<String, _ExprVal?> _env = <String, _ExprVal?>{};
  double _frame = 0.0;
  bool _returned = false;
  _ExprVal? _returnVal;
  _ExprVal? _lastExprVal;

  _ExprVal? evaluate(List<_ExprStmt> program, double frame) {
    _env.clear();
    _frame = frame;
    _returned = false;
    _returnVal = null;
    _lastExprVal = null;

    for (final _ExprStmt stmt in program) {
      if (!_execStmt(stmt)) return null;
      if (_returned) return _returnVal;
    }
    if (_env.containsKey(r'$bm_rt') && _env[r'$bm_rt'] != null) {
      return _env[r'$bm_rt'];
    }
    return _lastExprVal;
  }

  bool _execStmt(_ExprStmt stmt) => switch (stmt) {
        _VarDeclStmt(:final List<(String, _ExprNode?)> decls) =>
          _execVarDecls(decls),
        _ReturnStmt(:final _ExprNode expr) => _execReturn(expr),
        _IfStmt(
          :final _ExprNode cond,
          :final _ExprStmt thenBranch,
          :final _ExprStmt? elseBranch,
        ) =>
          _execIf(cond, thenBranch, elseBranch),
        _BlockStmt(:final List<_ExprStmt> stmts) => _execBlock(stmts),
        _ExprOnlyStmt(:final _ExprNode expr) => _execExprOnly(expr),
      };

  bool _execVarDecls(List<(String, _ExprNode?)> decls) {
    for (final (String name, _ExprNode? init) in decls) {
      if (init == null) {
        _env[name] = null;
        continue;
      }
      final _ExprVal? v = _evalNode(init);
      if (v == null) return false;
      _env[name] = v;
    }
    return true;
  }

  bool _execReturn(_ExprNode expr) {
    final _ExprVal? v = _evalNode(expr);
    if (v == null) return false;
    _returnVal = v;
    _returned = true;
    return true;
  }

  bool _execIf(_ExprNode cond, _ExprStmt thenBranch, _ExprStmt? elseBranch) {
    final _ExprVal? cv = _evalNode(cond);
    if (cv == null) return false;
    if (_isTruthy(cv)) return _execStmt(thenBranch);
    return elseBranch == null || _execStmt(elseBranch);
  }

  bool _execBlock(List<_ExprStmt> stmts) {
    for (final _ExprStmt s in stmts) {
      if (!_execStmt(s)) return false;
      if (_returned) return true;
    }
    return true;
  }

  bool _execExprOnly(_ExprNode expr) {
    final _ExprVal? v = _evalNode(expr);
    if (v == null) return false;
    _lastExprVal = v;
    return true;
  }

  _ExprVal? _evalNode(_ExprNode node) => switch (node) {
        _NumLitNode(:final double v) => _ExprNum(v),
        _StrLitNode(:final String v) => _ExprStr(v),
        _BoolLitNode(:final bool v) => _ExprBool(v),
        _IdentNode(:final String name) => _resolveIdent(name),
        _ArrayLitNode(:final List<_ExprNode> elements) =>
          _evalArrayLit(elements),
        _AssignNode(
          :final String name,
          :final _TokKind op,
          :final _ExprNode rhs
        ) =>
          _evalAssign(name, op, rhs),
        _UnaryNode(:final _TokKind op, :final _ExprNode operand) =>
          _evalUnary(op, operand),
        _BinaryNode(
          :final _TokKind op,
          :final _ExprNode left,
          :final _ExprNode right
        ) =>
          _evalBinary(op, left, right),
        _TernaryNode(
          :final _ExprNode cond,
          :final _ExprNode thenExpr,
          :final _ExprNode elseExpr
        ) =>
          _evalTernary(cond, thenExpr, elseExpr),
        _CallNode(:final _ExprNode callee, :final List<_ExprNode> args) =>
          _evalCall(callee, args),
        _IndexNode(:final _ExprNode target, :final _ExprNode index) =>
          _evalIndex(target, index),
        _MemberNode(:final _ExprNode target, :final String member) =>
          _evalMember(target, member),
      };

  _ExprVal? _resolveIdent(String name) {
    if (_env.containsKey(name)) return _env[name];
    return switch (name) {
      'time' => _ExprNum(_frame / fps),
      'value' => baseProp.evalAtFrame(_frame),
      'index' => _ExprNum(layerIndex.toDouble()),
      'numKeys' => _ExprNum(baseProp.numKeys.toDouble()),
      'Math' => const _ExprNamespace('Math'),
      'thisProperty' => const _ExprNamespace('thisProperty'),
      _ => null,
    };
  }

  _ExprVal? _evalArrayLit(List<_ExprNode> elements) {
    final List<double> vals = <double>[];
    for (final _ExprNode elem in elements) {
      final _ExprVal? v = _evalNode(elem);
      final double? d = _asNum(v);
      if (d == null) return null;
      vals.add(d);
    }
    return _ExprVec(vals);
  }

  _ExprVal? _evalAssign(String name, _TokKind op, _ExprNode rhs) {
    final _ExprVal? rv = _evalNode(rhs);
    if (rv == null) return null;
    if (op == _TokKind.assign) {
      _env[name] = rv;
      return rv;
    }
    final _ExprVal? cur = _resolveIdent(name);
    if (cur == null) return null;
    final _TokKind binOp = switch (op) {
      _TokKind.plusAssign => _TokKind.plus,
      _TokKind.minusAssign => _TokKind.minus,
      _TokKind.starAssign => _TokKind.star,
      _ => _TokKind.slash,
    };
    final _ExprVal? combined = _applyArithmetic(binOp, cur, rv);
    if (combined == null) return null;
    _env[name] = combined;
    return combined;
  }

  _ExprVal? _evalUnary(_TokKind op, _ExprNode operand) {
    final _ExprVal? v = _evalNode(operand);
    if (v == null) return null;
    return switch (op) {
      _TokKind.bang => _ExprBool(!_isTruthy(v)),
      _TokKind.plus => v is _ExprNum || v is _ExprVec ? v : null,
      _TokKind.minus => _negateVal(v),
      _ => null,
    };
  }

  _ExprVal? _evalTernary(
    _ExprNode cond,
    _ExprNode thenExpr,
    _ExprNode elseExpr,
  ) {
    final _ExprVal? cv = _evalNode(cond);
    if (cv == null) return null;
    return _evalNode(_isTruthy(cv) ? thenExpr : elseExpr);
  }

  _ExprVal? _evalBinary(_TokKind op, _ExprNode left, _ExprNode right) {
    if (op == _TokKind.and || op == _TokKind.or) {
      return _evalLogical(op, left, right);
    }
    final _ExprVal? lv = _evalNode(left);
    final _ExprVal? rv = _evalNode(right);
    if (lv == null || rv == null) return null;
    return switch (op) {
      _TokKind.plus ||
      _TokKind.minus ||
      _TokKind.star ||
      _TokKind.slash ||
      _TokKind.percent =>
        _applyArithmetic(op, lv, rv),
      _TokKind.eq => _ExprBool(_valsEqual(lv, rv)),
      _TokKind.neq => _ExprBool(!_valsEqual(lv, rv)),
      _TokKind.lt ||
      _TokKind.lte ||
      _TokKind.gt ||
      _TokKind.gte =>
        _applyComparison(op, lv, rv),
      _ => null,
    };
  }

  _ExprVal? _evalLogical(_TokKind op, _ExprNode left, _ExprNode right) {
    final _ExprVal? lv = _evalNode(left);
    if (lv == null) return null;
    final bool lt = _isTruthy(lv);
    if (op == _TokKind.and) return lt ? _evalNode(right) : lv;
    return lt ? lv : _evalNode(right);
  }

  _ExprVal? _evalIndex(_ExprNode target, _ExprNode index) {
    final _ExprVal? tv = _evalNode(target);
    final double? idxD = _asNum(_evalNode(index));
    if (tv is! _ExprVec || idxD == null) return null;
    final int idx = idxD.round();
    if (idx < 0 || idx >= tv.v.length) return null;
    return _ExprNum(tv.v[idx]);
  }

  _ExprVal? _evalMember(_ExprNode target, String member) {
    final _ExprVal? tv = _evalNode(target);
    return switch ((tv, member)) {
      (_ExprKey(:final double time), 'time') => _ExprNum(time),
      (_ExprKey(:final _ExprVal value), 'value') => value,
      (_ExprKey(:final int index), 'index') => _ExprNum(index.toDouble()),
      (_ExprVec(:final List<double> v), 'length') =>
        _ExprNum(v.length.toDouble()),
      (_ExprNamespace(kind: 'Math'), 'PI') => const _ExprNum(math.pi),
      (_ExprNamespace(kind: 'Math'), 'E') => const _ExprNum(math.e),
      (_ExprNamespace(kind: 'Math'), 'LN2') => const _ExprNum(math.ln2),
      (_ExprNamespace(kind: 'Math'), 'LN10') => const _ExprNum(math.ln10),
      (_ExprNamespace(kind: 'Math'), 'SQRT2') => const _ExprNum(math.sqrt2),
      (_ExprNamespace(kind: 'thisProperty'), 'value') =>
        baseProp.evalAtFrame(_frame),
      (_ExprNamespace(kind: 'thisProperty'), 'numKeys') =>
        _ExprNum(baseProp.numKeys.toDouble()),
      _ => null,
    };
  }

  _ExprVal? _evalCall(_ExprNode callee, List<_ExprNode> argNodes) {
    final List<_ExprVal> args = <_ExprVal>[];
    for (final _ExprNode a in argNodes) {
      final _ExprVal? av = _evalNode(a);
      if (av == null) return null;
      args.add(av);
    }
    if (callee is _IdentNode) {
      return _dispatchGlobalCall(callee.name, args);
    }
    if (callee is _MemberNode) {
      final _ExprVal? target = _evalNode(callee.target);
      if (target is _ExprNamespace && target.kind == 'Math') {
        return _dispatchMathCall(callee.member, args);
      }
      if (target is _ExprNamespace && target.kind == 'thisProperty') {
        return _dispatchPropertyCall(callee.member, args);
      }
    }
    return null;
  }

  _ExprVal? _dispatchGlobalCall(String name, List<_ExprVal> args) {
    final _ExprVal? propHit = _dispatchPropertyCall(name, args);
    if (propHit != null) return propHit;
    return switch (name) {
      'linear' ||
      'ease' ||
      'easeIn' ||
      'easeOut' =>
        _evalInterpCall(name, args),
      'clamp' => _evalClampCall(args),
      'sum' || r'$bm_sum' || 'add' => _evalBmBinary(_TokKind.plus, args),
      'sub' || r'$bm_sub' => _evalBmBinary(_TokKind.minus, args),
      'mul' || r'$bm_mul' => _evalBmBinary(_TokKind.star, args),
      'div' || r'$bm_div' => _evalBmBinary(_TokKind.slash, args),
      'mod' || r'$bm_mod' => _evalBmBinary(_TokKind.percent, args),
      r'$bm_neg' => args.length == 1 ? _negateVal(args[0]) : null,
      'degreesToRadians' => _unaryMath(args, (double d) => d * math.pi / 180.0),
      'radiansToDegrees' => _unaryMath(args, (double r) => r * 180.0 / math.pi),
      'length' => _evalLengthCall(args),
      _ => null,
    };
  }

  _ExprVal? _dispatchPropertyCall(String name, List<_ExprVal> args) =>
      switch (name) {
        'loopOut' || 'loop_out' => _evalLoop(args, isOut: true),
        'loopIn' || 'loop_in' => _evalLoop(args, isOut: false),
        'wiggle' => _evalWiggle(args),
        'valueAtTime' => _evalValueAtTime(args),
        'key' => _evalKeyLookup(args),
        _ => null,
      };

  _ExprVal? _evalValueAtTime(List<_ExprVal> args) {
    if (args.length != 1) return null;
    final double? t = _asNum(args[0]);
    return t == null ? null : baseProp.evalAtFrame(t * fps);
  }

  _ExprVal? _evalKeyLookup(List<_ExprVal> args) {
    if (args.length != 1) return null;
    final double? n = _asNum(args[0]);
    return n == null ? null : baseProp.keyAtOneBased(n.round());
  }

  // -------------------------------------------------------------------------
  // loopOut / loopIn (cycle, pingpong, offset, continue)
  // -------------------------------------------------------------------------

  _ExprVal? _evalLoop(List<_ExprVal> args, {required bool isOut}) {
    final (String mode, int numKfs)? parsed = _parseLoopArgs(args);
    if (parsed == null) return null;
    final int n = baseProp.numKeys;
    if (n < 2) return baseProp.evalAtFrame(_frame);

    final (double tStart, double tEnd) =
        _resolveLoopBounds(n, parsed.$2, isOut: isOut);
    final double dur = tEnd - tStart;
    if (dur <= 1e-6 || (isOut ? _frame <= tEnd : _frame >= tStart)) {
      return baseProp.evalAtFrame(_frame);
    }
    return isOut
        ? _evalLoopOutMode(parsed.$1, tStart, tEnd, dur)
        : _evalLoopInMode(parsed.$1, tStart, tEnd, dur);
  }

  (String, int)? _parseLoopArgs(List<_ExprVal> args) {
    if (args.isNotEmpty && args[0] is! _ExprStr) return null;
    final String mode =
        args.isNotEmpty ? (args[0] as _ExprStr).v.toLowerCase() : 'cycle';
    final int numKfs = args.length >= 2 ? (_asNum(args[1])?.round() ?? -1) : 0;
    return numKfs < 0 ? null : (mode, numKfs);
  }

  (double, double) _resolveLoopBounds(
    int n,
    int numKfs, {
    required bool isOut,
  }) {
    final bool all = numKfs == 0 || numKfs >= n - 1;
    final int startIdx = isOut ? (all ? 0 : n - 1 - numKfs) : 0;
    final int endIdx = isOut ? n - 1 : (all ? n - 1 : numKfs);
    return (baseProp.keyFrames[startIdx], baseProp.keyFrames[endIdx]);
  }

  _ExprVal? _evalLoopOutMode(
    String mode,
    double tStart,
    double tEnd,
    double dur,
  ) {
    final double span = _frame - tStart;
    final int cycles = (span / dur).floor();
    final double rem = span - cycles * dur;
    switch (mode) {
      case 'cycle':
        return baseProp.evalAtFrame(tStart + rem);
      case 'pingpong':
        return baseProp.evalAtFrame(cycles.isEven ? tStart + rem : tEnd - rem);
      case 'offset':
        final _ExprVal vStart = baseProp.evalAtFrame(tStart);
        final _ExprVal vEnd = baseProp.evalAtFrame(tEnd);
        final _ExprVal vDelta = _applyArithmetic(_TokKind.minus, vEnd, vStart)!;
        final _ExprVal vOff = _applyArithmetic(
            _TokKind.star, vDelta, _ExprNum(cycles.toDouble()))!;
        return _applyArithmetic(
          _TokKind.plus,
          baseProp.evalAtFrame(tStart + rem),
          vOff,
        );
      case 'continue':
        final double eps = math.min(0.01, dur * 0.01);
        final _ExprVal vEnd = baseProp.evalAtFrame(tEnd);
        final _ExprVal vPrev = baseProp.evalAtFrame(tEnd - eps);
        final _ExprVal vel = _applyArithmetic(
          _TokKind.slash,
          _applyArithmetic(_TokKind.minus, vEnd, vPrev)!,
          _ExprNum(eps),
        )!;
        final _ExprVal shift = _applyArithmetic(
          _TokKind.star,
          vel,
          _ExprNum(_frame - tEnd),
        )!;
        return _applyArithmetic(_TokKind.plus, vEnd, shift);
      default:
        return null;
    }
  }

  _ExprVal? _evalLoopInMode(
    String mode,
    double tStart,
    double tEnd,
    double dur,
  ) {
    final double before = tStart - _frame;
    final int cycles = (before / dur).floor();
    final double rem = before - cycles * dur;
    switch (mode) {
      case 'cycle':
        return baseProp.evalAtFrame(rem <= 1e-9 ? tStart : tEnd - rem);
      case 'pingpong':
        return baseProp.evalAtFrame(cycles.isEven ? tStart + rem : tEnd - rem);
      case 'offset':
        final int k = (before / dur).ceil();
        final double mapped = _frame + k * dur;
        final _ExprVal vStart = baseProp.evalAtFrame(tStart);
        final _ExprVal vEnd = baseProp.evalAtFrame(tEnd);
        final _ExprVal vDelta = _applyArithmetic(_TokKind.minus, vEnd, vStart)!;
        final _ExprVal vOff =
            _applyArithmetic(_TokKind.star, vDelta, _ExprNum(k.toDouble()))!;
        return _applyArithmetic(
          _TokKind.minus,
          baseProp.evalAtFrame(mapped),
          vOff,
        );
      case 'continue':
        final double eps = math.min(0.01, dur * 0.01);
        final _ExprVal vStart = baseProp.evalAtFrame(tStart);
        final _ExprVal vNext = baseProp.evalAtFrame(tStart + eps);
        final _ExprVal vel = _applyArithmetic(
          _TokKind.slash,
          _applyArithmetic(_TokKind.minus, vNext, vStart)!,
          _ExprNum(eps),
        )!;
        final _ExprVal shift = _applyArithmetic(
          _TokKind.star,
          vel,
          _ExprNum(_frame - tStart),
        )!;
        return _applyArithmetic(_TokKind.plus, vStart, shift);
      default:
        return null;
    }
  }

  // -------------------------------------------------------------------------
  // Deterministic smooth value-noise wiggle(freq, amp[, octaves, amp_mult, t])
  // -------------------------------------------------------------------------

  _ExprVal? _evalWiggle(List<_ExprVal> args) {
    if (args.length < 2 || args.length > 5) return null;
    final double? freq = _asNum(args[0]);
    final double? amp = _asNum(args[1]);
    if (freq == null || amp == null) return null;
    final int octaves =
        (args.length >= 3 ? (_asNum(args[2])?.round() ?? 1) : 1).clamp(1, 6);
    final double ampMult = args.length >= 4 ? (_asNum(args[3]) ?? 0.5) : 0.5;
    final double tSec =
        args.length >= 5 ? (_asNum(args[4]) ?? (_frame / fps)) : (_frame / fps);

    final _ExprVal base = baseProp.evalAtFrame(tSec * fps);
    if (base is _ExprNum) {
      return _ExprNum(
        base.v + _sampleWiggleAxis(tSec, freq, amp, octaves, ampMult, 0),
      );
    }
    if (base is _ExprVec) {
      return _ExprVec(<double>[
        for (int d = 0; d < base.v.length; d++)
          base.v[d] + _sampleWiggleAxis(tSec, freq, amp, octaves, ampMult, d),
      ]);
    }
    return null;
  }

  double _sampleWiggleAxis(
    double tSec,
    double freq,
    double amp,
    int octaves,
    double ampMult,
    int dim,
  ) {
    if (freq.abs() <= 1e-9 || amp.abs() <= 1e-9) return 0.0;
    double sum = 0.0;
    double curFreq = freq;
    double curAmp = amp;
    for (int oct = 0; oct < octaves; oct++) {
      final int axisSeed =
          (seed ^ ((dim + 1) * 0x165667B1) ^ ((oct + 1) * 0x2C1B3C6D)) &
              0x7FFFFFFF;
      sum += _smoothNoise1D(tSec * curFreq, axisSeed) * curAmp;
      curFreq *= 2.0;
      curAmp *= ampMult;
    }
    return sum;
  }

  double _smoothNoise1D(double x, int axisSeed) {
    final int i0 = x.floor();
    final double u = x - i0;
    // Quintic smootherstep for C2-continuous smooth oscillation.
    final double s = u * u * u * (u * (u * 6.0 - 15.0) + 10.0);
    final double v0 = _deterministicLattice(axisSeed, i0);
    final double v1 = _deterministicLattice(axisSeed, i0 + 1);
    return v0 + (v1 - v0) * s;
  }

  double _deterministicLattice(int axisSeed, int lattice) {
    int h = (axisSeed ^ ((lattice * 0x27D4EB2D) & 0x7FFFFFFF)) & 0x7FFFFFFF;
    h = (((h ^ (h >>> 15)) * 0x165667B1) & 0x7FFFFFFF);
    h = (((h ^ (h >>> 13)) * 0x2C1B3C6D) & 0x7FFFFFFF);
    h = (h ^ (h >>> 16)) & 0x7FFFFFFF;
    return (h / 0x3FFFFFFF) - 1.0;
  }

  // -------------------------------------------------------------------------
  // linear / ease / easeIn / easeOut / clamp
  // -------------------------------------------------------------------------

  _ExprVal? _evalInterpCall(String name, List<_ExprVal> args) {
    final double? t;
    final double tMin;
    final double tMax;
    final _ExprVal v1;
    final _ExprVal v2;
    if (args.length == 3) {
      t = _asNum(args[0]);
      tMin = 0.0;
      tMax = 1.0;
      v1 = args[1];
      v2 = args[2];
    } else if (args.length == 5) {
      t = _asNum(args[0]);
      final double? lo = _asNum(args[1]);
      final double? hi = _asNum(args[2]);
      if (lo == null || hi == null) return null;
      tMin = lo;
      tMax = hi;
      v1 = args[3];
      v2 = args[4];
    } else {
      return null;
    }
    if (t == null) return null;

    final double span = tMax - tMin;
    final double u = span.abs() <= 1e-9
        ? (t >= tMax ? 1.0 : 0.0)
        : ((t - tMin) / span).clamp(0.0, 1.0);
    final double shaped = switch (name) {
      'ease' => u * u * (3.0 - 2.0 * u),
      'easeIn' => u * u * (2.0 - u),
      'easeOut' => u * (1.0 + u - u * u),
      _ => u,
    };
    return _lerpExprVal(v1, v2, shaped);
  }

  _ExprVal? _evalClampCall(List<_ExprVal> args) {
    if (args.length != 3) return null;
    final _ExprVal val = args[0];
    final _ExprVal lo = args[1];
    final _ExprVal hi = args[2];
    if (val is _ExprNum) {
      final double? a = _asNum(lo);
      final double? b = _asNum(hi);
      if (a == null || b == null) return null;
      return _ExprNum(val.v.clamp(math.min(a, b), math.max(a, b)));
    }
    if (val is _ExprVec) {
      final List<double> out = <double>[];
      for (int i = 0; i < val.v.length; i++) {
        final double? a = _componentAt(lo, i);
        final double? b = _componentAt(hi, i);
        if (a == null || b == null) return null;
        out.add(val.v[i].clamp(math.min(a, b), math.max(a, b)));
      }
      return _ExprVec(out);
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Math.* and Bodymovin helpers
  // -------------------------------------------------------------------------

  _ExprVal? _dispatchMathCall(String name, List<_ExprVal> args) =>
      switch (name) {
        'sin' => _unaryMath(args, math.sin),
        'cos' => _unaryMath(args, math.cos),
        'tan' => _unaryMath(args, math.tan),
        'asin' => _unaryMath(args, math.asin),
        'acos' => _unaryMath(args, math.acos),
        'atan' => _unaryMath(args, math.atan),
        'abs' => _unaryMath(args, (double x) => x.abs()),
        'floor' => _unaryMath(args, (double x) => x.floorToDouble()),
        'ceil' => _unaryMath(args, (double x) => x.ceilToDouble()),
        'round' => _unaryMath(args, (double x) => x.roundToDouble()),
        'sqrt' => _unaryMath(args, math.sqrt),
        'exp' => _unaryMath(args, math.exp),
        'log' => _unaryMath(args, math.log),
        'sign' => _unaryMath(args, (double x) => x.sign),
        'pow' =>
          _binaryMath(args, (double a, double b) => math.pow(a, b).toDouble()),
        'atan2' => _binaryMath(args, math.atan2),
        'min' => _variadicMath(args, math.min),
        'max' => _variadicMath(args, math.max),
        _ => null,
      };

  _ExprVal? _unaryMath(List<_ExprVal> args, double Function(double) fn) {
    if (args.length != 1) return null;
    final double? x = _asNum(args[0]);
    if (x == null) return null;
    final double r = fn(x);
    return r.isFinite ? _ExprNum(r) : null;
  }

  _ExprVal? _binaryMath(
    List<_ExprVal> args,
    double Function(double, double) fn,
  ) {
    if (args.length != 2) return null;
    final double? a = _asNum(args[0]);
    final double? b = _asNum(args[1]);
    if (a == null || b == null) return null;
    final double r = fn(a, b);
    return r.isFinite ? _ExprNum(r) : null;
  }

  _ExprVal? _variadicMath(
    List<_ExprVal> args,
    double Function(double, double) fn,
  ) {
    if (args.isEmpty) return null;
    double? acc = _asNum(args[0]);
    if (acc == null) return null;
    for (int i = 1; i < args.length; i++) {
      final double? v = _asNum(args[i]);
      if (v == null) return null;
      acc = fn(acc!, v);
    }
    return _ExprNum(acc!);
  }

  _ExprVal? _evalBmBinary(_TokKind op, List<_ExprVal> args) =>
      args.length == 2 ? _applyArithmetic(op, args[0], args[1]) : null;

  _ExprVal? _evalLengthCall(List<_ExprVal> args) {
    if (args.length == 1) {
      return switch (args[0]) {
        _ExprNum(:final double v) => _ExprNum(v.abs()),
        _ExprVec(:final List<double> v) => _ExprNum(
            math.sqrt(v.fold<double>(0.0, (double s, double e) => s + e * e))),
        _ => null,
      };
    }
    if (args.length == 2) {
      final _ExprVal? diff = _applyArithmetic(_TokKind.minus, args[0], args[1]);
      return diff == null ? null : _evalLengthCall(<_ExprVal>[diff]);
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// Arithmetic & value helpers
// ---------------------------------------------------------------------------

double? _asNum(_ExprVal? v) => switch (v) {
      _ExprNum(:final double v) when v.isFinite => v,
      _ExprBool(:final bool v) => v ? 1.0 : 0.0,
      _ => null,
    };

double? _componentAt(_ExprVal v, int idx) => switch (v) {
      _ExprNum(v: final double n) => n,
      _ExprVec(v: final List<double> list) =>
        idx < list.length ? list[idx] : 0.0,
      _ => null,
    };

bool _isTruthy(_ExprVal v) => switch (v) {
      _ExprBool(v: final bool b) => b,
      _ExprNum(v: final double n) => n != 0.0 && !n.isNaN,
      _ExprStr(v: final String s) => s.isNotEmpty,
      _ExprVec() || _ExprKey() || _ExprNamespace() => true,
    };

bool _valsEqual(_ExprVal a, _ExprVal b) => switch ((a, b)) {
      (_ExprNum(v: final double x), _ExprNum(v: final double y)) =>
        (x - y).abs() <= 1e-9,
      (_ExprStr(v: final String x), _ExprStr(v: final String y)) => x == y,
      (_ExprBool(v: final bool x), _ExprBool(v: final bool y)) => x == y,
      _ => false,
    };

_ExprVal? _negateVal(_ExprVal v) => switch (v) {
      _ExprNum(v: final double n) => _ExprNum(-n),
      _ExprVec(v: final List<double> list) =>
        _ExprVec(<double>[for (final double e in list) -e]),
      _ => null,
    };

_ExprVal? _applyComparison(_TokKind op, _ExprVal a, _ExprVal b) {
  final double? x = _asNum(a);
  final double? y = _asNum(b);
  if (x == null || y == null) return null;
  return _ExprBool(switch (op) {
    _TokKind.lt => x < y,
    _TokKind.lte => x <= y,
    _TokKind.gt => x > y,
    _ => x >= y,
  });
}

double? _scalarArith(_TokKind op, double a, double b) {
  final double res = switch (op) {
    _TokKind.plus => a + b,
    _TokKind.minus => a - b,
    _TokKind.star => a * b,
    _TokKind.slash => b.abs() <= 1e-12 ? double.nan : a / b,
    _TokKind.percent => b.abs() <= 1e-12 ? double.nan : a % b,
    _ => double.nan,
  };
  return res.isFinite ? res : null;
}

_ExprVal? _applyArithmetic(_TokKind op, _ExprVal a, _ExprVal b) {
  final double? sa = _asNum(a);
  final double? sb = _asNum(b);
  if (sa != null && sb != null) {
    final double? r = _scalarArith(op, sa, sb);
    return r == null ? null : _ExprNum(r);
  }
  return (a is _ExprVec || b is _ExprVec)
      ? _applyVecArithmetic(op, a, b)
      : null;
}

_ExprVal? _applyVecArithmetic(_TokKind op, _ExprVal a, _ExprVal b) {
  final int len = math.max(
    a is _ExprVec ? a.v.length : 0,
    b is _ExprVec ? b.v.length : 0,
  );
  final List<double> out = <double>[];
  for (int i = 0; i < len; i++) {
    final double? ca = _componentAt(a, i);
    final double? cb = _componentAt(b, i);
    if (ca == null || cb == null) return null;
    final double? r = _scalarArith(op, ca, cb);
    if (r == null) return null;
    out.add(r);
  }
  return _ExprVec(out);
}

_ExprVal? _lerpExprVal(_ExprVal v1, _ExprVal v2, double u) {
  final double? s1 = _asNum(v1);
  final double? s2 = _asNum(v2);
  if (s1 != null && s2 != null) {
    return _ExprNum(s1 + (s2 - s1) * u);
  }
  if (v1 is _ExprVec || v2 is _ExprVec) {
    final int len = math.max(
      v1 is _ExprVec ? v1.v.length : 0,
      v2 is _ExprVec ? v2.v.length : 0,
    );
    final List<double> out = <double>[];
    for (int i = 0; i < len; i++) {
      final double? c1 = _componentAt(v1, i);
      final double? c2 = _componentAt(v2, i);
      if (c1 == null || c2 == null) return null;
      out.add(c1 + (c2 - c1) * u);
    }
    return _ExprVec(out);
  }
  return null;
}
