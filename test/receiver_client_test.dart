import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ftp_manager/models/receiver_models.dart';
import 'package:ftp_manager/services/receiver_client.dart';

void main() {
  group('ManagerConfig migration', () {
    test('converts legacy HTTP port and PIN into FTP settings', () {
      final config = ManagerConfig.fromJson({
        'serverIp': '192.168.1.25',
        'port': 8085,
        'pin': 'old-pin',
      });

      expect(config.serverIp, '192.168.1.25');
      expect(config.port, ReceiverClient.defaultControlPort);
      expect(config.username, 'ftp');
      expect(config.password, 'old-pin');
    });
  });

  test('reads FTP status and result and uploads a download job', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final statusJson = utf8.encode(
      jsonEncode({
        'ftpRunning': true,
        'ftpPort': 2121,
        'device': 'Test server',
        'message': 'FTP server running',
        'battery': {'level': 62, 'isCharging': true},
      }),
    );
    final resultJson = utf8.encode(
      jsonEncode({
        'id': 'job-1',
        'status': 'running',
        'message': 'Downloading.',
        'downloadedBytes': 512,
        'totalBytes': 2048,
      }),
    );
    final uploads = <String, List<int>>{};
    final served = Completer<void>();
    var connectionCount = 0;
    final subscription = server.listen((socket) async {
      try {
        await _serveClient(
          socket,
          files: {
            '.receiver/status.json': statusJson,
            '.receiver/results/job-1.json': resultJson,
          },
          uploads: uploads,
        );
        connectionCount++;
        if (connectionCount == 3 && !served.isCompleted) {
          served.complete();
        }
      } catch (error, stackTrace) {
        if (!served.isCompleted) served.completeError(error, stackTrace);
      }
    });

    try {
      final client = ReceiverClient();
      final status = await client.fetchStatus(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'ftp',
        password: 'secret',
      );
      expect(status.isOnline, isTrue);
      expect(status.batteryLevel, 62);
      expect(status.isCharging, isTrue);
      expect(status.port, 2121);

      final jobStatus = await client.fetchJobStatus(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'ftp',
        password: 'secret',
        jobId: 'job-1',
      );
      expect(jobStatus?.status, 'running');
      expect(jobStatus?.progress, 25);

      final submitted = await client.sendDownload(
        ip: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'ftp',
        password: 'secret',
        url: 'https://example.test/video.mp4',
        customFilename: 'movie.mp4',
      );
      expect(submitted.ok, isTrue);

      await served.future.timeout(const Duration(seconds: 5));
      final uploaded = uploads.values.single;
      final decoded = jsonDecode(utf8.decode(uploaded)) as Map<String, dynamic>;
      expect(decoded['id'], submitted.jobId);
      expect(decoded['url'], 'https://example.test/video.mp4');
      expect(decoded['fileName'], 'movie.mp4');
    } finally {
      await subscription.cancel();
      await server.close();
    }
  });
}

Future<void> _serveClient(
  Socket control, {
  required Map<String, List<int>> files,
  required Map<String, List<int>> uploads,
}) async {
  ServerSocket? passive;
  final lines = StreamIterator<String>(
    control
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter()),
  );
  control.add(utf8.encode('220 Test FTP server\r\n'));
  await control.flush();
  try {
    while (await lines.moveNext()) {
      final line = lines.current;
      final separator = line.indexOf(' ');
      final command = (separator < 0 ? line : line.substring(0, separator))
          .toUpperCase();
      final argument = separator < 0 ? '' : line.substring(separator + 1);
      switch (command) {
        case 'USER':
          control.add(utf8.encode('331 Password required\r\n'));
        case 'PASS':
          control.add(utf8.encode('230 Logged in\r\n'));
        case 'TYPE':
          control.add(utf8.encode('200 Binary mode\r\n'));
        case 'EPSV':
          await passive?.close();
          passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          control.add(
            utf8.encode(
              '229 Entering Extended Passive Mode (|||${passive.port}|)\r\n',
            ),
          );
        case 'RETR':
          final content = files[argument];
          if (content == null) {
            control.add(utf8.encode('550 File not found\r\n'));
            break;
          }
          control.add(utf8.encode('150 Opening data connection\r\n'));
          final data = await passive!.first;
          passive = null;
          data.add(content);
          await data.close();
          control.add(utf8.encode('226 Transfer complete\r\n'));
        case 'STOR':
          control.add(utf8.encode('150 Opening data connection\r\n'));
          final data = await passive!.first;
          passive = null;
          final builder = BytesBuilder(copy: false);
          await for (final chunk in data) {
            builder.add(chunk);
          }
          uploads[argument] = builder.takeBytes();
          control.add(utf8.encode('226 Transfer complete\r\n'));
        case 'QUIT':
          control.add(utf8.encode('221 Goodbye\r\n'));
          await control.flush();
          return;
        default:
          control.add(utf8.encode('502 Command not supported\r\n'));
      }
      await control.flush();
    }
  } finally {
    await passive?.close();
    await lines.cancel();
    control.destroy();
  }
}
