import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

class VoiceTranslationService {
  final LanguageIdentifier _languageIdentifier =
      LanguageIdentifier(confidenceThreshold: 0.45);
  final Map<String, OnDeviceTranslator> _translators = {};

  Future<DetectedTextLanguage?> identify(String text) async {
    if (text.trim().length < 3) return null;
    final matches = await _languageIdentifier.identifyPossibleLanguages(text);
    if (matches.isEmpty) return null;
    final best = matches.reduce(
      (current, next) => next.confidence > current.confidence ? next : current,
    );
    if (best.languageTag == _languageIdentifier.undeterminedLanguageCode) {
      return null;
    }
    return DetectedTextLanguage(
      code: best.languageTag.split('-').first.toLowerCase(),
      confidence: best.confidence,
    );
  }

  /// Returns the dominant recognized Indic writing system in the transcript.
  /// Latin text is omitted because it may be English or romanized Hindi.
  String? languageFromScript(String text) {
    final counts = <String, int>{};
    for (final rune in text.runes) {
      final language = _scriptLanguage(rune);
      if (language != null && language != 'en') {
        counts.update(language, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    if (counts.isEmpty) return null;
    return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  Future<String> translate({
    required String text,
    required String sourceCode,
    required String targetCode,
  }) async {
    final source = sourceCode.toLowerCase().split('-').first;
    final target = targetCode.toLowerCase().split('-').first;
    if (_languageForCode(target) == null) {
      throw UnsupportedError(
          'Translation into $target is not available offline.');
    }

    final segments = _splitByWritingSystem(text, source);
    final writingSystems = segments
        .map((segment) => segment.languageCode)
        .whereType<String>()
        .toSet();
    final hasOneWritingSystem = writingSystems.length <= 1;
    final translated = StringBuffer();
    for (final segment in segments) {
      final segmentText = segment.text;
      if (segmentText.trim().isEmpty) {
        translated.write(segmentText);
        continue;
      }
      var segmentSource =
          hasOneWritingSystem ? source : segment.languageCode ?? source;
      if (segmentSource == 'hi' && source == 'mr') segmentSource = 'mr';
      if (segmentSource == target) {
        translated.write(segmentText);
        continue;
      }
      final sourceLanguage = _languageForCode(segmentSource);
      final targetLanguage = _languageForCode(target);
      if (sourceLanguage == null || targetLanguage == null) {
        throw UnsupportedError(
          'On-device translation does not support $segmentSource yet.',
        );
      }
      final key = '$segmentSource-$target';
      final translator = _translators.putIfAbsent(
        key,
        () => OnDeviceTranslator(
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
        ),
      );
      translated.write(await translator.translateText(segmentText));
    }
    return translated.toString();
  }

  Future<void> close() async {
    await _languageIdentifier.close();
    for (final translator in _translators.values) {
      await translator.close();
    }
    _translators.clear();
  }

  TranslateLanguage? _languageForCode(String code) => switch (code) {
        'bn' => TranslateLanguage.bengali,
        'en' => TranslateLanguage.english,
        'gu' => TranslateLanguage.gujarati,
        'hi' => TranslateLanguage.hindi,
        'kn' => TranslateLanguage.kannada,
        'mr' => TranslateLanguage.marathi,
        'ta' => TranslateLanguage.tamil,
        'te' => TranslateLanguage.telugu,
        'ur' => TranslateLanguage.urdu,
        _ => null,
      };

  List<_TextSegment> _splitByWritingSystem(String text, String fallback) {
    final segments = <_TextSegment>[];
    final buffer = StringBuffer();
    String? currentLanguage;

    void flush() {
      if (buffer.isNotEmpty) {
        segments
            .add(_TextSegment(buffer.toString(), currentLanguage ?? fallback));
        buffer.clear();
      }
    }

    for (final rune in text.runes) {
      final scriptLanguage = _scriptLanguage(rune);
      if (scriptLanguage != null &&
          currentLanguage != null &&
          scriptLanguage != currentLanguage) {
        flush();
      }
      if (scriptLanguage != null) currentLanguage = scriptLanguage;
      buffer.writeCharCode(rune);
    }
    flush();
    return segments;
  }

  String? _scriptLanguage(int codePoint) {
    if ((codePoint >= 0x0041 && codePoint <= 0x005A) ||
        (codePoint >= 0x0061 && codePoint <= 0x007A)) {
      return 'en';
    }
    if (codePoint >= 0x0900 && codePoint <= 0x097F) return 'hi';
    if (codePoint >= 0x0980 && codePoint <= 0x09FF) return 'bn';
    if (codePoint >= 0x0A80 && codePoint <= 0x0AFF) return 'gu';
    if (codePoint >= 0x0B80 && codePoint <= 0x0BFF) return 'ta';
    if (codePoint >= 0x0C00 && codePoint <= 0x0C7F) return 'te';
    if (codePoint >= 0x0C80 && codePoint <= 0x0CFF) return 'kn';
    if (codePoint >= 0x0D00 && codePoint <= 0x0D7F) return 'ml';
    if (codePoint >= 0x0600 && codePoint <= 0x06FF) return 'ur';
    return null;
  }
}

class DetectedTextLanguage {
  const DetectedTextLanguage({required this.code, required this.confidence});
  final String code;
  final double confidence;
}

class _TextSegment {
  const _TextSegment(this.text, this.languageCode);
  final String text;
  final String? languageCode;
}
