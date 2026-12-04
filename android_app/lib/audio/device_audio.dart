import 'dart:typed_data';

import 'package:flutter/services.dart';

class DeviceAudio {
  static const _channel = MethodChannel('com.minqari.app/audio');

  static Future<String?> pick() {
    return _channel.invokeMethod<String>('pickAudio');
  }

  static Future<Float32List> decode(String path) async {
    final reply = await _channel.invokeMapMethod<String, dynamic>('decode', {'path': path});
    return _pcm(reply?['pcm']);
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
