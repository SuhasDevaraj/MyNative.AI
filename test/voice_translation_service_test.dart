import 'package:flutter_test/flutter_test.dart';
import 'package:voicebridge_ai/services/voice_translation_service.dart';

void main() {
  final service = VoiceTranslationService();

  test('recognizes Devanagari as Hindi for incoming source correction', () {
    expect(service.languageFromScript('तुम कहाँ हो?'), 'hi');
  });

  test('recognizes Kannada script without treating it as Latin text', () {
    expect(service.languageFromScript('ನೀವು ಎಲ್ಲಿದ್ದೀರಿ?'), 'kn');
  });

  test('leaves romanized text to speech language identification', () {
    expect(service.languageFromScript('tum kaha hai'), isNull);
  });
}
