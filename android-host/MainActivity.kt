package com.farfarfun.funfleet_client

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity(), EventChannel.StreamHandler {
    private var shares: EventChannel.EventSink? = null

    private var pending: Pair<String, Uri>? = null
    private val reader = Executors.newSingleThreadExecutor()

    override fun onDestroy() {
        reader.shutdownNow()
        super.onDestroy()
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        EventChannel(engine.dartExecutor.binaryMessenger, "funfleet/shared-text")
            .setStreamHandler(this)
        MethodChannel(engine.dartExecutor.binaryMessenger, "funfleet/shared-file")
            .setMethodCallHandler { call, result ->
                val item = pending
                if (call.method != "read" || item == null || call.arguments != item.first) {
                    result.error("expired", "Share expired", null)
                    return@setMethodCallHandler
                }
                pending = null
                reader.execute {
                    val data = runCatching {
                        contentResolver.openInputStream(item.second)?.use { stream ->
                            val buffer = ByteArray(1048577)
                            var size = 0
                            while (size < buffer.size) {
                                val n = stream.read(buffer, size, buffer.size - size)
                                if (n < 0) break
                                require(n > 0)
                                size += n
                            }
                            require(size in 1..1048576)
                            buffer.copyOf(size)
                        }
                    }.getOrNull()
                    runOnUiThread {
                        if (!isDestroyed) result.success(data)
                    }
                }
            }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        shares = events
        receive(intent)
    }

    override fun onCancel(arguments: Any?) {
        shares = null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    private fun receive(source: Intent) {
        val sink = shares ?: return
        if (source.action != Intent.ACTION_SEND) return
        pending = null
        val ext = when (source.type) {
            "image/png" -> "png"
            "image/jpeg" -> "jpg"
            "text/plain" -> "txt"
            else -> return
        }
        if (source.hasExtra(Intent.EXTRA_STREAM)) {
            @Suppress("DEPRECATION")
            val uri = runCatching { source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) }.getOrNull()
            source.removeExtra(Intent.EXTRA_STREAM)
            val read = Intent.FLAG_GRANT_READ_URI_PERMISSION
            if (uri == null || uri.scheme != "content" || uri.authority.isNullOrBlank() ||
                (source.flags and read) == 0 ||
                checkUriPermission(uri, Process.myPid(), Process.myUid(), read) != PackageManager.PERMISSION_GRANTED
            ) return
            val id = UUID.randomUUID().toString()
            pending = id to uri
            sink.success(mapOf("id" to id, "ext" to ext))
            return
        }
        if (ext != "txt") return
        val text = source.getStringExtra(Intent.EXTRA_TEXT) ?: return
        source.removeExtra(Intent.EXTRA_TEXT)
        if (text.length <= 16384 && text.isNotBlank() && text.toByteArray().size <= 16384) {
            sink.success(text)
        }
    }
}
