import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/prediction.dart';
import 'package:min_qari/history/history_entry.dart';
import 'package:min_qari/history/history_store.dart';

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('nabra-history-');
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 8; attempt++) {
      try {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
  });

  RecognitionHistoryStore openStore() {
    return RecognitionHistoryStore(
      directory: directory,
      now: () => DateTime(2026, 12, 5, 15, 30),
    );
  }

  test('saves recognized and unknown results and reloads them in chronological order', () async {
    final store = openStore();
    await store.record(
      id: 'older',
      prediction: _prediction(name: 'محمود خليل الحصري', known: true),
      source: RecognitionSource.microphone,
      recognizedAt: DateTime(2026, 12, 1, 11, 20),
      attemptKey: 'mic-1',
    );
    await store.record(
      id: 'newer',
      prediction: _prediction(
        name: 'القارئ غير معروف',
        known: false,
        top: const [
          Candidate('عبد الباسط عبد الصمد', -0.2),
          Candidate('محمد صديق المنشاوي', -0.4),
          Candidate('مصطفى إسماعيل', -0.6),
          Candidate('رابع لا يُحفظ', -0.9),
        ],
      ),
      source: RecognitionSource.sharedFile,
      fileName: r'C:\shared\tilawa.mp3',
      recognizedAt: DateTime(2026, 12, 5, 15),
      attemptKey: 'share-1',
    );

    expect(store.entries.map((entry) => entry.id), ['newer', 'older']);
    expect(store.entries.first.status, RecognitionStatus.unknown);
    expect(store.entries.first.candidates, hasLength(3));
    expect(store.entries.first.fileName, 'tilawa.mp3');
    expect(store.entries.last.isKnown, isTrue);
    expect(store.entries.last.source, RecognitionSource.microphone);

    final reloaded = openStore();
    await reloaded.load();
    expect(reloaded.entries.map((entry) => entry.id), ['newer', 'older']);
    expect(reloaded.entries.first.candidates.map((item) => item.name), [
      'عبد الباسط عبد الصمد',
      'محمد صديق المنشاوي',
      'مصطفى إسماعيل',
    ]);
    expect(reloaded.entries.first.toPrediction().isKnown, isFalse);
    expect(reloaded.entries.last.reciterName, 'محمود خليل الحصري');

    final raw = jsonDecode(File('${directory.path}/recognition_history.json').readAsStringSync()) as Map;
    expect(raw['version'], 1);
    final saved = (raw['entries'] as List).first as Map;
    expect(saved.containsKey('samples'), isFalse);
    expect(saved.containsKey('uri'), isFalse);
    expect(saved.containsKey('audioPath'), isFalse);
    expect(saved.containsKey('pcm'), isFalse);
    store.dispose();
    reloaded.dispose();
  });

  test('the same attempt key does not create a second row, and a new attempt does', () async {
    final store = openStore();
    final prediction = _prediction(name: 'عبد الباسط عبد الصمد', known: true);
    await store.record(
      id: 'once',
      prediction: prediction,
      source: RecognitionSource.importedFile,
      fileName: 'voice.m4a',
      attemptKey: 'upload-7',
    );
    await store.record(
      id: 'duplicate',
      prediction: prediction,
      source: RecognitionSource.importedFile,
      fileName: 'voice.m4a',
      attemptKey: 'upload-7',
    );
    expect(store.entries.map((entry) => entry.id), ['once']);

    await store.record(
      id: 'again',
      prediction: prediction,
      source: RecognitionSource.importedFile,
      fileName: 'voice.m4a',
      recognizedAt: DateTime(2026, 12, 5, 16),
      attemptKey: 'upload-8',
    );
    expect(store.entries.map((entry) => entry.id), ['again', 'once']);
    store.dispose();
  });

  test('deletes one entry, several entries, or the whole history, and can restore them', () async {
    final store = openStore();
    for (final id in ['a', 'b', 'c']) {
      await store.record(
        id: id,
        prediction: _prediction(name: 'قارئ $id', known: true),
        source: RecognitionSource.microphone,
        recognizedAt: DateTime(2026, 12, 5, id.codeUnitAt(0)),
        attemptKey: id,
      );
    }

    final removed = await store.delete('b');
    expect(removed?.id, 'b');
    expect(store.entries.map((entry) => entry.id), ['c', 'a']);
    expect(await store.delete('missing'), isNull);

    await store.restore(removed!);
    await store.restore(removed);
    expect(store.entries.map((entry) => entry.id), ['c', 'b', 'a']);

    final many = await store.deleteMany({'a', 'c', 'missing'});
    expect(many.map((entry) => entry.id), ['c', 'a']);
    expect(store.entries.single.id, 'b');
    await store.restoreAll(many);

    final cleared = await store.clear();
    expect(cleared, hasLength(3));
    expect(store.entries, isEmpty);
    await store.restoreAll(cleared);
    expect(store.entries, hasLength(3));

    final reloaded = openStore();
    await reloaded.load();
    expect(reloaded.entries, hasLength(3));
    store.dispose();
    reloaded.dispose();
  });

  test('keeps reserved fields and skips a damaged row without dropping the file', () async {
    final file = File('${directory.path}/recognition_history.json');
    file.writeAsStringSync(
      jsonEncode({
        'version': 1,
        'entries': [
          {
            'id': 'kept',
            'reciterName': 'أحمد العجمي',
            'status': 'recognized',
            'recognizedAt': '2026-12-05T12:00:00.000Z',
            'source': 'importedFile',
            'durationSec': 12.5,
            'fileName': 'a.wav',
            'candidates': [
              {'name': 'أحمد العجمي', 'score': 0.4},
            ],
            'surahName': 'البقرة',
            'ayahRange': '1-7',
            'recognizedText': 'بسم الله الرحمن الرحيم',
            'recordingId': 'rec-kept',
          },
          {'id': '', 'reciterName': 'تالف'},
        ],
      }),
    );

    final store = openStore();
    await store.load();
    expect(store.entries.single.surahName, 'البقرة');
    expect(store.entries.single.ayahRange, '1-7');
    expect(store.entries.single.recognizedText, 'بسم الله الرحمن الرحيم');
    expect(store.entries.single.recordingId, 'rec-kept');

    await store.record(
      id: 'fresh',
      prediction: _prediction(name: 'عبد الباسط عبد الصمد', known: true),
      source: RecognitionSource.microphone,
      attemptKey: 'fresh',
    );
    final reloaded = openStore();
    await reloaded.load();
    expect(reloaded.entries.map((entry) => entry.id), contains('kept'));
    expect(reloaded.entries.firstWhere((entry) => entry.id == 'kept').surahName, 'البقرة');
    expect(file.existsSync(), isTrue);
    expect(File('${file.path}.bad').existsSync(), isFalse);
    store.dispose();
    reloaded.dispose();
  });

  test('a corrupt history file is moved aside and the store starts empty', () async {
    final file = File('${directory.path}/recognition_history.json');
    file.writeAsStringSync('{ this is not json');
    final store = openStore();
    await store.load();
    expect(store.entries, isEmpty);
    expect(file.existsSync(), isFalse);
    expect(File('${file.path}.bad').existsSync(), isTrue);
    store.dispose();
  });
}

Prediction _prediction({
  required String name,
  required bool known,
  List<Candidate>? top,
}) {
  return Prediction(
    reciterName: name,
    isKnown: known,
    rankingScore: known ? 0.84 : -0.21,
    threshold: 0.01,
    top: top ?? [Candidate(name, known ? 0.84 : -0.21)],
    originalDurationSec: 10,
    usedStartSec: 0,
    usedDurationSec: 10,
    elapsedMs: 420,
    windowCount: 4,
    windowMode: 'multi_window_mic',
  );
}
