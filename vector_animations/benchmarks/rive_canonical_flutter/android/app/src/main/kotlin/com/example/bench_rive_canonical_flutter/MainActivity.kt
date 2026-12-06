package com.example.bench_rive_canonical_flutter

import android.os.Bundle
import android.os.SystemClock
import android.os.Trace
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var onCreateNs: Long = 0L
    private var coldStartEnded: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        onCreateNs = SystemClock.elapsedRealtimeNanos()
        Trace.beginAsyncSection("a2a_cold_start", 1)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "a2a/trace",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "beginAsync" -> {
                    val name = call.argument<String>("name") ?: "a2a"
                    val cookie = call.argument<Int>("cookie") ?: 0
                    Trace.beginAsyncSection(name, cookie)
                    result.success(null)
                }
                "endAsync" -> {
                    val name = call.argument<String>("name") ?: "a2a"
                    val cookie = call.argument<Int>("cookie") ?: 0
                    Trace.endAsyncSection(name, cookie)
                    result.success(null)
                }
                "markFullyDrawn" -> {
                    if (!coldStartEnded) {
                        coldStartEnded = true
                        Trace.endAsyncSection("a2a_cold_start", 1)
                        reportFullyDrawn()
                    }
                    val elapsedMs = (SystemClock.elapsedRealtimeNanos() - onCreateNs) / 1_000_000.0
                    result.success(elapsedMs)
                }
                "getElapsedMs" -> {
                    val elapsedMs = (SystemClock.elapsedRealtimeNanos() - onCreateNs) / 1_000_000.0
                    result.success(elapsedMs)
                }
                else -> result.notImplemented()
            }
        }
    }
}
