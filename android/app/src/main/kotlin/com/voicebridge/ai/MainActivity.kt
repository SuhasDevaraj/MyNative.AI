package com.voicebridge.ai

import android.content.Context
import android.content.Intent
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val audioChannelName = "com.voicebridge.ai/audio"
    private val speechChannelName = "com.voicebridge.ai/speech"
    private val speechEventsName = "com.voicebridge.ai/speech-events"
    private var speechRecognizer: SpeechRecognizer? = null
    private var speechEvents: EventChannel.EventSink? = null
    private var detectedLanguage: String? = null
    private var recognitionRole: String = "incoming"
    private var usingSystemRecognizer = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, audioChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "getAudioDevices") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }

                try {
                    val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    val outputs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                    } else {
                        emptyArray()
                    }
                    val speakerConnected = outputs.any {
                        it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                    }
                    val bluetoothConnected = outputs.any {
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                            it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                                (it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                                    it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER))
                    }
                    val speechAvailable = SpeechRecognizer.isRecognitionAvailable(this)
                    val onDeviceSpeechAvailable = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                        SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
                    val languageDetectionAvailable =
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                            onDeviceSpeechAvailable
                    result.success(
                        mapOf(
                            "speaker" to speakerConnected,
                            "bluetooth" to bluetoothConnected,
                            "speechRecognition" to speechAvailable,
                            "languageDetection" to languageDetectionAvailable
                        )
                    )
                } catch (exception: SecurityException) {
                    result.error("AUDIO_PERMISSION", "Bluetooth status permission is missing", null)
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, speechEventsName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    speechEvents = events
                }

                override fun onCancel(arguments: Any?) {
                    speechEvents = null
                    speechRecognizer?.cancel()
                    speechRecognizer?.destroy()
                    speechRecognizer = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, speechChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startListening" -> startSpeechRecognition(
                        result,
                        call.argument<String>("language"),
                        call.argument<String>("role") ?: "incoming"
                    )
                    "stopListening" -> {
                        speechRecognizer?.stopListening()
                        result.success(null)
                    }
                    "cancelListening" -> {
                        speechRecognizer?.cancel()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startSpeechRecognition(
        result: MethodChannel.Result?,
        forcedLanguage: String?,
        role: String,
        forceSystemRecognizer: Boolean = false
    ) {
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            val message = "No Android speech recognition service is available. Enable or install one in Android settings."
            if (result != null) result.error("SPEECH_RECOGNITION_UNAVAILABLE", message, null)
            else emitSpeechEvent("error", message = message)
            return
        }

        try {
            speechRecognizer?.destroy()
            recognitionRole = role
            detectedLanguage = forcedLanguage
            val onDeviceAvailable = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                SpeechRecognizer.isOnDeviceRecognitionAvailable(this) && !forceSystemRecognizer
            usingSystemRecognizer = forceSystemRecognizer || !onDeviceAvailable
            val recognizer = if (onDeviceAvailable) {
                SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
            } else {
                SpeechRecognizer.createSpeechRecognizer(this)
            }
            speechRecognizer = recognizer
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) = emitSpeechEvent("ready")
                override fun onBeginningOfSpeech() = emitSpeechEvent("hearing")
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEndOfSpeech() = emitSpeechEvent("processing")

                override fun onError(error: Int) {
                    if (!usingSystemRecognizer && error in listOf(
                            SpeechRecognizer.ERROR_SERVER_DISCONNECTED,
                            SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED,
                            SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE
                        )) {
                        speechRecognizer?.destroy()
                        speechRecognizer = null
                        startSpeechRecognition(
                            result = null,
                            forcedLanguage = forcedLanguage,
                            role = role,
                            forceSystemRecognizer = true
                        )
                        return
                    }
                    emitSpeechEvent(
                        "error",
                        message = speechErrorMessage(error),
                        errorCode = error
                    )
                }

                override fun onResults(results: Bundle?) {
                    val text = results
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                        .orEmpty()
                    emitSpeechEvent("result", text = text, language = detectedLanguage)
                }

                override fun onPartialResults(partialResults: Bundle?) {
                    val text = partialResults
                        ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()
                        .orEmpty()
                    emitSpeechEvent("partial", text = text, language = detectedLanguage)
                }

                override fun onEvent(eventType: Int, params: Bundle?) = Unit

                override fun onLanguageDetection(results: Bundle) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                        detectedLanguage = results?.getString(SpeechRecognizer.DETECTED_LANGUAGE)
                        val confidence = results?.getInt(
                            SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL,
                            SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL_NOT_CONFIDENT
                        ) ?: SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL_NOT_CONFIDENT
                        emitSpeechEvent(
                            "language",
                            language = detectedLanguage,
                            confidence = when (confidence) {
                                SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL_HIGHLY_CONFIDENT -> 0.95
                                SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL_CONFIDENT -> 0.8
                                SpeechRecognizer.LANGUAGE_DETECTION_CONFIDENCE_LEVEL_NOT_CONFIDENT -> 0.25
                                else -> 0.5
                            }
                        )
                    }
                }
            })

            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                if (onDeviceAvailable) {
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                }
                if (forcedLanguage != null) {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, forcedLanguage)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    putExtra(RecognizerIntent.EXTRA_ENABLE_LANGUAGE_DETECTION, true)
                    putExtra(
                        RecognizerIntent.EXTRA_LANGUAGE_DETECTION_ALLOWED_LANGUAGES,
                            arrayListOf("en-IN", "hi-IN", "kn-IN", "ta-IN", "te-IN", "ur-IN", "mr-IN", "bn-IN", "gu-IN")
                    )
                    putExtra(
                        RecognizerIntent.EXTRA_ENABLE_LANGUAGE_SWITCH,
                        RecognizerIntent.LANGUAGE_SWITCH_BALANCED
                    )
                    putExtra(
                        RecognizerIntent.EXTRA_LANGUAGE_SWITCH_ALLOWED_LANGUAGES,
                            arrayListOf("en-IN", "hi-IN", "kn-IN", "ta-IN", "te-IN", "ur-IN", "mr-IN", "bn-IN", "gu-IN")
                    )
                }
            }
            recognizer.startListening(intent)
            result?.success(null)
        } catch (exception: Exception) {
            speechRecognizer?.destroy()
            speechRecognizer = null
            if (result != null) result.error("SPEECH_START_FAILED", exception.message, null)
            else emitSpeechEvent(
                "error",
                message = exception.message ?: "Speech recognition could not be restarted."
            )
        }
    }

    private fun emitSpeechEvent(
        type: String,
        text: String? = null,
        language: String? = null,
        confidence: Double? = null,
        message: String? = null,
        errorCode: Int? = null
    ) {
        val event = mutableMapOf<String, Any>("type" to type)
        event["role"] = recognitionRole
        if (text != null) event["text"] = text
        if (language != null) event["language"] = language
        if (confidence != null) event["confidence"] = confidence
        if (message != null) event["message"] = message
        if (errorCode != null) event["errorCode"] = errorCode
        runOnUiThread { speechEvents?.success(event) }
    }

    private fun speechErrorMessage(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "The microphone could not be read."
        SpeechRecognizer.ERROR_CLIENT -> "Speech recognition stopped."
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Microphone permission is required."
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "The speech service is unavailable."
        SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> "The Android speech service disconnected (error 11). Check your connection or speech-service app, then try again."
        SpeechRecognizer.ERROR_NO_MATCH,
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "No speech was recognized. Try again."
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> "The selected language is not supported by the phone's speech service. Update Speech Recognition & Synthesis or choose another input language."
        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "The selected speech language is not installed or is temporarily unavailable. Connect to Wi-Fi, update Speech Recognition & Synthesis, and download that language if offered."
        else -> "Speech recognition failed (code $error)."
    }

    override fun onDestroy() {
        speechRecognizer?.destroy()
        speechRecognizer = null
        super.onDestroy()
    }
}
