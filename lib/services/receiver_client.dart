import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../models/receiver_models.dart';

int? _intValue(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

class DownloadSubmitResult {
  const DownloadSubmitResult({
    required this.ok,
    required this.message,
    this.jobId,
  });

  final bool ok;
  final String message;
  final String? jobId;
}

class DownloadJobStatus {
  const DownloadJobStatus({
    required this.id,
    required this.status,
    required this.message,
    this.fileName,
    this.downloadedBytes = 0,
    this.totalBytes = -1,
  });

  final String id;
  final String status;
  final String message;
  final String? fileName;
  final int downloadedBytes;
  final int totalBytes;

  int? get progress =>
      totalBytes > 0 ? min(100, downloadedBytes * 100 ~/ totalBytes) : null;

  static DownloadJobStatus fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final status = json['status'];
    if (id is! String || status is! String) {
      throw const FtpException('The server returned an invalid job result.');
    }
    return DownloadJobStatus(
      id: id,
      status: status,
      message: json['message'] is String ? json['message'] as String : status,
      fileName: json['fileName'] is String ? json['fileName'] as String : null,
      downloadedBytes: _intValue(json['downloadedBytes']) ?? 0,
      totalBytes: _intValue(json['totalBytes']) ?? -1,
    );
  }
}

class FtpException implements Exception {
  const FtpException(this.message);

  final String message;

  @override
  String toString() => message;
}

class FtpAuthenticationException extends FtpException {
  const FtpAuthenticationException()
    : super('FTP login failed. Check the username and password.');
}

class ReceiverClient {
  static const int defaultControlPort = 2121;
  static const int alternateControlPort = 2122;
  static const int maxJobFileBytes = 32 * 1024;
  static const Duration _connectTimeout = Duration(seconds: 4);
  static const Duration _commandTimeout = Duration(seconds: 6);
  static const Duration _transferTimeout = Duration(seconds: 45);

  final Random _random = Random.secure();

  Future<ReceiverStatus> fetchStatus({
    required String ip,
    required int port,
    required String username,
    required String password,
  }) {
    return _withSession(ip, port, username, password, (session) async {
      final text = await session.retrieveText('.receiver/status.json');
      if (text == null) {
        throw const FtpException('FTP server status file is unavailable.');
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const FtpException('FTP server returned invalid status data.');
      }
      return _statusFromJson(ip: ip, port: session.port, json: decoded);
    });
  }

  Future<DownloadJobStatus?> fetchJobStatus({
    required String ip,
    required int port,
    required String username,
    required String password,
    required String jobId,
  }) {
    if (!_isValidJobId(jobId)) {
      throw const FtpException('Invalid download job ID.');
    }
    return _withSession(ip, port, username, password, (session) async {
      final text = await session.retrieveText(
        '.receiver/results/$jobId.json',
        allowMissing: true,
      );
      if (text == null) return null;
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const FtpException('FTP server returned an invalid job result.');
      }
      return DownloadJobStatus.fromJson(decoded);
    });
  }

  Future<DownloadSubmitResult> sendDownload({
    required String ip,
    required int port,
    required String username,
    required String password,
    required String url,
    String? customFilename,
  }) async {
    final normalizedUrl = url.trim();
    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return const DownloadSubmitResult(
        ok: false,
        message: 'Enter a valid HTTP or HTTPS download URL.',
      );
    }
    final jobId = _newJobId();
    final filename = customFilename?.trim();
    final job = <String, dynamic>{
      'id': jobId,
      'url': normalizedUrl,
      if (filename != null && filename.isNotEmpty) 'fileName': filename,
    };
    final payload = utf8.encode(jsonEncode(job));
    if (payload.length > maxJobFileBytes) {
      return const DownloadSubmitResult(
        ok: false,
        message: 'The download request is too large.',
      );
    }

    try {
      await _withSession(ip, port, username, password, (session) async {
        await session.storeBytes('.receiver/jobs/$jobId.json', payload);
      });
      return DownloadSubmitResult(
        ok: true,
        jobId: jobId,
        message: 'Download job $jobId sent to the FTP server.',
      );
    } on FtpAuthenticationException catch (error) {
      return DownloadSubmitResult(ok: false, message: error.message);
    } on SocketException catch (error) {
      return DownloadSubmitResult(
        ok: false,
        message: 'Could not connect to the FTP server: ${error.message}',
      );
    } on TimeoutException {
      return const DownloadSubmitResult(
        ok: false,
        message: 'The FTP server did not respond in time.',
      );
    } on FtpException catch (error) {
      return DownloadSubmitResult(ok: false, message: error.message);
    } on Exception catch (error) {
      return DownloadSubmitResult(
        ok: false,
        message: 'Could not send the FTP download job: $error',
      );
    }
  }

  Future<ReceiverStatus?> scanSubnetForReceiver({
    required int port,
    required String username,
    required String password,
  }) async {
    if (username.isEmpty || password.isEmpty) return null;
    final subnets = await _getPrivateSubnets();
    for (final prefix in subnets) {
      final candidates = List<String>.generate(254, (i) => '$prefix.${i + 1}');
      const batchSize = 4;
      for (var i = 0; i < candidates.length; i += batchSize) {
        final end = min(i + batchSize, candidates.length);
        final batch = candidates.sublist(i, end);
        final results = await Future.wait(
          batch.map(
            (ip) => _tryFindReceiver(
              ip: ip,
              port: port,
              username: username,
              password: password,
            ),
          ),
        );
        for (final result in results) {
          if (result != null) return result;
        }
      }
    }
    return null;
  }

  Future<ReceiverStatus?> _tryFindReceiver({
    required String ip,
    required int port,
    required String username,
    required String password,
  }) async {
    try {
      return await fetchStatus(
        ip: ip,
        port: port,
        username: username,
        password: password,
      );
    } on Exception {
      return null;
    }
  }

  Future<T> _withSession<T>(
    String ip,
    int port,
    String username,
    String password,
    Future<T> Function(_FtpSession session) operation,
  ) async {
    Object? lastConnectionError;
    for (final candidatePort in _candidatePorts(port)) {
      final _FtpSession session;
      try {
        session = await _FtpSession.connect(
          ip: ip,
          port: candidatePort,
          username: username,
          password: password,
        );
      } on FtpAuthenticationException {
        rethrow;
      } on Exception catch (error) {
        lastConnectionError = error;
        continue;
      }
      try {
        return await operation(session);
      } finally {
        await session.close();
      }
    }
    if (lastConnectionError is SocketException) {
      throw lastConnectionError;
    }
    if (lastConnectionError is TimeoutException) {
      throw lastConnectionError;
    }
    if (lastConnectionError is FtpException) {
      throw lastConnectionError;
    }
    throw const SocketException('Unable to reach the FTP server.');
  }

  List<int> _candidatePorts(int port) {
    if (port == defaultControlPort) {
      return const [defaultControlPort, alternateControlPort];
    }
    if (port == alternateControlPort) {
      return const [alternateControlPort, defaultControlPort];
    }
    return [port];
  }

  ReceiverStatus _statusFromJson({
    required String ip,
    required int port,
    required Map<String, dynamic> json,
  }) {
    final batteryJson = json['battery'];
    final battery = batteryJson is Map
        ? _intValue(batteryJson['level'])
        : _intValue(batteryJson);
    final charging = batteryJson is Map
        ? batteryJson['isCharging'] == true
        : json['isCharging'] == true;
    final actualPort = _intValue(json['ftpPort']);
    final ftpRunning = json['ftpRunning'] != false;
    return ReceiverStatus(
      ip: ip,
      port: actualPort != null && actualPort > 0 ? actualPort : port,
      deviceName: json['device'] is String
          ? json['device'] as String
          : 'FTP Server Phone',
      isOnline: ftpRunning,
      lastSeen: DateTime.now(),
      batteryLevel: battery != null && battery >= 0 && battery <= 100
          ? battery
          : null,
      isCharging: charging,
      statusText: json['message'] is String
          ? json['message'] as String
          : ftpRunning
          ? 'Connected to FTP server'
          : 'FTP server stopped',
    );
  }

  Future<List<String>> _getPrivateSubnets() async {
    final prefixes = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (_isPrivateLanIp(address)) {
            final parts = address.rawAddress;
            prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
          }
        }
      }
    } on SocketException {
      return const [];
    }
    return prefixes.toList();
  }

  bool _isPrivateLanIp(InternetAddress address) {
    final parts = address.rawAddress;
    if (parts.length != 4) return false;
    if (parts[0] == 10) return true;
    if (parts[0] == 192 && parts[1] == 168) return true;
    return parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31;
  }

  String _newJobId() {
    final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final suffix = List<String>.generate(
      10,
      (_) => _random.nextInt(36).toRadixString(36),
    ).join();
    return '${time}_$suffix';
  }

  bool _isValidJobId(String value) =>
      RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value);

}

class _FtpReply {
  const _FtpReply(this.code, this.text);

  final int code;
  final String text;
}

class _FtpSession {
  _FtpSession({
    required this._socket,
    required this._replies,
    required this.host,
    required this.port,
  });

  final Socket _socket;
  final StreamIterator<String> _replies;
  final String host;
  final int port;
  bool _closed = false;

  static Future<_FtpSession> connect({
    required String ip,
    required int port,
    required String username,
    required String password,
  }) async {
    if (ip.isEmpty ||
        username.isEmpty ||
        username.contains(RegExp(r'[\r\n]')) ||
        password.contains(RegExp(r'[\r\n]')) ||
        port < 1 ||
        port > 65535) {
      throw const FtpException('FTP connection settings are invalid.');
    }
    final socket = await Socket.connect(
      ip,
      port,
      timeout: ReceiverClient._connectTimeout,
    );
    final replies = StreamIterator<String>(
      socket.cast<List<int>>().transform(utf8.decoder).transform(
        const LineSplitter(),
      ),
    );
    final session = _FtpSession(
      socket: socket,
      replies: replies,
      host: ip,
      port: port,
    );
    try {
      final greeting = await session._readReply();
      session._expect(greeting, const {220});
      final userReply = await session._command('USER $username');
      if (userReply.code == 530) throw const FtpAuthenticationException();
      if (userReply.code == 331) {
        final passwordReply = await session._command('PASS $password');
        if (passwordReply.code == 530) {
          throw const FtpAuthenticationException();
        }
        session._expect(passwordReply, const {230});
      } else {
        session._expect(userReply, const {230});
      }
      session._expect(await session._command('TYPE I'), const {200});
      return session;
    } on Exception {
      await session.close();
      rethrow;
    }
  }

  Future<String?> retrieveText(String path, {bool allowMissing = false}) async {
    final passivePort = await _passivePort();
    final reply = await _command('RETR $path');
    if (allowMissing && reply.code == 550) return null;
    _expect(reply, const {150});

    final data = await Socket.connect(
      host,
      passivePort,
      timeout: ReceiverClient._connectTimeout,
    );
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in data.timeout(ReceiverClient._transferTimeout)) {
        if (builder.length + chunk.length > 64 * 1024) {
          throw const FtpException(
            'FTP control file exceeds the allowed size.',
          );
        }
        builder.add(chunk);
      }
    } finally {
      data.destroy();
    }
    _expect(await _readReply(), const {226});
    return utf8.decode(builder.takeBytes());
  }

  Future<void> storeBytes(String path, List<int> bytes) async {
    if (bytes.length > ReceiverClient.maxJobFileBytes) {
      throw const FtpException('Download job file exceeds 32 KB.');
    }
    final passivePort = await _passivePort();
    _expect(await _command('STOR $path'), const {150});
    final data = await Socket.connect(
      host,
      passivePort,
      timeout: ReceiverClient._connectTimeout,
    );
    try {
      data.add(bytes);
      await data.flush().timeout(ReceiverClient._transferTimeout);
      await data.close().timeout(ReceiverClient._transferTimeout);
    } finally {
      data.destroy();
    }
    _expect(await _readReply(), const {226});
  }

  Future<int> _passivePort() async {
    final reply = await _command('EPSV');
    _expect(reply, const {229});
    final match = RegExp(r'\(\|\|\|(\d+)\|\)').firstMatch(reply.text);
    final port = match == null ? null : int.tryParse(match.group(1)!);
    if (port == null || port < 1 || port > 65535) {
      throw const FtpException('FTP server returned an invalid passive port.');
    }
    return port;
  }

  Future<_FtpReply> _command(String command) async {
    if (_closed || command.contains('\r') || command.contains('\n')) {
      throw const FtpException('Invalid FTP command.');
    }
    _socket.add(utf8.encode('$command\r\n'));
    await _socket.flush().timeout(ReceiverClient._commandTimeout);
    return _readReply();
  }

  Future<_FtpReply> _readReply() async {
    final lines = <String>[];
    final first = await _readLine();
    lines.add(first);
    if (first.length < 3) {
      throw const FtpException('FTP server returned an invalid response.');
    }
    final code = int.tryParse(first.substring(0, 3));
    if (code == null) {
      throw const FtpException('FTP server returned an invalid response.');
    }
    if (first.length > 3 && first[3] == '-') {
      final terminator = '$code ';
      while (true) {
        final line = await _readLine();
        lines.add(line);
        if (line.startsWith(terminator)) break;
      }
    }
    return _FtpReply(code, lines.join('\n'));
  }

  Future<String> _readLine() async {
    if (!await _replies.moveNext().timeout(ReceiverClient._commandTimeout)) {
      throw const FtpException('FTP server closed the connection.');
    }
    return _replies.current;
  }

  void _expect(_FtpReply reply, Set<int> allowedCodes) {
    if (reply.code == 530) throw const FtpAuthenticationException();
    if (!allowedCodes.contains(reply.code)) {
      final detail = reply.text.split('\n').last;
      throw FtpException('FTP error ${reply.code}: $detail');
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _socket.add('QUIT\r\n'.codeUnits);
      await _socket.flush().timeout(ReceiverClient._commandTimeout);
      await _readReply();
    } on Exception {
      // The control connection is closed regardless of the QUIT response.
    } finally {
      _socket.destroy();
      await _replies.cancel();
    }
  }
}
