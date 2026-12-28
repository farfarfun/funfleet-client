package com.farfarfun.funfleet_client

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity(), EventChannel.StreamHandler {
    private var shares: EventChannel.EventSink? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        EventChannel(engine.dartExecutor.binaryMessenger, "funfleet/shared-text")
            .setStreamHandler(this)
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
        if (source.action != Intent.ACTION_SEND || source.type != "text/plain") return
        val text = source.getStringExtra(Intent.EXTRA_TEXT) ?: return
        source.removeExtra(Intent.EXTRA_TEXT)
        if (text.length <= 16384 && text.isNotBlank() && text.toByteArray().size <= 16384) {
            sink.success(text)
        }
    }
}
