import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:min_qari/engine/clip.dart';
import 'package:min_qari/share/share_session.dart';
import 'package:min_qari/share/shared_media.dart';
import 'package:min_qari/user_message.dart';

void main() {
  SharedFile media(
    String uri, {
    String? mime,
    String? name,
    int? size,
  }) {
    return SharedFile(uri: uri, mimeType: mime, name: name, sizeBytes: size);
  }

  group('incoming share inspection', () {
    test('accepts audio and video files the decoder can be asked to read', () {
      expect(
        inspectShare(
          SharePayload(files: [media('content://media/1', mime: 'audio/mpeg', name: 'voice.mp3', size: 1200)]),
        ),
        isA<ShareAccept>(),
      );
      final video = inspectFile(media('content://media/2', mime: 'video/mp4', name: 'clip.mp4', size: 4096));
      expect(video, isA<ShareAccept>());
      expect((video as ShareAccept).file.kind, SharedMediaKind.video);
      expect(inspectFile(media('file:///storage/tilawa.opus', name: 'tilawa.opus', size: 80)), isA<ShareAccept>());
      final audioMp4 = inspectFile(media('content://media/3', mime: 'audio/mp4', name: 'song.mp4', size: 10));
      expect(audioMp4, isA<ShareAccept>());
      expect((audioMp4 as ShareAccept).file.kind, SharedMediaKind.audio);
      expect(inspectFile(media('content://media/4', mime: 'application/ogg', size: 10)), isA<ShareAccept>());
      expect(inspectFile(media('content://media/5', mime: 'application/x-flac', size: 10)), isA<ShareAccept>());
      expect(
        inspectFile(media('content://media/6', mime: 'application/octet-stream', name: 'voice.m4a', size: 10)),
        isA<ShareAccept>(),
      );
      expect(
        inspectFile(media('content://media/7', mime: '*/*', name: 'voice.flac', size: 10)),
        isA<ShareAccept>(),
      );
      expect(inspectFile(media('content://media/8', mime: 'audio/wav', size: -1)), isA<ShareAccept>());
      expect(inspectFile(media('content://media/9', mime: 'audio/mpeg', size: maxShareBytes)), isA<ShareAccept>());
    });

    test('rejects links, generic files, empty audio, and files that are too large', () {
      expect(
        inspectShare(SharePayload(files: const [], text: 'https://www.youtube.com/watch?v=abc')),
        isA<ShareReject>().having((decision) => decision.message, 'message', msgShareUrl),
      );
      expect(
        inspectShare(SharePayload(files: const [], text: 'www.instagram.com/reel/1')),
        isA<ShareReject>().having((decision) => decision.message, 'message', msgShareUrl),
      );
      expect(
        inspectShare(
          SharePayload(
            files: [media('https://facebook.com/video.mp4', mime: 'video/mp4', name: 'video.mp4')],
          ),
        ),
        isA<ShareReject>().having((decision) => decision.message, 'message', msgShareUrl),
      );
      expect(
        inspectShare(const SharePayload(files: [])),
        isA<ShareReject>().having((decision) => decision.message, 'message', msgShareMissing),
      );
      expect(
        (inspectFile(media('content://media/empty', mime: 'audio/mpeg', size: 0)) as ShareReject).message,
        msgShareEmpty,
      );
      expect(
        (inspectFile(media('content://media/big', mime: 'audio/mpeg', size: maxShareBytes + 1)) as ShareReject).message,
        msgShareTooLarge,
      );
      expect(inspectFile(media('content://media/zip', mime: 'application/octet-stream', name: 'notes.zip')), isA<ShareReject>());
      expect(inspectFile(media('content://media/pdf', mime: 'application/pdf', name: 'notes.pdf')), isA<ShareReject>());
      expect(inspectFile(media('content://media/text', mime: 'text/plain', name: 'voice.mp3')), isA<ShareReject>());
      expect(inspectFile(media('content://media/image', mime: 'image/jpeg', name: 'clip.mp4')), isA<ShareReject>());
      expect(inspectFile(media('ftp://example.com/voice.mp3', name: 'voice.mp3')), isA<ShareReject>());
    });

    test('asks the user to choose when more than one file is shared', () {
      final decision = inspectShare(
        SharePayload(
          files: [
            media('content://media/a', mime: 'audio/mpeg', name: 'a.mp3', size: 10),
            media('content://media/b', mime: 'video/webm', name: 'b.webm', size: 10),
            media('https://example.com/c.mp3', mime: 'audio/mpeg', name: 'c.mp3'),
          ],
        ),
      );
      expect(decision, isA<ShareChoose>());
      final files = (decision as ShareChoose).files;
      expect(files, hasLength(3));
      expect(shareFileSupported(files[0]), isTrue);
      expect(shareFileSupported(files[1]), isTrue);
      expect(shareFileSupported(files[2]), isFalse);
    });

    test('uses the intent type only for a single file with no type of its own', () {
      final parsed = SharePayload.parse({
        'mime': 'audio/aac',
        'files': [
          {'uri': 'content://media/aac', 'name': 'voice', 'size': 20},
        ],
      });
      expect(inspectShare(parsed), isA<ShareAccept>());

      final wildcard = SharePayload.parse({
        'mime': '*/*',
        'files': [
          {'uri': 'content://media/unknown', 'name': 'voice', 'size': 20},
        ],
      });
      expect(inspectShare(wildcard), isA<ShareReject>());
    });
  });

  group('share session', () {
    late List<String> discarded;
    late int recognized;
    late ShareSessionController session;

    setUp(() {
      discarded = [];
      recognized = 0;
      session = _session(
        discarded: discarded,
        onRecognize: () => recognized++,
      );
    });

    tearDown(() {
      session.dispose();
    });

    test('recognizes one cached file and deletes the temporary copy', () async {
      final result = await session.submit(_file('content://media/a', 'a.mp3'));
      expect(result.kind, ShareSubmitKind.started);
      expect(recognized, 1);
      expect(session.stage, ShareStage.idle);
      expect(discarded, ['cache:content://media/a']);
    });

    test('waits for model initialization and then recognizes the queued file once', () async {
      var notifications = 0;
      session.addListener(() => notifications++);
      session.setHostBusy(true);
      session.setHostBusy(true);
      expect(notifications, 1);

      final result = await session.submit(_file('content://media/a', 'a.mp3'));
      expect(result.kind, ShareSubmitKind.deferred);
      expect(recognized, 0);
      expect(session.stage, ShareStage.idle);

      final beforeIdle = notifications;
      session.setHostBusy(false);
      expect(notifications, greaterThan(beforeIdle));
      await _until(() => recognized == 1);
      expect(session.stage, ShareStage.idle);
      expect(discarded, ['cache:content://media/a']);
    });

    test('queues a second file while recognition is running and then processes it', () async {
      final release = Completer<void>();
      var names = <String>[];
      session.recognize = (samples, file, generation) async {
        names.add(file.displayName ?? '');
        if (names.length == 1) await release.future;
      };

      final first = session.submit(_file('content://media/a', 'a.mp3'));
      await _until(() => names.length == 1);
      final second = await session.submit(_file('content://media/b', 'b.webm', mime: 'video/webm'));
      expect(second.kind, ShareSubmitKind.deferred);
      expect(names, ['a.mp3']);

      release.complete();
      await first;
      await _until(() => names.length == 2 && session.stage == ShareStage.idle);
      expect(names, ['a.mp3', 'b.webm']);
      expect(discarded, ['cache:content://media/a', 'cache:content://media/b']);
    });

    test('cancellation during decoding does not recognize or keep the temporary file', () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      session = _replace(session, discarded, decode: (path) async {
        started.complete();
        await gate.future;
        return Float32List(8);
      });

      final pending = session.submit(_file('content://media/a', 'a.mp3'));
      await started.future;
      expect(await session.cancel(), isTrue);
      gate.complete();
      await pending;
      expect(recognized, 0);
      expect(session.stage, ShareStage.idle);
      expect(discarded, contains('cache:content://media/a'));
    });

    test('a silent or short recording stays available for retry and is then removed', () async {
      var fail = true;
      session.recognize = (samples, file, generation) async {
        if (fail) {
          throw ClipRejected('الصوت ضعيف أو عبارة عن صمت. قرّب الميكروفون أو اختَر مقطع أوضح.');
        }
      };
      await session.submit(_file('content://media/a', 'a.wav'));
      expect(session.stage, ShareStage.failed);
      expect(session.canRetry, isTrue);
      expect(session.errorMessage, contains('صمت'));
      expect(discarded, isEmpty);

      fail = false;
      await session.retry();
      expect(session.stage, ShareStage.idle);
      expect(discarded, ['cache:content://media/a']);
    });

    test('an inaccessible file fails in Arabic and a later cancel drops the queue', () async {
      session = _replace(
        session,
        discarded,
        cache: (uri) async {
          if (uri.endsWith('/locked')) {
            throw PlatformException(code: 'inaccessible', message: 'SecurityException: permission revoked');
          }
          return 'cache:$uri';
        },
      );
      final failed = await session.submit(_file('content://media/locked', 'locked.mp3'));
      expect(failed.kind, ShareSubmitKind.failed);
      expect(failed.message, msgShareInaccessible);
      expect(session.stage, ShareStage.failed);
      expect(session.canRetry, isFalse);

      final release = Completer<void>();
      session.recognize = (samples, file, generation) async {
        await release.future;
      };
      final running = session.submit(_file('content://media/a', 'a.mp3'));
      await _until(() => session.stage == ShareStage.recognizing);
      final queued = session.submit(_file('content://media/b', 'b.mp3'));
      await _until(() => session.pendingCount == 2);
      expect(await session.cancel(), isTrue);
      release.complete();
      await running;
      expect((await queued).kind, ShareSubmitKind.deferred);
      await _until(() => session.stage == ShareStage.idle);
      expect(discarded, containsAll(['cache:content://media/a', 'cache:content://media/b']));
    });
  });
}

SharedFile _file(String uri, String name, {String mime = 'audio/mpeg'}) {
  return SharedFile(uri: uri, mimeType: mime, name: name, sizeBytes: 128);
}

ShareSessionController _session({
  required List<String> discarded,
  required void Function() onRecognize,
  Future<String> Function(String uri)? cache,
  Future<Float32List> Function(String path)? decode,
}) {
  final session = ShareSessionController(
    cache: cache ?? (uri) async => 'cache:$uri',
    decode: decode ?? (path) async => Float32List(16000),
    discard: (path) async => discarded.add(path),
    cancelNative: () async {},
  );
  session.recognize = (samples, file, generation) async => onRecognize();
  return session;
}

ShareSessionController _replace(
  ShareSessionController current,
  List<String> discarded, {
  Future<String> Function(String uri)? cache,
  Future<Float32List> Function(String path)? decode,
}) {
  final recognize = current.recognize;
  current.recognize = null;
  current.dispose();
  final next = ShareSessionController(
    cache: cache ?? (uri) async => 'cache:$uri',
    decode: decode ?? (path) async => Float32List(16000),
    discard: (path) async => discarded.add(path),
    cancelNative: () async {},
  );
  next.recognize = recognize;
  return next;
}

Future<void> _until(bool Function() ready) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    if (ready()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('انتهت مهلة انتظار جلسة المشاركة.');
}
