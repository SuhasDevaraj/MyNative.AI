import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voicebridge_ai/main.dart';

void main() {
  testWidgets('welcome screen presents MyNative.AI and starts setup',
      (tester) async {
    var started = false;
    await tester.pumpWidget(
      MaterialApp(
        home: WelcomeScreen(
          onContinue: () => started = true,
          onAbout: () {},
        ),
      ),
    );

    expect(find.text('MYNATIVE.AI'), findsOneWidget);
    expect(find.text('Speak naturally.\nUnderstand everyone.'), findsOneWidget);
    await tester.tap(find.text('Get started'));
    expect(started, isTrue);
  });

  testWidgets('language selection reports the selected language',
      (tester) async {
    var selected = 'Kannada';
    await tester.pumpWidget(
      MaterialApp(
        home: LanguageScreen(
          selected: selected,
          onSelected: (language) => selected = language,
          onBack: () {},
          onContinue: () {},
        ),
      ),
    );

    expect(find.text('What is your preferred language?'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Telugu'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Telugu').first);
    expect(selected, 'Telugu');
  });

  testWidgets('audio setup explains speech and language service requirements',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AudioSetupScreen(
          language: 'Kannada',
          devices: _testDevices,
          checking: false,
          onBack: _noop,
          onCheck: _noop,
          onContinue: _noop,
        ),
      ),
    );

    expect(find.text('Kannada'), findsOneWidget);
    expect(find.text('On-device speech recognition'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Automatic language detection'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Automatic language detection'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('mixed-language accuracy must be checked'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('mixed-language accuracy must be checked'),
        findsOneWidget);
  });

  testWidgets('conversation prompts for a reply and exposes incoming language',
      (tester) async {
    var incomingLanguage = 'Automatic';
    await tester.pumpWidget(
      MaterialApp(
        home: ConversationScreen(
          language: 'Kannada',
          incomingLanguageMode: incomingLanguage,
          audioOutput: 'Bluetooth earphones',
          devices: const DeviceStatus(speechRecognition: true),
          captionScale: 1,
          active: true,
          awaitingUserReply: true,
          paused: false,
          listening: true,
          processing: false,
          status: 'Your turn · speak Kannada',
          processingMessage: '',
          incomingText: '',
          incomingTranslation: '',
          replyText: '',
          replyTranslation: '',
          detectedLanguage: 'English',
          confidence: 0.9,
          error: null,
          onCheckDevices: _noopCheck,
          onStart: _noopAsync,
          onPause: _noopAsync,
          onResume: _noopAsync,
          onEnd: _noopAsync,
          onReplayIncoming: _noopAsync,
          onReplayReply: _noopAsync,
          onHistory: _noop,
          onSettings: _noop,
          onChangeLanguage: _noop,
          onIncomingLanguageModeChanged: (value) => incomingLanguage = value,
        ),
      ),
    );

    expect(find.textContaining('Your turn: speak in Kannada'), findsOneWidget);
    await tester.tap(find.text('Automatic detection'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hindi').last);
    expect(incomingLanguage, 'Hindi');
  });
}

const _testDevices = DeviceStatus();
void _noop() {}
Future<void> _noopAsync() async {}
Future<void> _noopCheck({bool requestPermissions = false}) async {}
