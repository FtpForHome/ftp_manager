import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/receiver_models.dart';

class PlatformBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.example.ftp_manager/platform',
  );

  static const int lowBatteryNotificationId = 1001;
  static const int highBatteryNotificationId = 1002;

  String? _filesDir;

  Future<String?> _resolveFilesDir() async {
    if (_filesDir != null && _filesDir!.isNotEmpty) return _filesDir;
    try {
      final dir = await _channel.invokeMethod<String>('getFilesDir');
      if (dir != null && dir.isNotEmpty) {
        _filesDir = dir;
      }
    } catch (_) {}
    return _filesDir;
  }

  Future<bool> hasNotificationPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasNotificationPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      return await _channel.invokeMethod<bool>(
            'requestNotificationPermission',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> showBatteryNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    try {
      await _channel.invokeMethod<bool>('showBatteryNotification', {
        'id': id,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<void> cancelNotification(int id) async {
    try {
      await _channel.invokeMethod<bool>('cancelNotification', {'id': id});
    } catch (_) {}
  }

  Future<ManagerConfig> loadConfig() async {
    final dir = await _resolveFilesDir();
    if (dir == null) return const ManagerConfig();
    try {
      final file = File('$dir/manager_config.json');
      if (!await file.exists()) return const ManagerConfig();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return ManagerConfig.fromJson(decoded);
      }
    } catch (_) {}
    return const ManagerConfig();
  }

  Future<void> saveConfig(ManagerConfig config) async {
    final dir = await _resolveFilesDir();
    if (dir == null) return;
    try {
      final file = File('$dir/manager_config.json');
      await file.writeAsString(jsonEncode(config.toJson()));
    } catch (_) {}
  }

  Future<List<DownloadHistoryItem>> loadHistory() async {
    final dir = await _resolveFilesDir();
    if (dir == null) return const [];
    try {
      final file = File('$dir/download_history.json');
      if (!await file.exists()) return const [];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        return decoded
            .whereType<Map<String, dynamic>>()
            .map(DownloadHistoryItem.fromJson)
            .whereType<DownloadHistoryItem>()
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<void> saveHistory(List<DownloadHistoryItem> items) async {
    final dir = await _resolveFilesDir();
    if (dir == null) return;
    try {
      final file = File('$dir/download_history.json');
      final trimmed = items.take(25).map((item) => item.toJson()).toList();
      await file.writeAsString(jsonEncode(trimmed));
    } catch (_) {}
  }
}
