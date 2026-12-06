// Copyright 2026 The Flutter Authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Reproducible Chrome (Blink + Skia) reference frame generator for CSS-animated
// SVG conformance tests in `test_corpus/svg_css/`.
//
// Usage (from `vector_animations/examples/gallery`):
//   dart run tool/capture_svg_css_refs.dart
//   dart run tool/capture_svg_css_refs.dart --only=css_rotate_origin
//
// Launches local Google Chrome in headless mode, loads each SVG in a 256x256
// transparent viewport, seeks all CSS animations via the W3C Web Animations API
// (`document.getAnimations({ subtree: true })`), and captures deterministic
// RGBA PNG reference frames via Chrome DevTools Protocol (CDP).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const int _kSize = 256;

const List<String> _kChromeCandidates = <String>[
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
  'google-chrome',
  'chromium',
];

String _findChromeBinary() {
  final String? env = Platform.environment['CHROME_BIN'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) {
    return env;
  }
  for (final String path in _kChromeCandidates) {
    if (path.startsWith('/') && File(path).existsSync()) {
      return path;
    }
  }
  throw StateError(
    'Could not locate Google Chrome/Chromium binary. '
    'Set CHROME_BIN=/path/to/chrome.',
  );
}

final class _CdpClient {
  _CdpClient(this._ws) {
    _ws.listen(
      (Object? raw) {
        final Map<String, Object?> msg =
            jsonDecode(raw! as String) as Map<String, Object?>;
        final Object? id = msg['id'];
        if (id is int) {
          final Completer<Map<String, Object?>>? c = _pending.remove(id);
          if (c == null) return;
          if (msg.containsKey('error')) {
            c.completeError(StateError('CDP error: ${msg['error']}'));
          } else {
            c.complete(
              (msg['result'] as Map<String, Object?>?) ?? <String, Object?>{},
            );
          }
        } else if (msg['method'] is String) {
          final String method = msg['method']! as String;
          final Map<String, Object?> params =
              (msg['params'] as Map<String, Object?>?) ?? <String, Object?>{};
          final List<Completer<Map<String, Object?>>>? waiters =
              _eventWaiters.remove(method);
          if (waiters != null) {
            for (final Completer<Map<String, Object?>> w in waiters) {
              if (!w.isCompleted) w.complete(params);
            }
          }
        }
      },
      onError: (Object err) {
        for (final Completer<Map<String, Object?>> c in _pending.values) {
          if (!c.isCompleted) c.completeError(err);
        }
        _pending.clear();
      },
      onDone: () {
        for (final Completer<Map<String, Object?>> c in _pending.values) {
          if (!c.isCompleted) {
            c.completeError(StateError('CDP WebSocket closed unexpectedly'));
          }
        }
        _pending.clear();
      },
    );
  }

  final WebSocket _ws;
  int _nextId = 1;
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  final Map<String, List<Completer<Map<String, Object?>>>> _eventWaiters =
      <String, List<Completer<Map<String, Object?>>>>{};

  Future<Map<String, Object?>> send(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) {
    final int id = _nextId++;
    final Completer<Map<String, Object?>> c = Completer<Map<String, Object?>>();
    _pending[id] = c;
    _ws.add(jsonEncode(<String, Object?>{
      'id': id,
      'method': method,
      'params': params,
    }));
    return c.future;
  }

  Future<Map<String, Object?>> waitForEvent(String method) {
    final Completer<Map<String, Object?>> c = Completer<Map<String, Object?>>();
    _eventWaiters.putIfAbsent(method, () => <Completer<Map<String, Object?>>>[])
        .add(c);
    return c.future;
  }

  Future<void> close() => _ws.close();
}

Future<void> main(List<String> args) async {
  String? onlyFilter;
  bool smilMode = false;
  for (final String arg in args) {
    if (arg.startsWith('--only=')) {
      onlyFilter = arg.substring('--only='.length).trim();
    } else if (arg == '--smil') {
      smilMode = true;
    }
  }

  final Directory corpusDir =
      Directory(smilMode ? '../../../test_corpus/svg_smil' : '../../../test_corpus/svg_css');
  if (!corpusDir.existsSync()) {
    stderr.writeln('Corpus directory not found: ${corpusDir.absolute.path}');
    exitCode = 1;
    return;
  }

  final List<File> svgFiles = corpusDir
      .listSync()
      .whereType<File>()
      .where((File f) => f.path.endsWith('.svg'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));

  if (svgFiles.isEmpty) {
    stderr.writeln('No .svg files found in ${corpusDir.absolute.path}');
    exitCode = 1;
    return;
  }

  final String chromeBin = _findChromeBinary();
  final Directory tmpProfile =
      Directory.systemTemp.createTempSync('vanim_chrome_svg_css_');

  // Local HTTP server serving each standalone SVG with `image/svg+xml`.
  String currentSvg = '<svg xmlns="http://www.w3.org/2000/svg"/>';
  final HttpServer server =
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((HttpRequest req) {
    req.response.headers.contentType =
        ContentType('image', 'svg+xml', charset: 'utf-8');
    req.response.write(currentSvg);
    req.response.close();
  });

  Process? chrome;
  _CdpClient? cdp;
  try {
    chrome = await Process.start(
      chromeBin,
      <String>[
        '--headless=new',
        '--remote-debugging-port=0',
        '--user-data-dir=${tmpProfile.path}',
        '--no-first-run',
        '--no-default-browser-check',
        '--disable-extensions',
        '--disable-background-networking',
        '--disable-sync',
        '--mute-audio',
        '--force-device-scale-factor=1',
        '--window-size=$_kSize,$_kSize',
        'about:blank',
      ],
    );

    final Completer<String> wsUrlCompleter = Completer<String>();
    final RegExp wsRe = RegExp(r'DevTools listening on (ws://\S+)');
    chrome.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      final RegExpMatch? m = wsRe.firstMatch(line);
      if (m != null && !wsUrlCompleter.isCompleted) {
        wsUrlCompleter.complete(m.group(1)!);
      }
    });

    final String browserWsUrl = await wsUrlCompleter.future.timeout(
      const Duration(seconds: 15),
    );
    final Uri browserUri = Uri.parse(browserWsUrl);
    final int debugPort = browserUri.port;

    // Fetch Chrome version & page target WebSocket URL.
    final HttpClient httpClient = HttpClient();
    String chromeVersion = 'unknown';
    String pageWsUrl = '';
    try {
      final HttpClientRequest verReq =
          await httpClient.get('127.0.0.1', debugPort, '/json/version');
      final HttpClientResponse verResp = await verReq.close();
      final Map<String, Object?> verJson = jsonDecode(
        await verResp.transform(utf8.decoder).join(),
      ) as Map<String, Object?>;
      chromeVersion = (verJson['Browser'] as String?) ?? 'unknown';

      final HttpClientRequest listReq =
          await httpClient.get('127.0.0.1', debugPort, '/json/list');
      final HttpClientResponse listResp = await listReq.close();
      final List<Object?> targets = jsonDecode(
        await listResp.transform(utf8.decoder).join(),
      ) as List<Object?>;
      for (final Object? t in targets) {
        if (t is Map<String, Object?> && t['type'] == 'page') {
          pageWsUrl = (t['webSocketDebuggerUrl'] as String?) ?? '';
          if (pageWsUrl.isNotEmpty) break;
        }
      }
    } finally {
      httpClient.close();
    }

    if (pageWsUrl.isEmpty) {
      throw StateError('No Chrome page target found on port $debugPort');
    }

    stdout.writeln('Connected to $chromeVersion');
    final WebSocket ws = await WebSocket.connect(pageWsUrl);
    cdp = _CdpClient(ws);

    await cdp.send('Page.enable');
    await cdp.send('Runtime.enable');
    await cdp.send('Animation.enable');
    await cdp.send('Animation.setPlaybackRate', <String, Object?>{
      'playbackRate': 0,
    });
    await cdp.send('Emulation.setDeviceMetricsOverride', <String, Object?>{
      'width': _kSize,
      'height': _kSize,
      'deviceScaleFactor': 1,
      'mobile': false,
    });
    await cdp.send('Emulation.setDefaultBackgroundColorOverride',
        <String, Object?>{
      'color': <String, int>{'r': 0, 'g': 0, 'b': 0, 'a': 0},
    });

    int capturedCount = 0;
    for (final File svgFile in svgFiles) {
      final String base = svgFile.uri.pathSegments.last;
      final String name = base.substring(0, base.length - 4);
      if (onlyFilter != null && !name.contains(onlyFilter)) continue;

      final File metaFile = File('${corpusDir.path}/$name-meta.json');
      if (!metaFile.existsSync()) {
        stderr.writeln('Skipping $name: missing $name-meta.json');
        continue;
      }
      final Map<String, Object?> meta =
          jsonDecode(metaFile.readAsStringSync()) as Map<String, Object?>;
      final List<int> sampleTimesMs = <int>[
        for (final Object? v in (meta['sampleTimesMs'] as List<Object?>))
          (v! as num).round(),
      ];

      currentSvg = svgFile.readAsStringSync();

      // Pause all CSS animations from the very first frame before capturing so
      // Chrome's compositor never paints a mid-flight frame prior to seeking.
      await cdp.send('Emulation.setScriptExecutionDisabled', <String, Object?>{
        'value': false,
      });

      final Future<Map<String, Object?>> loadEvent =
          cdp.waitForEvent('Page.loadEventFired');
      await cdp.send('Page.navigate', <String, Object?>{
        'url': 'http://127.0.0.1:${server.port}/$name.svg?v=${DateTime.now().microsecondsSinceEpoch}',
      });
      await loadEvent;

      // Freeze all animations at load and force a clean paint before sampling.
      await cdp.send('Runtime.evaluate', <String, Object?>{
        'awaitPromise': true,
        'expression': smilMode
            ? '''
          (async () => {
            const svg = document.documentElement;
            if (typeof svg.pauseAnimations === 'function') {
              svg.pauseAnimations();
              svg.setCurrentTime(0);
            }
          })()
        '''
            : '''
          (async () => {
            const anims = document.getAnimations({ subtree: true });
            for (const a of anims) {
              a.pause();
              a.currentTime = 0;
            }
            await Promise.all(anims.map((a) => a.ready));
          })()
        ''',
      });

      for (final int timeMs in sampleTimesMs) {
        final Map<String, Object?> evalRes =
            await cdp.send('Runtime.evaluate', <String, Object?>{
          'awaitPromise': true,
          'returnByValue': true,
          'expression': smilMode
              ? '''
            (async () => {
              const svg = document.documentElement;
              if (typeof svg.pauseAnimations === 'function') {
                svg.pauseAnimations();
                svg.setCurrentTime(${timeMs / 1000.0});
              }
              svg.getBoundingClientRect();
              await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
              return 'smil=' + (typeof svg.getCurrentTime === 'function' ? svg.getCurrentTime().toFixed(3) : '0');
            })()
          '''
              : '''
            (async () => {
              const anims = document.getAnimations({ subtree: true });
              for (const a of anims) {
                a.pause();
                a.currentTime = $timeMs;
              }
              await Promise.all(anims.map((a) => a.ready));
              document.documentElement.getBoundingClientRect();
              await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
              const firstEl = anims[0]?.effect?.target;
              const tf = firstEl ? getComputedStyle(firstEl).transform : '';
              return anims.map((a) => Math.round(a.currentTime * 100) / 100).join(',') + ' tf=' + tf;
            })()
          ''',
        });
        final String animTimes =
            ((evalRes['result'] as Map<String, Object?>?)?['value']
                    as String?) ??
                '';

        final Map<String, Object?> shot =
            await cdp.send('Page.captureScreenshot', <String, Object?>{
          'format': 'png',
          'fromSurface': true,
          'clip': <String, Object?>{
            'x': 0,
            'y': 0,
            'width': _kSize,
            'height': _kSize,
            'scale': 1,
          },
        });
        final String b64 = shot['data']! as String;
        final File outPng = File('${corpusDir.path}/$name-${timeMs}ms.png');
        outPng.writeAsBytesSync(base64Decode(b64));
        capturedCount++;
        stdout.writeln(
          'Captured $name @ ${timeMs}ms (times=[$animTimes]) -> ${outPng.uri.pathSegments.last}',
        );
      }

      // Stamp Chrome version into meta.json for reproducibility.
      meta['chromeVersion'] = chromeVersion;
      metaFile.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(meta)}\n',
      );
    }

    stdout.writeln('Done! Captured $capturedCount Chrome reference PNGs.');
  } finally {
    await cdp?.close();
    if (chrome != null) {
      chrome.kill(ProcessSignal.sigterm);
      await chrome.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          chrome!.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
    await server.close(force: true);
    if (tmpProfile.existsSync()) {
      try {
        tmpProfile.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}
