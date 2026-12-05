import '../arabic_text.dart';
import '../user_message.dart';

const maxShareBytes = 180 * 1024 * 1024;

const supportedAudioExtensions = <String>{
  'mp3',
  'wav',
  'wave',
  'm4a',
  'aac',
  'ogg',
  'oga',
  'opus',
  'flac',
  'amr',
  '3ga',
  'mpga',
};

const supportedVideoExtensions = <String>{
  'mp4',
  'm4v',
  'webm',
  'mkv',
  '3gp',
  '3gpp',
  'mpeg',
  'mpg',
};

const _genericMimes = <String>{
  '',
  '*/*',
  'application/octet-stream',
  'application/binary',
  'application/x-octet-stream',
};

const _audioContainerMimes = <String>{
  'application/ogg',
  'application/x-ogg',
  'application/flac',
  'application/x-flac',
};

enum SharedMediaKind { audio, video }

class SharedFile {
  const SharedFile({
    required this.uri,
    this.mimeType,
    this.name,
    this.sizeBytes,
  });

  final String uri;
  final String? mimeType;
  final String? name;
  final int? sizeBytes;

  String? get displayName {
    final direct = cleanFileName(name);
    if (direct != null) return direct;
    return fileNameFromUri(uri);
  }

  String? get extension => mediaExtension(displayName);

  SharedMediaKind get kind {
    final mime = (mimeType ?? '').toLowerCase();
    if (mime.startsWith('audio/')) return SharedMediaKind.audio;
    if (mime.startsWith('video/')) return SharedMediaKind.video;
    if (supportedVideoExtensions.contains(extension)) return SharedMediaKind.video;
    return SharedMediaKind.audio;
  }
}

class SharePayload {
  const SharePayload({
    required this.files,
    this.text,
    this.intentMime,
  });

  final List<SharedFile> files;
  final String? text;
  final String? intentMime;

  factory SharePayload.parse(Map<String, dynamic> raw) {
    final files = <SharedFile>[];
    final seen = <String>{};
    final rawFiles = raw['files'];
    if (rawFiles is List) {
      for (final item in rawFiles) {
        if (item is! Map) continue;
        final uri = item['uri'];
        if (uri is! String || uri.trim().isEmpty) continue;
        final normalized = uri.trim();
        if (!seen.add(normalized)) continue;
        files.add(
          SharedFile(
            uri: normalized,
            mimeType: _string(item['mime']),
            name: _string(item['name']),
            sizeBytes: _size(item['size']),
          ),
        );
      }
    }
    return SharePayload(
      files: files,
      text: _string(raw['text']),
      intentMime: _string(raw['mime']),
    );
  }
}

sealed class ShareDecision {
  const ShareDecision();
}

class ShareAccept extends ShareDecision {
  const ShareAccept(this.file);
  final SharedFile file;
}

class ShareChoose extends ShareDecision {
  const ShareChoose(this.files);
  final List<SharedFile> files;
}

class ShareReject extends ShareDecision {
  const ShareReject(this.message);
  final String message;
}

ShareDecision inspectShare(SharePayload payload) {
  if (payload.files.isEmpty) {
    if (_looksLikeUrl(payload.text)) return const ShareReject(msgShareUrl);
    return const ShareReject(msgShareMissing);
  }
  if (payload.files.every(_isRemote)) return const ShareReject(msgShareUrl);
  final prepared = [
    for (final file in payload.files) _withIntentMime(file, payload.files.length == 1 ? payload.intentMime : null),
  ];
  if (prepared.length > 1) return ShareChoose(prepared);
  return inspectFile(prepared.first);
}

ShareDecision inspectFile(SharedFile file) {
  if (_isRemote(file)) return const ShareReject(msgShareUrl);
  final scheme = Uri.tryParse(file.uri)?.scheme.toLowerCase();
  if (scheme != 'content' && scheme != 'file') return const ShareReject(msgShareUnsupported);
  if (file.sizeBytes == 0) return const ShareReject(msgShareEmpty);
  if (file.sizeBytes != null && file.sizeBytes! > maxShareBytes) {
    return const ShareReject(msgShareTooLarge);
  }
  if (!_isSupportedMedia(file)) return const ShareReject(msgShareUnsupported);
  return ShareAccept(file);
}

bool shareFileSupported(SharedFile file) => inspectFile(file) is ShareAccept;

bool _isSupportedMedia(SharedFile file) {
  final mime = (file.mimeType ?? '').trim().toLowerCase();
  final extension = file.extension;
  final extensionSupported = extension != null &&
      (supportedAudioExtensions.contains(extension) || supportedVideoExtensions.contains(extension));
  if (mime.startsWith('audio/') || mime.startsWith('video/')) return true;
  if (_audioContainerMimes.contains(mime)) return true;
  if (_genericMimes.contains(mime) || mime.startsWith('application/')) {
    return extensionSupported;
  }
  if (mime.startsWith('text/') || mime.startsWith('image/')) return false;
  return extensionSupported;
}

bool _isRemote(SharedFile file) {
  final scheme = Uri.tryParse(file.uri)?.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

bool _looksLikeUrl(String? text) {
  final value = text?.trim() ?? '';
  if (value.isEmpty) return false;
  final uri = Uri.tryParse(value);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) return true;
  return value.startsWith('www.');
}

SharedFile _withIntentMime(SharedFile file, String? intentMime) {
  final own = file.mimeType?.trim();
  if (own != null && own.isNotEmpty) return file;
  final fallback = intentMime?.trim();
  if (fallback == null || fallback.isEmpty || fallback == '*/*') return file;
  return SharedFile(
    uri: file.uri,
    mimeType: fallback,
    name: file.name,
    sizeBytes: file.sizeBytes,
  );
}

String? _string(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _size(Object? raw) {
  if (raw is! num) return null;
  final value = raw.toInt();
  if (value < 0) return null;
  return value;
}
