# MyNative.AI

MyNative.AI is an Android Flutter app prototype for two-way multilingual conversations. Kannada is the default preferred language. The preference and optional conversation history are saved locally.

## Included now

- Welcome, preferred-language setup, audio checks, conversation, settings, and history screens. The selectable languages are Kannada, Hindi, Marathi, Bengali, Gujarati, Telugu, Urdu, Tamil, and English.
- Android microphone permission and detection of connected Bluetooth and phone audio outputs.
- Android speech recognition, preferring the on-device service and falling back to the phone's standard recognition service when needed (which may require internet).
- Android 14 automatic incoming-language detection and language-switch requests where the speech service supports them; text language identification and Indic-script detection are used as fallbacks. An incoming-language selector can force Hindi or another supported language when automatic detection fails. Automatic detection depends on the installed Android speech service, even on newer Android versions.
- On-device ML Kit translation for supported languages, including Kannada, and text-to-speech playback.
- Turn controls, translation replay, local transcript history, privacy controls, and saved caption/audio settings.
- After an incoming translation, the app prompts for the user's reply and listens in the saved preferred language. It translates and speaks that reply in the current speaker's language, then switches back to incoming listening.

## Prototype limits

- Speech is handled as short recognition turns. Continuous streaming, speaker diarization, robust turn-taking, and production-grade voice activity detection are not implemented.
- Automatic detection and speech transcripts depend on the Android speech service. Select a language manually if it returns text in the wrong script; romanized mixed-language speech may still be identified incorrectly.
- The Android speech recognition service and language models vary by phone. Translation models may need a network connection for their first download.
- Malayalam translation is not included because the current offline translation engine does not provide Malayalam.
- Routing translation playback specifically to Bluetooth while routing replies to the phone speaker has not been verified on a physical device.
- API-based recognition is not configured. The brief's candidates still need benchmarking before choosing a production speech provider.

## Build

Build the debug APK with Flutter and Android SDK installed:

```powershell
flutter pub get
flutter build apk --debug
```

The generated debug APK is `build/app/outputs/flutter-apk/app-debug.apk`. The app's Android display name is MyNative.AI.
