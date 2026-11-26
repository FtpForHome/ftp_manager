import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/receiver_models.dart';

class ReceiverBeacon {
  const ReceiverBeacon({
    required this.ip,
    required this.port,
    required this.deviceName,
    this.batteryLevel,
    this.isCharging = false,
    this.isDownloading = false,
  });

  final String ip;
  final int port;
  final String deviceName;
  final int? batteryLevel;
  final bool isCharging;
  final bool isDownloading;
}

class DownloadSubmitResult {
  const DownloadSubmitResult({
    required this.ok,
    required this.message,
  });

  final bool ok;
  final String message;
}

class ReceiverClient {
  static const int defaultDiscoveryPort = 41234;
  static const int defaultHttpPort = 8085;
  static const String expectedServiceName = 'lan_media_receiver';

  RawDatagramSocket? _udpSocket;
  StreamSubscription<RawSocketEvent>? _udpSub;
  final StreamController<ReceiverBeacon> _beaconController =
      StreamController<ReceiverBeacon>.broadcast();

  Stream<ReceiverBeacon> get beacons => _beaconController.stream;

  Future<void> startDiscoveryListener() async {
    await stopDiscoveryListener();
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        defaultDiscoveryPort,
        reuseAddress: true,
      );
      _udpSocket = socket;
      _udpSub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? dg;
        while ((dg = socket.receive()) != null) {
          final beacon = _parseBeacon(dg!);
          if (beacon != null) {
            _beaconController.add(beacon);
          }
        }
      });
    } catch (_) {
      // Discovery socket bind can fail if another listener holds the port;
      // manual IP and subnet scan remain available.
    }
  }

  Future<void> stopDiscoveryListener() async {
    await _udpSub?.cancel();
    _udpSub = null;
    _udpSocket?.close();
    _udpSocket = null;
  }

  ReceiverBeacon? _parseBeacon(Datagram dg) {
    try {
      final decoded = jsonDecode(utf8.decode(dg.data));
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['service'] != expectedServiceName) return null;

      final port = decoded['port'] is int
          ? decoded['port'] as int
          : int.tryParse('${decoded['port'] ?? ''}') ?? defaultHttpPort;
      final battery = _parseInt(decoded['battery']);
      return ReceiverBeacon(
        ip: dg.address.address,
        port: port,
        deviceName: (decoded['device'] as String?) ?? 'Old Phone Media Node',
        batteryLevel: (battery != null && battery >= 0 && battery <= 100)
            ? battery
            : null,
        isCharging: decoded['isCharging'] == true,
        isDownloading: decoded['isDownloading'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ReceiverStatus> fetchStatus({
    required String ip,
    required int port,
    required String pin,
  }) async {
    final statusResp = await _getJson(
      ip: ip,
      port: port,
      path: '/status',
      pin: pin,
    );

    if (statusResp != null) {
      return _statusFromJson(ip: ip, port: port, json: statusResp);
    }

    // Backwards-compatible fallback if talking to an older ftp_server build
    final pingResp = await _getJson(
      ip: ip,
      port: port,
      path: '/ping',
      pin: pin,
    );
    if (pingResp == null) {
      throw const SocketException('Unable to reach receiver');
    }

    final batteryResp = await _getJson(
      ip: ip,
      port: port,
      path: '/battery',
      pin: pin,
    );
    final merged = <String, dynamic>{
      ...pingResp,
      if (batteryResp != null) ...batteryResp,
    };
    return _statusFromJson(ip: ip, port: port, json: merged);
  }

  ReceiverStatus _statusFromJson({
    required String ip,
    required int port,
    required Map<String, dynamic> json,
  }) {
    final battery = _parseInt(json['battery']);
    final progress = _parseInt(json['progress']);
    return ReceiverStatus(
      ip: ip,
      port: port,
      deviceName: (json['device'] as String?) ?? 'Old Phone Media Node',
      isOnline: true,
      lastSeen: DateTime.now(),
      batteryLevel: (battery != null && battery >= 0 && battery <= 100)
          ? battery
          : null,
      isCharging: json['isCharging'] == true,
      statusText: (json['status'] as String?) ?? 'Connected on Wi-Fi',
      isDownloading: json['isDownloading'] == true,
      activeFile: json['activeFile'] as String?,
      progress: progress,
    );
  }

  Future<DownloadSubmitResult> sendDownload({
    required String ip,
    required int port,
    required String pin,
    required String url,
    String? customFilename,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client
          .post(ip, port, '/download')
          .timeout(const Duration(seconds: 6));
      request.headers.set('x-auth-token', pin);
      request.headers.contentType = ContentType.json;

      final payload = <String, dynamic>{
        'url': url.trim(),
        if (customFilename != null && customFilename.trim().isNotEmpty)
          'filename': customFilename.trim(),
      };
      request.write(jsonEncode(payload));

      final response = await request.close().timeout(const Duration(seconds: 6));
      final body = await utf8.decoder.bind(response).join();

      if (response.statusCode == 202 || response.statusCode == 200) {
        String message = 'Download started on ftp_server phone';
        try {
          final parsed = jsonDecode(body);
          if (parsed is Map<String, dynamic> && parsed['message'] is String) {
            message = parsed['message'] as String;
          }
        } catch (_) {}
        return DownloadSubmitResult(ok: true, message: message);
      }

      if (response.statusCode == 401) {
        return const DownloadSubmitResult(
          ok: false,
          message: 'Unauthorized: Check PIN in connection settings',
        );
      }

      return DownloadSubmitResult(
        ok: false,
        message: body.isNotEmpty
            ? 'Server error (${response.statusCode}): $body'
            : 'Server returned status ${response.statusCode}',
      );
    } catch (e) {
      return DownloadSubmitResult(
        ok: false,
        message: 'Connection failed: $e',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Active /24 subnet scan fallback in case the router blocks UDP broadcasts.
  Future<ReceiverStatus?> scanSubnetForReceiver({
    required int port,
    required String pin,
  }) async {
    final subnets = await _getPrivateSubnets();
    for (final prefix in subnets) {
      final candidates = List<String>.generate(254, (i) => '$prefix.${i + 1}');
      const batchSize = 32;
      for (var i = 0; i < candidates.length; i += batchSize) {
        final batch = candidates.sublist(
          i,
          (i + batchSize > candidates.length) ? candidates.length : i + batchSize,
        );
        final results = await Future.wait(
          batch.map((ip) async {
            try {
              final json = await _getJson(
                ip: ip,
                port: port,
                path: '/status',
                pin: pin,
                timeout: const Duration(milliseconds: 550),
              );
              if (json != null && json['ok'] == true) {
                return _statusFromJson(ip: ip, port: port, json: json);
              }
              final ping = await _getJson(
                ip: ip,
                port: port,
                path: '/ping',
                pin: pin,
                timeout: const Duration(milliseconds: 550),
              );
              if (ping != null && ping['ok'] == true) {
                return _statusFromJson(ip: ip, port: port, json: ping);
              }
            } catch (_) {}
            return null;
          }),
        );
        for (final hit in results) {
          if (hit != null) return hit;
        }
      }
    }
    return null;
  }

  Future<Map<String, dynamic>?> _getJson({
    required String ip,
    required int port,
    required String path,
    required String pin,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.get(ip, port, path).timeout(timeout);
      req.headers.set('x-auth-token', pin);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode == 401) {
        throw const HttpException('Unauthorized: Invalid PIN');
      }
      if (resp.statusCode != 200) return null;
      final raw = await utf8.decoder.bind(resp).join().timeout(timeout);
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on HttpException {
      rethrow;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<List<String>> _getPrivateSubnets() async {
    final prefixes = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (_isPrivateLanIp(addr)) {
            final p = addr.rawAddress;
            prefixes.add('${p[0]}.${p[1]}.${p[2]}');
          }
        }
      }
    } catch (_) {}
    return prefixes.toList();
  }

  bool _isPrivateLanIp(InternetAddress addr) {
    final p = addr.rawAddress;
    if (p.length != 4) return false;
    if (p[0] == 10) return true;
    if (p[0] == 192 && p[1] == 168) return true;
    if (p[0] == 172 && p[1] >= 16 && p[1] <= 31) return true;
    return false;
  }

  int? _parseInt(dynamic val) {
    if (val is int) return val;
    return int.tryParse(val?.toString() ?? '');
  }

  Future<void> dispose() async {
    await stopDiscoveryListener();
    await _beaconController.close();
  }
}
