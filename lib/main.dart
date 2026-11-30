import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/speech_recognition_service.dart';
import 'services/voice_translation_service.dart';

void main() => runApp(const VoiceBridgeApp());

const _green = Color(0xFF167C63);
const _ink = Color(0xFF17221F);
const _muted = Color(0xFF73807A);
const _paper = Color(0xFFF7F8F5);
const _languages = <String>[
  'Kannada',
  'Hindi',
  'Marathi',
  'Bengali',
  'Gujarati',
  'Telugu',
  'Urdu',
  'Tamil',
  'English',
];
const _audioChannel = MethodChannel('com.voicebridge.ai/audio');

class VoiceBridgeApp extends StatefulWidget {
  const VoiceBridgeApp({super.key});

  @override
  State<VoiceBridgeApp> createState() => _VoiceBridgeAppState();
}

class _VoiceBridgeAppState extends State<VoiceBridgeApp> {
  final _preferences = SharedPreferencesAsync();
  final _speechRecognition = SpeechRecognitionService();
  final _translation = VoiceTranslationService();
  final _tts = FlutterTts();
  StreamSubscription<Map<String, dynamic>>? _speechSubscription;
  _Page _page = _Page.welcome;
  String _preferredLanguage = 'Kannada';
  String _incomingLanguageMode = 'Automatic';
  bool _ready = false;
  bool _historyEnabled = true;
  bool _automaticListening = true;
  String _audioOutput = 'Bluetooth earphones';
  String _voice = 'Default';
  double _speechRate = 1;
  double _captionScale = 1;
  DeviceStatus _devices = const DeviceStatus();
  bool _checkingDevices = false;
  bool _conversationActive = false;
  bool _speechListening = false;
  bool _processingSpeech = false;
  bool _paused = false;
  bool _awaitingUserReply = false;
  String? _turnDetectedLanguageCode;
  double? _turnDetectedLanguageConfidence;
  String _speechStatus = 'Standby';
  String _processingMessage = '';
  String _incomingText = '';
  String _incomingTranslation = '';
  String _replyText = '';
  String _replyTranslation = '';
  String? _conversationLanguageCode;
  double? _languageConfidence;
  String? _lastError;
  List<ConversationRecord> _history = [];
  final List<_ConversationTurn> _turnLog = [];
  Timer? _newConversationTimer;

  @override
  void initState() {
    super.initState();
    _speechSubscription = _speechRecognition.events.listen(
      _onSpeechEvent,
      onError: (Object error) => _showSpeechError(error.toString()),
    );
    _tts.awaitSpeakCompletion(true);
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final completed = await _preferences.getBool('setupComplete') ?? false;
    final language =
        await _preferences.getString('preferredLanguage') ?? 'Kannada';
    final history = await _preferences.getBool('historyEnabled') ?? true;
    final automatic = await _preferences.getBool('automaticListening') ?? true;
    final output =
        await _preferences.getString('audioOutput') ?? 'Bluetooth earphones';
    final voice = await _preferences.getString('voice') ?? 'Default';
    final rate = await _preferences.getDouble('speechRate') ?? 1;
    final captionScale = await _preferences.getDouble('captionScale') ?? 1;
    final storedHistory =
        await _preferences.getStringList('conversationHistory') ?? const [];
    final historyRecords = <ConversationRecord>[];
    for (final item in storedHistory) {
      try {
        historyRecords.add(
          ConversationRecord.fromJson(
            Map<String, dynamic>.from(jsonDecode(item) as Map),
          ),
        );
      } catch (_) {
        // Ignore malformed local history entries.
      }
    }
    if (!mounted) return;
    setState(() {
      _ready = true;
      _preferredLanguage = _languages.contains(language) ? language : 'Kannada';
      _historyEnabled = history;
      _automaticListening = automatic;
      _audioOutput = output;
      _voice = voice;
      _speechRate = rate;
      _captionScale = captionScale;
      _history = historyRecords;
      _page = completed ? _Page.conversation : _Page.welcome;
    });
  }

  Future<void> _saveLanguage(String value) async {
    setState(() => _preferredLanguage = value);
    await _preferences.setString('preferredLanguage', value);
  }

  Future<void> _setIncomingLanguageMode(String value) async {
    setState(() => _incomingLanguageMode = value);
    if (_conversationActive &&
        !_paused &&
        !_awaitingUserReply &&
        !_processingSpeech) {
      await _speechRecognition.cancel();
      await _startSpeechCapture();
    }
  }

  Future<void> _saveSetup() async {
    await _preferences.setBool('setupComplete', true);
    if (mounted) setState(() => _page = _Page.conversation);
  }

  Future<void> _checkDevices({bool requestPermissions = false}) async {
    setState(() => _checkingDevices = true);
    var microphone = await Permission.microphone.status;
    var bluetoothPermission = await Permission.bluetoothConnect.status;
    if (requestPermissions) {
      microphone = await Permission.microphone.request();
      if (bluetoothPermission.isDenied || bluetoothPermission.isRestricted) {
        bluetoothPermission = await Permission.bluetoothConnect.request();
      }
    }
    List<ConnectivityResult> networks = const [ConnectivityResult.none];
    try {
      networks = await Connectivity().checkConnectivity();
    } catch (_) {
      networks = const [ConnectivityResult.none];
    }
    var outputs = <String, bool>{};
    try {
      outputs = await _audioChannel
              .invokeMapMethod<String, bool>('getAudioDevices') ??
          {};
    } on PlatformException {
      outputs = {};
    } on MissingPluginException {
      outputs = {};
    }
    if (!mounted) return;
    setState(() {
      _devices = DeviceStatus(
        microphone: microphone.isGranted,
        bluetooth:
            bluetoothPermission.isGranted && (outputs['bluetooth'] ?? false),
        bluetoothPermission: bluetoothPermission.isGranted,
        speaker: outputs['speaker'] ?? true,
        network: networks.any((item) => item != ConnectivityResult.none),
        speechRecognition: outputs['speechRecognition'] ?? false,
        languageDetection: outputs['languageDetection'] ?? false,
      );
      _checkingDevices = false;
    });
  }

  Future<void> _setHistory(bool value) async {
    setState(() => _historyEnabled = value);
    await _preferences.setBool('historyEnabled', value);
    if (!value) {
      setState(() => _history = []);
      await _preferences.remove('conversationHistory');
    }
  }

  Future<void> _setAutomatic(bool value) async {
    setState(() => _automaticListening = value);
    await _preferences.setBool('automaticListening', value);
  }

  Future<void> _setOutput(String value) async {
    setState(() => _audioOutput = value);
    await _preferences.setString('audioOutput', value);
  }

  Future<void> _setVoice(String value) async {
    setState(() => _voice = value);
    await _preferences.setString('voice', value);
  }

  Future<void> _setSpeechRate(double value) async {
    setState(() => _speechRate = value);
    await _preferences.setDouble('speechRate', value);
  }

  Future<void> _setCaptionScale(double value) async {
    setState(() => _captionScale = value);
    await _preferences.setDouble('captionScale', value);
  }

  void _openSetup() => setState(() => _page = _Page.language);

  Future<void> _startConversation() async {
    var permission = await Permission.microphone.status;
    if (!permission.isGranted)
      permission = await Permission.microphone.request();
    if (!permission.isGranted) {
      _showSpeechError('Allow microphone access to start a conversation.');
      return;
    }
    if (!_devices.speechRecognition) {
      _showSpeechError(
        'This phone does not have an on-device speech recognition service. Try another speech service or device.',
      );
      return;
    }
    _newConversationTimer?.cancel();
    setState(() {
      if (!_conversationActive) {
        _incomingText = '';
        _incomingTranslation = '';
        _replyText = '';
        _replyTranslation = '';
        _conversationLanguageCode = null;
        _awaitingUserReply = false;
        _turnLog.clear();
      }
      _conversationActive = true;
      _paused = false;
      _lastError = null;
      _processingMessage = '';
      _speechStatus = 'Starting microphone';
      _turnDetectedLanguageCode = null;
    });
    try {
      await _startSpeechCapture();
    } on PlatformException catch (error) {
      setState(() {
        _conversationActive = false;
        _speechStatus = 'Unavailable';
      });
      _showSpeechError(error.message ?? 'On-device speech recognition failed.');
    } on MissingPluginException {
      setState(() {
        _conversationActive = false;
        _speechStatus = 'Unavailable';
      });
      _showSpeechError('Android speech recognition is not available here.');
    }
  }

  Future<void> _pauseConversation() async {
    if (!_conversationActive || _paused) return;
    setState(() {
      _paused = true;
      _speechListening = false;
      _speechStatus = 'Paused';
    });
    await _speechRecognition.stop();
    await _tts.stop();
  }

  Future<void> _resumeConversation() async {
    if (!_conversationActive || !_paused) return;
    setState(() {
      _paused = false;
      _speechStatus = 'Listening';
    });
    await _startSpeechCapture();
  }

  Future<void> _endConversation() async {
    _newConversationTimer?.cancel();
    await _speechRecognition.cancel();
    await _tts.stop();
    if (_historyEnabled && _turnLog.isNotEmpty) {
      final record = ConversationRecord(
        detectedLanguage: _conversationLanguageCode == null
            ? 'Unknown'
            : _languageName(_conversationLanguageCode!),
        incoming: _turnLog
            .map((turn) => turn.incoming)
            .where((text) => text.isNotEmpty)
            .join('\n'),
        translation: _turnLog
            .map((turn) => turn.translation)
            .where((text) => text.isNotEmpty)
            .join('\n'),
        reply: _turnLog
            .map((turn) => turn.reply)
            .where((text) => text.isNotEmpty)
            .join('\n'),
        replyTranslation: _turnLog
            .map((turn) => turn.replyTranslation)
            .where((text) => text.isNotEmpty)
            .join('\n'),
        createdAt: DateTime.now(),
      );
      final updated = [record, ..._history].take(100).toList();
      setState(() => _history = updated);
      await _preferences.setStringList(
        'conversationHistory',
        updated.map((entry) => jsonEncode(entry.toJson())).toList(),
      );
    }
    setState(() {
      _conversationActive = false;
      _speechListening = false;
      _processingSpeech = false;
      _paused = false;
      _speechStatus = 'Standby';
      _processingMessage = '';
      _conversationLanguageCode = null;
      _awaitingUserReply = false;
    });
  }

  void _onSpeechEvent(Map<String, dynamic> event) {
    final type = event['type'] as String?;
    final detected = event['language'] as String?;
    final text = event['text'] as String? ?? '';
    if (detected != null && detected.isNotEmpty) {
      final code = detected.split('-').first.toLowerCase();
      _turnDetectedLanguageCode = code;
      _turnDetectedLanguageConfidence =
          (event['confidence'] as num?)?.toDouble();
      if (event['role'] != 'reply') {
        setState(() {
          _languageConfidence = (event['confidence'] as num?)?.toDouble();
        });
      }
    }
    switch (type) {
      case 'ready':
        setState(() {
          _speechListening = true;
          _speechStatus = 'Listening';
          _processingMessage = '';
        });
        break;
      case 'hearing':
        _newConversationTimer?.cancel();
        setState(() {
          _speechListening = true;
          _speechStatus = 'Hearing speech';
        });
        break;
      case 'processing':
        setState(() {
          _speechListening = false;
          _speechStatus = 'Recognizing speech';
        });
        break;
      case 'partial':
        if (text.isNotEmpty) {
          setState(() {
            if (event['role'] == 'reply') {
              _replyText = text;
            } else {
              _incomingText = text;
            }
          });
        }
        break;
      case 'language':
        break;
      case 'result':
        setState(() {
          _speechListening = false;
          _speechStatus = 'Processing translation';
        });
        if (text.trim().isEmpty) {
          _recoverFromEmptySpeech();
        } else {
          final resultLanguage = event['language'] as String?;
          unawaited(_processSpeech(
            text,
            resultLanguage?.split('-').first.toLowerCase() ??
                _turnDetectedLanguageCode,
            replyTurn: event['role'] == 'reply',
          ));
        }
        break;
      case 'error':
        final message =
            event['message'] as String? ?? 'Speech recognition failed.';
        final code = event['errorCode'] as int?;
        setState(() {
          _speechListening = false;
          _speechStatus = 'Ready to retry';
        });
        if (code == 6 || code == 7) {
          _recoverFromEmptySpeech();
        } else {
          _showSpeechError(message);
          if (!_conversationActive) setState(() => _speechStatus = 'Standby');
        }
        break;
      default:
        break;
    }
  }

  Future<void> _processSpeech(
    String text,
    String? detectedCode, {
    required bool replyTurn,
  }) async {
    if (!mounted || !_conversationActive || _paused) return;
    setState(() {
      _processingSpeech = true;
      _processingMessage = 'Identifying language';
      _lastError = null;
    });
    final preferredCode = _languageCode(_preferredLanguage);
    var source = replyTurn ? preferredCode : detectedCode;
    if (!replyTurn && _incomingLanguageMode == 'Automatic') {
      final scriptCode = _translation.languageFromScript(text);
      final audioConfidence = _turnDetectedLanguageConfidence;
      if (scriptCode != null &&
          scriptCode != 'en' &&
          scriptCode != source &&
          (source == null ||
              source == 'und' ||
              source == preferredCode ||
              source == 'en' ||
              audioConfidence == null ||
              audioConfidence < 0.6)) {
        final identified = await _translation.identify(text);
        source = identified != null && identified.confidence >= 0.5
            ? identified.code
            : scriptCode;
      }
    }
    if (source == null || source == 'und') {
      final identified = await _translation.identify(text);
      if (identified == null || identified.confidence < 0.45) {
        _finishProcessingWithError(
          'I could not identify that language confidently. Please repeat the sentence.',
        );
        return;
      }
      source = identified.code;
      setState(() => _languageConfidence = identified.confidence);
    }

    final isUserReply = replyTurn;
    String target;
    if (isUserReply) {
      final conversationLanguage = _conversationLanguageCode;
      if (conversationLanguage == null) {
        _finishProcessingWithError(
          'Let the other person speak first so MyNative.AI can detect their language.',
        );
        return;
      }
      target = conversationLanguage;
      setState(() {
        _replyText = text;
        _processingMessage = 'Translating your reply';
      });
    } else {
      target = preferredCode;
      _newConversationTimer?.cancel();
      setState(() {
        _conversationLanguageCode = source;
        _incomingText = text;
        _processingMessage = 'Preparing translation models';
      });
    }

    try {
      final translated = await _translation.translate(
        text: text,
        sourceCode: source,
        targetCode: target,
      );
      if (!mounted) return;
      setState(() {
        if (isUserReply) {
          _replyTranslation = translated;
        } else {
          _incomingTranslation = translated;
        }
        _turnLog.add(_ConversationTurn(
          incoming: isUserReply ? '' : text,
          translation: isUserReply ? '' : translated,
          reply: isUserReply ? text : '',
          replyTranslation: isUserReply ? translated : '',
        ));
        _processingMessage = 'Playing translation';
      });
      await _speakTranslation(translated, target);
      if (!mounted || !_conversationActive || _paused) return;
      setState(() {
        _processingSpeech = false;
        _processingMessage = '';
        _awaitingUserReply = !isUserReply;
        _speechStatus = isUserReply
            ? 'Waiting for the other person'
            : 'Your turn · speak $_preferredLanguage';
      });
      if (_automaticListening) await _startListeningAgain();
    } catch (error) {
      _finishProcessingWithError(_friendlyTranslationError(error));
    }
  }

  Future<void> _speakTranslation(String text, String languageCode) async {
    final locale = switch (languageCode) {
      'bn' => 'bn-IN',
      'en' => 'en-IN',
      'gu' => 'gu-IN',
      'hi' => 'hi-IN',
      'kn' => 'kn-IN',
      'mr' => 'mr-IN',
      'ml' => 'ml-IN',
      'ta' => 'ta-IN',
      'te' => 'te-IN',
      'ur' => 'ur-IN',
      _ => languageCode,
    };
    await _tts.setLanguage(locale);
    await _tts.setSpeechRate(_speechRate);
    await _tts.speak(text);
  }

  Future<void> _startListeningAgain() async {
    if (!_conversationActive || _paused) return;
    try {
      _turnDetectedLanguageCode = null;
      _turnDetectedLanguageConfidence = null;
      await _startSpeechCapture();
    } on PlatformException catch (error) {
      _finishProcessingWithError(
          error.message ?? 'Speech recognition stopped.');
    }
  }

  Future<void> _startSpeechCapture() {
    final isReply = _awaitingUserReply;
    final forcedCode = isReply
        ? _languageCode(_preferredLanguage)
        : _incomingLanguageMode == 'Automatic'
            ? null
            : _languageCode(_incomingLanguageMode);
    _turnDetectedLanguageCode = null;
    _turnDetectedLanguageConfidence = null;
    return _speechRecognition.start(
      language: forcedCode == null ? null : _speechLocaleForCode(forcedCode),
      role: isReply ? 'reply' : 'incoming',
    );
  }

  void _recoverFromEmptySpeech() {
    if (!_conversationActive || _paused || !_automaticListening) return;
    if (_conversationLanguageCode != null) {
      _newConversationTimer?.cancel();
      _newConversationTimer = Timer(const Duration(seconds: 45), () async {
        if (!mounted || !_conversationActive || _paused) return;
        setState(() {
          _conversationLanguageCode = null;
          _awaitingUserReply = false;
          _speechStatus = 'Ready for a new conversation';
        });
        await _speechRecognition.cancel();
        await _startSpeechCapture();
      });
    }
    Future<void>.delayed(
        const Duration(milliseconds: 600), _startListeningAgain);
  }

  void _finishProcessingWithError(String message) {
    if (!mounted) return;
    setState(() {
      _processingSpeech = false;
      _speechListening = false;
      _speechStatus = 'Needs attention';
      _processingMessage = '';
      _lastError = message;
    });
    if (_automaticListening && _conversationActive && !_paused) {
      _recoverFromEmptySpeech();
    }
  }

  String _friendlyTranslationError(Object error) {
    if (error is UnsupportedError)
      return error.toString().replaceFirst('Unsupported operation: ', '');
    return 'Translation could not be completed. Check your connection and installed language models.';
  }

  void _showSpeechError(String message) {
    if (!mounted) return;
    setState(() => _lastError = message);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _languageCode(String language) => switch (language) {
        'Bengali' => 'bn',
        'English' => 'en',
        'Gujarati' => 'gu',
        'Hindi' => 'hi',
        'Kannada' => 'kn',
        'Malayalam' => 'ml',
        'Marathi' => 'mr',
        'Tamil' => 'ta',
        'Telugu' => 'te',
        'Urdu' => 'ur',
        _ => 'kn',
      };

  String _languageName(String code) => switch (code) {
        'bn' => 'Bengali',
        'en' => 'English',
        'gu' => 'Gujarati',
        'hi' => 'Hindi',
        'kn' => 'Kannada',
        'ml' => 'Malayalam',
        'mr' => 'Marathi',
        'ta' => 'Tamil',
        'te' => 'Telugu',
        'ur' => 'Urdu',
        _ => code.toUpperCase(),
      };

  String _speechLocaleForCode(String code) => switch (code) {
        'bn' => 'bn-IN',
        'en' => 'en-IN',
        'gu' => 'gu-IN',
        'hi' => 'hi-IN',
        'kn' => 'kn-IN',
        'ml' => 'ml-IN',
        'mr' => 'mr-IN',
        'ta' => 'ta-IN',
        'te' => 'te-IN',
        'ur' => 'ur-IN',
        _ => 'kn-IN',
      };

  Future<void> _replay(String text, String code) async {
    if (text.trim().isEmpty) return;
    try {
      await _speakTranslation(text, code);
    } catch (error) {
      _showSpeechError('Could not replay audio: $error');
    }
  }

  Future<void> _clearHistory() async {
    setState(() => _history = []);
    await _preferences.remove('conversationHistory');
  }

  @override
  void dispose() {
    _newConversationTimer?.cancel();
    _speechSubscription?.cancel();
    unawaited(_speechRecognition.cancel());
    unawaited(_tts.stop());
    unawaited(_translation.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MyNative.AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: _paper,
        colorScheme: ColorScheme.fromSeed(seedColor: _green),
        appBarTheme:
            const AppBarTheme(backgroundColor: _paper, foregroundColor: _ink),
        fontFamily: 'Roboto',
      ),
      home: !_ready
          ? const Scaffold(
              body: Center(child: CircularProgressIndicator(color: _green)))
          : _buildPage(),
    );
  }

  Widget _buildPage() {
    switch (_page) {
      case _Page.welcome:
        return WelcomeScreen(onContinue: _openSetup, onAbout: _showAbout);
      case _Page.language:
        return LanguageScreen(
          selected: _preferredLanguage,
          onSelected: _saveLanguage,
          onBack: () => setState(() => _page = _Page.welcome),
          onContinue: () {
            setState(() => _page = _Page.audioSetup);
            _checkDevices();
          },
        );
      case _Page.audioSetup:
        return AudioSetupScreen(
          language: _preferredLanguage,
          devices: _devices,
          checking: _checkingDevices,
          onBack: () => setState(() => _page = _Page.language),
          onCheck: () => _checkDevices(requestPermissions: true),
          onContinue: _saveSetup,
        );
      case _Page.conversation:
        return ConversationScreen(
          language: _preferredLanguage,
          incomingLanguageMode: _incomingLanguageMode,
          audioOutput: _audioOutput,
          devices: _devices,
          captionScale: _captionScale,
          active: _conversationActive,
          awaitingUserReply: _awaitingUserReply,
          paused: _paused,
          listening: _speechListening,
          processing: _processingSpeech,
          status: _speechStatus,
          processingMessage: _processingMessage,
          incomingText: _incomingText,
          incomingTranslation: _incomingTranslation,
          replyText: _replyText,
          replyTranslation: _replyTranslation,
          detectedLanguage: _conversationLanguageCode == null
              ? null
              : _languageName(_conversationLanguageCode!),
          confidence: _languageConfidence,
          error: _lastError,
          onCheckDevices: _checkDevices,
          onStart: _startConversation,
          onPause: _pauseConversation,
          onResume: _resumeConversation,
          onEnd: _endConversation,
          onReplayIncoming: () => _replay(
            _incomingTranslation,
            _languageCode(_preferredLanguage),
          ),
          onReplayReply: () => _replay(
            _replyTranslation,
            _conversationLanguageCode ?? 'en',
          ),
          onHistory: () => setState(() => _page = _Page.history),
          onSettings: () => setState(() => _page = _Page.settings),
          onChangeLanguage: _openSetup,
          onIncomingLanguageModeChanged: _setIncomingLanguageMode,
        );
      case _Page.history:
        return HistoryScreen(
          enabled: _historyEnabled,
          records: _history,
          onBack: () => setState(() => _page = _Page.conversation),
          onSettings: () => setState(() => _page = _Page.settings),
          onClear: _clearHistory,
        );
      case _Page.settings:
        return SettingsScreen(
          language: _preferredLanguage,
          audioOutput: _audioOutput,
          voice: _voice,
          speechRate: _speechRate,
          captionScale: _captionScale,
          historyEnabled: _historyEnabled,
          automaticListening: _automaticListening,
          onLanguage: _saveLanguage,
          onAudioOutput: _setOutput,
          onVoice: _setVoice,
          onSpeechRate: _setSpeechRate,
          onCaptionScale: _setCaptionScale,
          onHistory: _setHistory,
          onAutomatic: _setAutomatic,
          onBack: () => setState(() => _page = _Page.conversation),
        );
    }
  }

  void _showAbout() => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('About MyNative.AI'),
          content: const Text(
            'A two-way multilingual conversation assistant for public services. '
            'MyNative.AI uses your Android speech service and on-device translation models '
            'to turn short speech segments into two-way spoken translations. '
            'Automatic language switching and audio routing depend on your phone and speech service.',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'))
          ],
        ),
      );
}

enum _Page { welcome, language, audioSetup, conversation, history, settings }

class ConversationRecord {
  const ConversationRecord({
    required this.detectedLanguage,
    required this.incoming,
    required this.translation,
    required this.reply,
    required this.replyTranslation,
    required this.createdAt,
  });

  final String detectedLanguage;
  final String incoming;
  final String translation;
  final String reply;
  final String replyTranslation;
  final DateTime createdAt;

  Map<String, Object?> toJson() => {
        'detectedLanguage': detectedLanguage,
        'incoming': incoming,
        'translation': translation,
        'reply': reply,
        'replyTranslation': replyTranslation,
        'createdAt': createdAt.toIso8601String(),
      };

  factory ConversationRecord.fromJson(Map<String, dynamic> json) =>
      ConversationRecord(
        detectedLanguage: json['detectedLanguage'] as String? ?? 'Unknown',
        incoming: json['incoming'] as String? ?? '',
        translation: json['translation'] as String? ?? '',
        reply: json['reply'] as String? ?? '',
        replyTranslation: json['replyTranslation'] as String? ?? '',
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

class _ConversationTurn {
  const _ConversationTurn({
    required this.incoming,
    required this.translation,
    required this.reply,
    required this.replyTranslation,
  });

  final String incoming;
  final String translation;
  final String reply;
  final String replyTranslation;
}

class DeviceStatus {
  const DeviceStatus({
    this.microphone = false,
    this.bluetooth = false,
    this.bluetoothPermission = false,
    this.speaker = true,
    this.network = false,
    this.speechRecognition = false,
    this.languageDetection = false,
  });
  final bool microphone;
  final bool bluetooth;
  final bool bluetoothPermission;
  final bool speaker;
  final bool network;
  final bool speechRecognition;
  final bool languageDetection;
}

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen(
      {required this.onContinue, required this.onAbout, super.key});
  final VoidCallback onContinue;
  final VoidCallback onAbout;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _BrandLockup(),
                  const SizedBox(height: 34),
                  Container(
                    height: 205,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE5F2EC),
                      borderRadius: BorderRadius.circular(30),
                    ),
                    child: const Stack(
                      alignment: Alignment.center,
                      children: [
                        Icon(Icons.language_rounded,
                            size: 144, color: Color(0xFFCAE3D8)),
                        CircleAvatar(
                          radius: 53,
                          backgroundColor: _green,
                          child: Icon(Icons.record_voice_over_rounded,
                              size: 49, color: Colors.white),
                        ),
                        Positioned(
                            right: 38,
                            top: 32,
                            child: _LanguageBubble(text: 'ನಮಸ್ಕಾರ')),
                        Positioned(
                            left: 28,
                            bottom: 30,
                            child: _LanguageBubble(text: 'नमस्ते')),
                      ],
                    ),
                  ),
                  const SizedBox(height: 31),
                  const Text(
                    'Speak naturally.\nUnderstand everyone.',
                    style: TextStyle(
                        fontSize: 32,
                        height: 1.14,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.8,
                        color: _ink),
                  ),
                  const SizedBox(height: 13),
                  const Text(
                    'Two-way voice translation for conversations in public services.',
                    style: TextStyle(fontSize: 15, height: 1.5, color: _muted),
                  ),
                  const SizedBox(height: 29),
                  SizedBox(
                    width: double.infinity,
                    height: 57,
                    child: FilledButton(
                        onPressed: onContinue,
                        child: const Text('Get started',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 16))),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                      width: double.infinity,
                      child: TextButton(
                          onPressed: onAbout,
                          child: const Text('About MyNative.AI'))),
                ],
              ),
            ),
          ),
        ),
      );
}

class _LanguageBubble extends StatelessWidget {
  const _LanguageBubble({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(13),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 12,
                  offset: Offset(0, 4))
            ]),
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(text,
                style:
                    const TextStyle(fontWeight: FontWeight.w700, color: _ink))),
      );
}

class LanguageScreen extends StatelessWidget {
  const LanguageScreen(
      {required this.selected,
      required this.onSelected,
      required this.onBack,
      required this.onContinue,
      super.key});
  final String selected;
  final ValueChanged<String> onSelected;
  final VoidCallback onBack;
  final VoidCallback onContinue;

  static const _languageDetails = <String, (String, String)>{
    'Kannada': ('ಕನ್ನಡ', 'ಕನ್ನಡ'),
    'Hindi': ('हिन्दी', 'हिन्दी'),
    'Tamil': ('தமிழ்', 'தமிழ்'),
    'Telugu': ('తెలుగు', 'తెలుగు'),
    'Malayalam': ('മലയാളം', 'മലയാളം'),
    'English': ('English', 'English'),
    'Marathi': ('मराठी', 'मराठी'),
    'Bengali': ('বাংলা', 'বাংলা'),
    'Gujarati': ('ગુજરાતી', 'ગુજરાતી'),
    'Urdu': ('اردو', 'اردو'),
  };

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            leading: IconButton(
                onPressed: onBack, icon: const Icon(Icons.arrow_back_rounded)),
            title: const Text('Your language',
                style: TextStyle(fontWeight: FontWeight.w700))),
        body: SafeArea(
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 12, 22, 18),
              child: Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('What is your preferred language?',
                            style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                color: _ink)),
                        SizedBox(height: 8),
                        Text(
                            'MyNative.AI will translate incoming speech into this language.',
                            style: TextStyle(height: 1.4, color: _muted)),
                      ])),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                itemCount: _languages.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final language = _languages[index];
                  final details = _languageDetails[language]!;
                  final isSelected = language == selected;
                  return Material(
                    color: isSelected ? const Color(0xFFE5F2EC) : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => onSelected(language),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 13),
                        decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                                color: isSelected
                                    ? _green
                                    : const Color(0xFFE6EAE6))),
                        child: Row(children: [
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(language,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: _ink)),
                                const SizedBox(height: 2),
                                Text(details.$1,
                                    textDirection: language == 'Urdu'
                                        ? TextDirection.rtl
                                        : TextDirection.ltr,
                                    style: const TextStyle(
                                        fontSize: 13, color: _muted)),
                              ])),
                          if (isSelected)
                            const Icon(Icons.check_circle_rounded,
                                color: _green)
                          else
                            const Icon(Icons.circle_outlined,
                                color: Color(0xFFB5BDB7)),
                        ]),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child:
                    _PrimaryButton(label: 'Continue', onPressed: onContinue)),
          ]),
        ),
      );
}

class AudioSetupScreen extends StatelessWidget {
  const AudioSetupScreen(
      {required this.language,
      required this.devices,
      required this.checking,
      required this.onBack,
      required this.onCheck,
      required this.onContinue,
      super.key});
  final String language;
  final DeviceStatus devices;
  final bool checking;
  final VoidCallback onBack;
  final VoidCallback onCheck;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            leading: IconButton(
                onPressed: onBack, icon: const Icon(Icons.arrow_back_rounded)),
            title: const Text('Audio setup',
                style: TextStyle(fontWeight: FontWeight.w700))),
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
                  children: [
                    const Text('Get ready to talk',
                        style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: _ink)),
                    const SizedBox(height: 8),
                    const Text(
                        'We use your phone microphone to hear nearby speakers, and your chosen output to play translations.',
                        style: TextStyle(height: 1.45, color: _muted)),
                    const SizedBox(height: 22),
                    _StatusCard(
                        title: 'Preferred language',
                        detail: language,
                        icon: Icons.translate_rounded,
                        state: _StatusState.ready),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Microphone permission',
                        detail: devices.microphone
                            ? 'Permission granted'
                            : 'Allow microphone access to continue',
                        icon: Icons.mic_none_rounded,
                        state: devices.microphone
                            ? _StatusState.ready
                            : _StatusState.action),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Speech recognition',
                        detail: devices.speechRecognition
                            ? 'Available through an Android speech service'
                            : 'No Android speech service is enabled',
                        icon: Icons.graphic_eq_rounded,
                        state: devices.speechRecognition
                            ? _StatusState.ready
                            : _StatusState.action),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Automatic language detection',
                        detail: devices.languageDetection
                            ? 'Android 14+ detected; service support can vary'
                            : 'Automatic detection depends on Android 14+ and a compatible speech service',
                        icon: Icons.language_rounded,
                        state: devices.languageDetection
                            ? _StatusState.ready
                            : _StatusState.optional),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Bluetooth earphones',
                        detail: devices.bluetooth
                            ? 'Bluetooth audio output connected'
                            : 'Optional · connect in Android Bluetooth settings',
                        icon: Icons.bluetooth_rounded,
                        state: devices.bluetooth
                            ? _StatusState.ready
                            : _StatusState.optional),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Phone speaker',
                        detail: devices.speaker
                            ? 'Available for translated replies'
                            : 'Speaker status unavailable',
                        icon: Icons.volume_up_rounded,
                        state: devices.speaker
                            ? _StatusState.ready
                            : _StatusState.optional),
                    const SizedBox(height: 10),
                    _StatusCard(
                        title: 'Network',
                        detail: devices.network
                            ? 'Network connection found · internet not verified'
                            : 'No network connection found',
                        icon: Icons.wifi_rounded,
                        state: devices.network
                            ? _StatusState.ready
                            : _StatusState.action),
                    const SizedBox(height: 17),
                    Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                          color: const Color(0xFFFFF5E3),
                          borderRadius: BorderRadius.circular(16)),
                      child: const Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded,
                                color: Color(0xFF98702E), size: 20),
                            SizedBox(width: 10),
                            Expanded(
                                child: Text(
                                    'The first translation may download language models. Speech language detection depends on your Android speech service; mixed-language accuracy must be checked on your phone.',
                                    style: TextStyle(
                                        fontSize: 13,
                                        height: 1.4,
                                        color: Color(0xFF725B35)))),
                          ]),
                    ),
                  ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(children: [
                SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                        onPressed: checking ? null : onCheck,
                        icon: checking
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh_rounded),
                        label: Text(checking
                            ? 'Checking devices…'
                            : 'Check permissions and devices'))),
                const SizedBox(height: 8),
                _PrimaryButton(label: 'Continue', onPressed: onContinue),
              ]),
            ),
          ]),
        ),
      );
}

enum _StatusState { ready, action, optional }

class _StatusCard extends StatelessWidget {
  const _StatusCard(
      {required this.title,
      required this.detail,
      required this.icon,
      required this.state});
  final String title;
  final String detail;
  final IconData icon;
  final _StatusState state;
  @override
  Widget build(BuildContext context) {
    final color = switch (state) {
      _StatusState.ready => _green,
      _StatusState.action => const Color(0xFFB57A20),
      _StatusState.optional => const Color(0xFF7D8A83)
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE9ECE8))),
      child: Row(children: [
        Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
                color: color.withValues(alpha: .1),
                borderRadius: BorderRadius.circular(13)),
            child: Icon(icon, size: 21, color: color)),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: const TextStyle(fontWeight: FontWeight.w700, color: _ink)),
          const SizedBox(height: 3),
          Text(detail, style: const TextStyle(fontSize: 12, color: _muted))
        ])),
        Icon(
            state == _StatusState.ready
                ? Icons.check_circle_rounded
                : state == _StatusState.action
                    ? Icons.error_outline_rounded
                    : Icons.more_horiz_rounded,
            color: color,
            size: 20),
      ]),
    );
  }
}

class ConversationScreen extends StatelessWidget {
  const ConversationScreen(
      {required this.language,
      required this.incomingLanguageMode,
      required this.audioOutput,
      required this.devices,
      required this.captionScale,
      required this.active,
      required this.paused,
      required this.listening,
      required this.processing,
      required this.status,
      required this.processingMessage,
      required this.incomingText,
      required this.incomingTranslation,
      required this.replyText,
      required this.replyTranslation,
      required this.detectedLanguage,
      required this.confidence,
      required this.error,
      required this.onCheckDevices,
      required this.onStart,
      required this.onPause,
      required this.onResume,
      required this.onEnd,
      required this.onReplayIncoming,
      required this.onReplayReply,
      required this.onHistory,
      required this.onSettings,
      required this.onChangeLanguage,
      required this.onIncomingLanguageModeChanged,
      required this.awaitingUserReply,
      super.key});
  final String language;
  final String incomingLanguageMode;
  final String audioOutput;
  final DeviceStatus devices;
  final double captionScale;
  final bool active;
  final bool paused;
  final bool listening;
  final bool processing;
  final String status;
  final String processingMessage;
  final String incomingText;
  final String incomingTranslation;
  final String replyText;
  final String replyTranslation;
  final String? detectedLanguage;
  final double? confidence;
  final String? error;
  final Future<void> Function({bool requestPermissions}) onCheckDevices;
  final Future<void> Function() onStart;
  final Future<void> Function() onPause;
  final Future<void> Function() onResume;
  final Future<void> Function() onEnd;
  final Future<void> Function() onReplayIncoming;
  final Future<void> Function() onReplayReply;
  final VoidCallback onHistory;
  final VoidCallback onSettings;
  final VoidCallback onChangeLanguage;
  final ValueChanged<String> onIncomingLanguageModeChanged;
  final bool awaitingUserReply;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          titleSpacing: 20,
          title: const _BrandLockup(compact: true),
          actions: [
            IconButton(
                tooltip: 'Settings',
                onPressed: onSettings,
                icon: const Icon(Icons.tune_rounded)),
            const SizedBox(width: 8)
          ],
        ),
        body: SafeArea(
          child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              children: [
                _ListeningStatusCard(
                  active: active,
                  listening: listening,
                  processing: processing,
                  status: status,
                  processingMessage: processingMessage,
                  hasSpeechService: devices.speechRecognition,
                  onRefresh: () => onCheckDevices(requestPermissions: true),
                ),
                if (awaitingUserReply) ...[
                  const SizedBox(height: 12),
                  _InlineNotice(
                    text:
                        'Your turn: speak in $language. MyNative.AI will translate your reply for the other person.',
                  ),
                ],
                const SizedBox(height: 22),
                Row(children: [
                  const Expanded(
                      child: Text('Conversation',
                          style: TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w800,
                              color: _ink))),
                  TextButton.icon(
                      onPressed: onChangeLanguage,
                      icon: const Icon(Icons.translate_rounded, size: 17),
                      label: Text(language)),
                ]),
                const SizedBox(height: 5),
                Container(
                  padding: const EdgeInsets.all(17),
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xFFE9ECE8))),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('PREFERRED LANGUAGE',
                            style: TextStyle(
                                fontSize: 10,
                                letterSpacing: 1.1,
                                fontWeight: FontWeight.w700,
                                color: _muted)),
                        const SizedBox(height: 6),
                        Row(children: [
                          Expanded(
                              child: Text(language,
                                  style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w800,
                                      color: _ink))),
                          const Icon(Icons.lock_outline_rounded,
                              color: _green, size: 18)
                        ]),
                        const Divider(height: 24),
                        const Text('INCOMING SPEECH LANGUAGE',
                            style: TextStyle(
                                fontSize: 10,
                                letterSpacing: 1.1,
                                fontWeight: FontWeight.w700,
                                color: _muted)),
                        DropdownButton<String>(
                          value: incomingLanguageMode,
                          isExpanded: true,
                          items: [
                            'Automatic',
                            ..._languages,
                          ].map((item) {
                            final label = item == 'Automatic'
                                ? 'Automatic detection'
                                : item;
                            return DropdownMenuItem<String>(
                              value: item,
                              child: Text(label),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              onIncomingLanguageModeChanged(value);
                            }
                          },
                        ),
                        const Text(
                            'If automatic detection writes the wrong script, choose the speaker’s language here.',
                            style: TextStyle(
                                fontSize: 11, height: 1.35, color: _muted)),
                        const Divider(height: 24),
                        const Text('CURRENT CONVERSATION LANGUAGE',
                            style: TextStyle(
                                fontSize: 10,
                                letterSpacing: 1.1,
                                fontWeight: FontWeight.w700,
                                color: _muted)),
                        const SizedBox(height: 5),
                        Text(
                            detectedLanguage ??
                                'Automatically detected when the other person speaks',
                            style: const TextStyle(
                                fontSize: 13, height: 1.4, color: _muted)),
                        if (confidence != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Detection confidence ${(confidence! * 100).round()}%',
                            style: const TextStyle(fontSize: 11, color: _muted),
                          ),
                        ],
                      ]),
                ),
                const SizedBox(height: 15),
                _TranscriptCard(
                  title: 'Incoming speech',
                  subtitle: detectedLanguage == null
                      ? 'Original words from the other person'
                      : 'Original words · $detectedLanguage',
                  content: incomingText,
                  placeholder: 'The other person’s words will appear here.',
                  icon: Icons.graphic_eq_rounded,
                  captionScale: captionScale,
                  onReplay: null,
                ),
                const SizedBox(height: 10),
                _TranscriptCard(
                  title: '$language translation',
                  subtitle: 'For you · $audioOutput',
                  content: incomingTranslation,
                  placeholder: 'Your translation will appear here.',
                  icon: Icons.translate_rounded,
                  captionScale: captionScale,
                  onReplay: onReplayIncoming,
                ),
                const SizedBox(height: 10),
                _TranscriptCard(
                  title: 'Your response in $language',
                  subtitle: 'Captured from your phone microphone',
                  content: replyText,
                  placeholder: 'Your words will appear here.',
                  icon: Icons.mic_none_rounded,
                  captionScale: captionScale,
                  onReplay: null,
                ),
                const SizedBox(height: 10),
                _TranscriptCard(
                  title: 'What the other person hears',
                  subtitle:
                      'Translated into ${detectedLanguage ?? 'their language'}',
                  content: replyTranslation,
                  placeholder: 'Your translated reply will appear here.',
                  icon: Icons.record_voice_over_rounded,
                  captionScale: captionScale,
                  onReplay: onReplayReply,
                ),
                if (!devices.languageDetection) ...[
                  const SizedBox(height: 14),
                  const _InlineNotice(
                    text:
                        'Automatic audio language detection needs Android 14+ and a compatible speech service. You can select Hindi or another incoming language manually; text language identification is used as a fallback.',
                  ),
                ],
                if (error != null) ...[
                  const SizedBox(height: 12),
                  _InlineNotice(text: error!),
                ],
                if (processingMessage.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Row(children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(processingMessage,
                          style: const TextStyle(fontSize: 13, color: _muted)),
                    ),
                  ]),
                ],
                const SizedBox(height: 18),
                if (!active)
                  SizedBox(
                    height: 56,
                    child: FilledButton.icon(
                      onPressed: devices.speechRecognition ? onStart : null,
                      icon: const Icon(Icons.mic_rounded),
                      label: const Text('Start conversation'),
                    ),
                  )
                else ...[
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed:
                            paused ? onResume : (listening ? onPause : onStart),
                        icon: Icon(paused
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded),
                        label: Text(paused
                            ? 'Resume'
                            : listening
                                ? 'Pause'
                                : awaitingUserReply
                                    ? 'Listen for your reply'
                                    : 'Listen again'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: onEnd,
                        icon: const Icon(Icons.stop_rounded),
                        label: const Text('End conversation'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF8E3D37),
                        ),
                      ),
                    ),
                  ]),
                ],
                if (!active) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: onHistory,
                    icon: const Icon(Icons.history_rounded),
                    label: const Text('Conversation history'),
                  ),
                ],
                const SizedBox(height: 20),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(
                      devices.bluetooth
                          ? Icons.bluetooth_connected_rounded
                          : Icons.bluetooth_disabled_rounded,
                      size: 16,
                      color: devices.bluetooth ? _green : _muted),
                  const SizedBox(width: 6),
                  Text(
                      devices.bluetooth
                          ? 'Bluetooth earphones connected'
                          : 'Phone audio ready · Bluetooth optional',
                      style: const TextStyle(fontSize: 12, color: _muted)),
                ]),
              ]),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: 0,
          onDestinationSelected: (index) {
            if (index == 1) onHistory();
            if (index == 2) onSettings();
          },
          destinations: const [
            NavigationDestination(
                icon: Icon(Icons.forum_outlined),
                selectedIcon: Icon(Icons.forum_rounded),
                label: 'Talk'),
            NavigationDestination(
                icon: Icon(Icons.history_rounded), label: 'History'),
            NavigationDestination(
                icon: Icon(Icons.tune_rounded), label: 'Settings'),
          ],
        ),
      );
}

class _ListeningStatusCard extends StatelessWidget {
  const _ListeningStatusCard({
    required this.active,
    required this.listening,
    required this.processing,
    required this.status,
    required this.processingMessage,
    required this.hasSpeechService,
    required this.onRefresh,
  });

  final bool active;
  final bool listening;
  final bool processing;
  final String status;
  final String processingMessage;
  final bool hasSpeechService;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final isReady = hasSpeechService;
    final color = isReady ? _green : const Color(0xFFB57A20);
    final label = processing
        ? 'PROCESSING A SPEECH TURN'
        : listening
            ? 'ACTIVE LISTENING'
            : active
                ? 'CONVERSATION PAUSED'
                : isReady
                    ? 'READY WHEN YOU ARE'
                    : 'SPEECH SERVICE UNAVAILABLE';
    final detail = processing && processingMessage.isNotEmpty
        ? processingMessage
        : active
            ? status
            : isReady
                ? 'Start to listen for the next speaker'
                : 'On-device recognition is required';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isReady ? const Color(0xFFE8F3ED) : const Color(0xFFFFF5E3),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Row(children: [
        Icon(
          processing
              ? Icons.sync_rounded
              : listening
                  ? Icons.graphic_eq_rounded
                  : Icons.hearing_rounded,
          color: color,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(
                      fontSize: 10,
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w800,
                      color: color)),
              const SizedBox(height: 3),
              Text(detail,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, color: _ink)),
            ],
          ),
        ),
        IconButton(
          onPressed: onRefresh,
          tooltip: 'Refresh audio status',
          icon: Icon(Icons.refresh_rounded, color: color),
        ),
      ]),
    );
  }
}

class _InlineNotice extends StatelessWidget {
  const _InlineNotice({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF5E3),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline_rounded,
                color: Color(0xFF98702E), size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 12, height: 1.4, color: Color(0xFF725B35))),
            ),
          ],
        ),
      );
}

class _TranscriptCard extends StatelessWidget {
  const _TranscriptCard(
      {required this.title,
      required this.subtitle,
      required this.content,
      required this.placeholder,
      required this.icon,
      required this.captionScale,
      required this.onReplay});
  final String title;
  final String subtitle;
  final String content;
  final String placeholder;
  final IconData icon;
  final double captionScale;
  final VoidCallback? onReplay;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFE9ECE8))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 18, color: _green),
            const SizedBox(width: 8),
            Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, color: _ink))),
            IconButton(
              tooltip: 'Replay translation',
              onPressed:
                  content.trim().isEmpty || onReplay == null ? null : onReplay,
              icon: const Icon(Icons.replay_rounded),
              visualDensity: VisualDensity.compact,
            )
          ]),
          const SizedBox(height: 4),
          Text(subtitle, style: const TextStyle(fontSize: 11, color: _muted)),
          const SizedBox(height: 12),
          Text(content.isEmpty ? placeholder : content,
              style: TextStyle(
                  fontSize: 15 * captionScale,
                  height: 1.4,
                  color: content.isEmpty ? const Color(0xFF909A93) : _ink)),
        ]),
      );
}

class HistoryScreen extends StatelessWidget {
  const HistoryScreen(
      {required this.enabled,
      required this.records,
      required this.onClear,
      required this.onBack,
      required this.onSettings,
      super.key});
  final bool enabled;
  final List<ConversationRecord> records;
  final VoidCallback onClear;
  final VoidCallback onBack;
  final VoidCallback onSettings;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            leading: IconButton(
                onPressed: onBack, icon: const Icon(Icons.arrow_back_rounded)),
            title: const Text('Conversation history',
                style: TextStyle(fontWeight: FontWeight.w700)),
            actions: [
              IconButton(
                  onPressed: onSettings, icon: const Icon(Icons.tune_rounded))
            ]),
        body: !enabled || records.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                        enabled
                            ? Icons.forum_outlined
                            : Icons.visibility_off_outlined,
                        size: 52,
                        color: const Color(0xFF9BA69F)),
                    const SizedBox(height: 15),
                    Text(enabled ? 'No conversations yet' : 'History is off',
                        style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            color: _ink)),
                    const SizedBox(height: 7),
                    Text(
                        enabled
                            ? 'Saved conversation transcripts will appear here.'
                            : 'Turn on conversation history in Settings to save future conversations.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(height: 1.45, color: _muted)),
                  ]),
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: onClear,
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: const Text('Clear history'),
                    ),
                  ),
                  for (final record in records) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFE9ECE8)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${record.detectedLanguage} · ${record.createdAt.toLocal().toString().substring(0, 16)}',
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: _muted),
                          ),
                          const SizedBox(height: 12),
                          _HistoryLine(
                              label: 'They said', text: record.incoming),
                          _HistoryLine(
                              label: 'Translation', text: record.translation),
                          if (record.reply.isNotEmpty)
                            _HistoryLine(
                                label: 'You replied', text: record.reply),
                          if (record.replyTranslation.isNotEmpty)
                            _HistoryLine(
                                label: 'Their translation',
                                text: record.replyTranslation),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
      );
}

class _HistoryLine extends StatelessWidget {
  const _HistoryLine({required this.label, required this.text});
  final String label;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label.toUpperCase(),
              style: const TextStyle(
                  fontSize: 9,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w700,
                  color: _muted)),
          const SizedBox(height: 2),
          Text(text, style: const TextStyle(color: _ink, height: 1.35)),
        ]),
      );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen(
      {required this.language,
      required this.audioOutput,
      required this.voice,
      required this.speechRate,
      required this.captionScale,
      required this.historyEnabled,
      required this.automaticListening,
      required this.onLanguage,
      required this.onAudioOutput,
      required this.onVoice,
      required this.onSpeechRate,
      required this.onCaptionScale,
      required this.onHistory,
      required this.onAutomatic,
      required this.onBack,
      super.key});
  final String language;
  final String audioOutput;
  final String voice;
  final double speechRate;
  final double captionScale;
  final bool historyEnabled;
  final bool automaticListening;
  final ValueChanged<String> onLanguage;
  final ValueChanged<String> onAudioOutput;
  final ValueChanged<String> onVoice;
  final ValueChanged<double> onSpeechRate;
  final ValueChanged<double> onCaptionScale;
  final ValueChanged<bool> onHistory;
  final ValueChanged<bool> onAutomatic;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            leading: IconButton(
                onPressed: onBack, icon: const Icon(Icons.arrow_back_rounded)),
            title: const Text('Settings',
                style: TextStyle(fontWeight: FontWeight.w700))),
        body: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            children: [
              const _SectionLabel('LANGUAGE & AUDIO'),
              _ChoiceTile(
                  title: 'Default language',
                  subtitle: language,
                  icon: Icons.translate_rounded,
                  onTap: () => _select(context, 'Default language', _languages,
                      language, onLanguage)),
              _ChoiceTile(
                  title: 'Preferred audio output',
                  subtitle: audioOutput,
                  icon: Icons.headphones_rounded,
                  onTap: () => _select(
                      context,
                      'Preferred audio output',
                      const ['Bluetooth earphones', 'Phone speaker'],
                      audioOutput,
                      onAudioOutput)),
              _ChoiceTile(
                  title: 'Voice',
                  subtitle: voice,
                  icon: Icons.record_voice_over_rounded,
                  onTap: () => _select(context, 'Voice',
                      const ['Default', 'Voice 1', 'Voice 2'], voice, onVoice)),
              const SizedBox(height: 17),
              const _SectionLabel('CAPTIONS & SPEECH'),
              _SliderTile(
                  title: 'Speech speed',
                  value: speechRate,
                  min: .5,
                  max: 1.5,
                  label: '${speechRate.toStringAsFixed(1)}×',
                  onChanged: onSpeechRate),
              _SliderTile(
                  title: 'Caption size',
                  value: captionScale,
                  min: .8,
                  max: 1.4,
                  label: captionScale < 1
                      ? 'Small'
                      : captionScale > 1.2
                          ? 'Large'
                          : 'Medium',
                  onChanged: onCaptionScale),
              const SizedBox(height: 17),
              const _SectionLabel('CONVERSATION'),
              SwitchListTile.adaptive(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  secondary: const Icon(Icons.history_rounded, color: _green),
                  title: const Text('Save conversation history',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('Stored on this device'),
                  value: historyEnabled,
                  onChanged: onHistory,
                  tileColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16))),
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  secondary: const Icon(Icons.hearing_rounded, color: _green),
                  title: const Text('Automatic listening',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text(
                      'Continuous listening will be enabled when the speech engine is ready'),
                  value: automaticListening,
                  onChanged: onAutomatic,
                  tileColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16))),
              const SizedBox(height: 8),
              const ListTile(
                  contentPadding: EdgeInsets.symmetric(horizontal: 14),
                  leading: Icon(Icons.shield_outlined, color: _green),
                  title: Text('Privacy controls',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(
                      'Audio and translation privacy options will appear here'),
                  tileColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(16)))),
              const SizedBox(height: 16),
              const Text('Phase 1 · App setup and language preferences',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: _muted)),
            ]),
      );

  Future<void> _select(BuildContext context, String title, List<String> options,
      String current, ValueChanged<String> onSelected) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
            children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(4, 3, 4, 12),
                  child: Text(title,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w700))),
              for (final option in options)
                ListTile(
                    title: Text(option),
                    trailing: option == current
                        ? const Icon(Icons.check_rounded, color: _green)
                        : null,
                    onTap: () => Navigator.pop(context, option)),
            ]),
      ),
    );
    if (choice != null) onSelected(choice);
  }
}

class _SliderTile extends StatelessWidget {
  const _SliderTile(
      {required this.title,
      required this.value,
      required this.min,
      required this.max,
      required this.label,
      required this.onChanged});
  final String title;
  final double value;
  final double min;
  final double max;
  final String label;
  final ValueChanged<double> onChanged;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        decoration: BoxDecoration(
            color: Colors.white, borderRadius: BorderRadius.circular(16)),
        child: Column(
          children: [
            Row(children: [
              Expanded(
                  child: Text(title,
                      style: const TextStyle(fontWeight: FontWeight.w600))),
              Text(label, style: const TextStyle(color: _muted))
            ]),
            Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                onChanged: onChanged)
          ],
        ),
      );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(7, 9, 7, 9),
      child: Text(text,
          style: const TextStyle(
              fontSize: 10,
              letterSpacing: 1.2,
              fontWeight: FontWeight.w800,
              color: _muted)));
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile(
      {required this.title,
      required this.subtitle,
      required this.icon,
      required this.onTap});
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 8),
        elevation: 0,
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ListTile(
            leading: Icon(icon, color: _green),
            title: Text(title,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(subtitle),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: onTap),
      );
}

class _BrandLockup extends StatelessWidget {
  const _BrandLockup({this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: compact ? 37 : 44,
            height: compact ? 37 : 44,
            decoration: BoxDecoration(
                color: const Color(0xFFE1F1EA),
                borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.graphic_eq_rounded, color: _green)),
        const SizedBox(width: 10),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('MYNATIVE.AI',
              style: TextStyle(
                  fontSize: compact ? 15 : 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .4,
                  color: _ink)),
          if (!compact)
            const Text('Breaking language barriers',
                style: TextStyle(fontSize: 11, color: _muted)),
        ]),
      ]);
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => SizedBox(
      height: 55,
      width: double.infinity,
      child: FilledButton(
          onPressed: onPressed,
          child: Text(label,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))));
}
