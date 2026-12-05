import 'dart:async';

import 'package:flutter/services.dart';

/// Receives ACTION_SEND payloads from Android. The handler returns immediately
/// so a second share is not stuck behind an open result screen.
class ShareBridge {
  ShareBridge._();

  static const _channel = MethodChannel('com.minqari.app/share');
  static void Function(Map<String, dynamic> payload)? _handler;

  static Future<void> bind(void Function(Map<String, dynamic> payload) handler) async {
    _handler = handler;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onShare' && call.arguments is Map) {
        final payload = Map<String, dynamic>.from(call.arguments as Map);
        _handler?.call(payload);
      }
    });
    try {
      await _channel.invokeMethod<void>('ready');
    } on MissingPluginException {
      // Widget tests and non-Android runs have no share channel.
    }
  }

  static void unbind() {
    _handler = null;
  }
}
