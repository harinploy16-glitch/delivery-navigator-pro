package com.example.delivery_navigator

import android.content.Intent
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {
    private val channelName = "delivery_navigator/intent"
    private var methodChannel: MethodChannel? = null
    private var pendingLink: String? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingSpeech: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialLink" -> {
                    val data = pendingLink
                    pendingLink = null
                    result.success(data)
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    if (text.isNotBlank()) {
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        startActivity(Intent.createChooser(sendIntent, "แชร์สรุปยอดจัดส่ง"))
                    }
                    result.success(true)
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }
                "speakThai" -> {
                    val text = call.argument<String>("text") ?: ""
                    if (text.isNotBlank()) {
                        speakText(text)
                    }
                    result.success(true)
                }
                "stopSpeaking" -> {
                    tts?.stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun ensureTts() {
        if (tts != null) return
        tts = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val thai = Locale("th", "TH")
                val langResult = tts?.setLanguage(thai)
                if (langResult == TextToSpeech.LANG_MISSING_DATA ||
                    langResult == TextToSpeech.LANG_NOT_SUPPORTED
                ) {
                    tts?.setLanguage(Locale.getDefault())
                }
                tts?.setSpeechRate(1.0f)
                ttsReady = true
                pendingSpeech?.let { queued ->
                    pendingSpeech = null
                    tts?.speak(queued, TextToSpeech.QUEUE_FLUSH, null, "rider_tts")
                }
            }
        }
    }

    private fun speakText(text: String) {
        if (tts == null) {
            pendingSpeech = text
            ensureTts()
        } else if (ttsReady) {
            tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "rider_tts")
        } else {
            pendingSpeech = text
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        extractIncoming(intent)?.let { pendingLink = it }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        tts = null
        ttsReady = false
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractIncoming(intent)?.let { text ->
            if (methodChannel != null) {
                methodChannel?.invokeMethod("onIncomingLink", text)
            } else {
                pendingLink = text
            }
        }
    }

    private fun extractIncoming(intent: Intent?): String? {
        if (intent == null) return null
        val extracted = when (intent.action) {
            Intent.ACTION_SEND -> {
                val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                listOfNotNull(subject, text).joinToString(" ").trim()
            }
            Intent.ACTION_VIEW -> intent.dataString?.trim()
            else -> null
        }
        return if (extracted.isNullOrBlank()) null else extracted
    }
}
