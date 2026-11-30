import 'package:flutter/services.dart';

class SpeechRecognitionService {
  static const _methodChannel = MethodChannel('com.voicebridge.ai/speech');
  static const _eventChannel = EventChannel('com.voicebridge.ai/speech-events');

  Stream<Map<String, dynamic>> get events =>
      _eventChannel.receiveBroadcastStream().map((event) {
        if (event is Map) return Map<String, dynamic>.from(event);
        return <String, dynamic>{};
      });

  Future<void> start({String? language, String role = 'incoming'}) =>
      _methodChannel.invokeMethod<void>(
        'startListening',
        {'language': language, 'role': role},
      );

  Future<void> stop() => _methodChannel.invokeMethod<void>('stopListening');

  Future<void> cancel() => _methodChannel.invokeMethod<void>('cancelListening');
}
