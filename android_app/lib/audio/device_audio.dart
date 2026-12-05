import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../arabic_text.dart';
import '../user_message.dart';

class PickedAudio {
  const PickedAudio({required this.uri, this.name});

  final String uri;
  final String? name;
}

class CachedShare {
  const CachedShare({required this.path, this.name, required this.sizeBytes});

  final String path;
  final String? name;
  final int sizeBytes;
}

class DeviceAudio {
  static const _channel = MethodChannel('com.minqari.app/audio');

  static Future<PickedAudio?> pick() async {
    final reply = await _channel.invokeMethod<dynamic>('pickAudio');
    if (reply == null) return null;
    if (reply is String) {
      if (reply.isEmpty) return null;
      return PickedAudio(uri: reply, name: fileNameFromUri(reply));
    }
    if (reply is Map) {
      final uri = reply['uri'];
      if (uri is! String || uri.isEmpty) return null;
      final name = reply['name'];
      return PickedAudio(
        uri: uri,
        name: name is String && name.trim().isNotEmpty ? cleanFileName(name) : fileNameFromUri(uri),
      );
    }
    return null;
  }

  static Future<Float32List> decode(String path) async {
    final reply = await _channel.invokeMapMethod<String, dynamic>('decode', {'path': path});
    return _pcm(reply?['pcm']);
  }

  static Future<CachedShare> cacheShared(String uri) async {
    final reply = await _channel.invokeMapMethod<String, dynamic>('cacheShared', {'uri': uri});
    final path = reply?['path'];
    if (path is! String || path.isEmpty) {
      throw PlatformException(code: 'inaccessible', message: msgShareInaccessible);
    }
    final name = reply?['name'];
    final size = reply?['size'];
    return CachedShare(
      path: path,
      name: name is String ? cleanFileName(name) : null,
      sizeBytes: size is num ? size.toInt() : 0,
    );
  }

  static Future<void> discardTemp(String path) {
    if (path.isEmpty) return Future<void>.value();
    return _channel.invokeMethod<void>('discardTemp', {'path': path});
  }

  static Future<void> cancelDecode() {
    return _channel.invokeMethod<void>('cancelDecode');
  }

  static Future<void> startMic() {
    return _channel.invokeMethod<void>('startMic');
  }

  static Future<Float32List> stopMic() async {
    final reply = await _channel.invokeMapMethod<String, dynamic>('stopMic');
    return _pcm(reply?['pcm']);
  }

  static Future<void> cancelMic() {
    return _channel.invokeMethod<void>('cancelMic');
  }

  static Future<double> micLevel() async {
    final level = await _channel.invokeMethod<num>('micLevel');
    return (level ?? 0).toDouble();
  }

  static Future<void> openSettings() {
    return _channel.invokeMethod<void>('openSettings');
  }

  static Float32List _pcm(Object? raw) {
    if (raw is! Uint8List || raw.isEmpty) {
      throw StateError('ما رجعش صوت من الجهاز.');
    }
    final copy = Uint8List.fromList(raw);
    return copy.buffer.asFloat32List();
  }
}
