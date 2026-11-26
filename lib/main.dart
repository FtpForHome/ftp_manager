import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/receiver_models.dart';
import 'services/battery_alert_controller.dart';
import 'services/platform_bridge.dart';
import 'services/receiver_client.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FtpManagerApp());
}

class FtpManagerApp extends StatelessWidget {
  const FtpManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FTP Manager',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const FtpManagerHomePage(),
    );
  }
}

class FtpManagerHomePage extends StatefulWidget {
  const FtpManagerHomePage({super.key});

  @override
  State<FtpManagerHomePage> createState() => _FtpManagerHomePageState();
}

class _FtpManagerHomePageState extends State<FtpManagerHomePage>
    with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _urlController = TextEditingController();
  final _filenameController = TextEditingController();

  final _client = ReceiverClient();
  final _platform = PlatformBridge();
  final _batteryAlerts = BatteryAlertController();

  ManagerConfig _config = const ManagerConfig();
  ReceiverStatus? _receiver;
  List<DownloadHistoryItem> _history = const [];

  bool _hasNotificationPermission = true;
  bool _isScanning = false;
  bool _isSending = false;
  bool _isPolling = false;
  String? _authError;
  int _consecutivePollFailures = 0;

  Timer? _pollTimer;
  Timer? _autoScanTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _autoScanTimer?.cancel();
    _urlController.dispose();
    _filenameController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshNotificationPermission());
      unawaited(_pollReceiverNow());
    }
  }

  Future<void> _initialize() async {
    final config = await _platform.loadConfig();
    final history = await _platform.loadHistory();
    var hasPermission = await _platform.hasNotificationPermission();
    if (!hasPermission) {
      hasPermission = await _platform.requestNotificationPermission();
    }

    if (!mounted) return;
    setState(() {
      _config = config;
      _history = history;
      _hasNotificationPermission = hasPermission;
    });

    if (_config.serverIp != null && _config.serverIp!.isNotEmpty) {
      unawaited(_pollReceiverNow());
    } else if (_config.password.isNotEmpty) {
      _autoScanTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && _receiver == null && !_isScanning) {
          unawaited(_scanNetwork());
        }
      });
    }

    _pollTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(_pollReceiverNow()),
    );
  }

  Future<void> _refreshNotificationPermission() async {
    final granted = await _platform.hasNotificationPermission();
    if (mounted && granted != _hasNotificationPermission) {
      setState(() => _hasNotificationPermission = granted);
    }
  }

  Future<void> _requestNotifications() async {
    final granted = await _platform.requestNotificationPermission();
    if (!mounted) return;
    setState(() => _hasNotificationPermission = granted);
    if (!granted) {
      _showSnackBar(
        'Enable notifications in Android Settings to receive <30% and >90% battery alerts.',
      );
    }
  }

  Future<void> _pollReceiverNow() async {
    if (_isPolling || _config.username.isEmpty || _config.password.isEmpty) {
      return;
    }
    final ip = _receiver?.ip ?? _config.serverIp;
    final port = _receiver?.port ?? _config.port;
    if (ip == null || ip.isEmpty) return;

    _isPolling = true;
    try {
      var status = await _client.fetchStatus(
        ip: ip,
        port: port,
        username: _config.username,
        password: _config.password,
      );
      _consecutivePollFailures = 0;
      var refreshedHistory = _history;
      var historyChanged = false;
      DownloadJobStatus? runningJob;
      for (var index = 0; index < refreshedHistory.length; index++) {
        final item = refreshedHistory[index];
        if (item.jobId == null ||
            !(item.state == DownloadRequestState.queued ||
                item.state == DownloadRequestState.running ||
                item.state == DownloadRequestState.accepted)) {
          continue;
        }
        try {
          final result = await _client.fetchJobStatus(
            ip: ip,
            port: status.port,
            username: _config.username,
            password: _config.password,
            jobId: item.jobId!,
          );
          if (result == null) continue;
          final nextState = switch (result.status) {
            'queued' => DownloadRequestState.queued,
            'running' => DownloadRequestState.running,
            'completed' => DownloadRequestState.completed,
            'failed' => DownloadRequestState.failed,
            _ => item.state,
          };
          final updated = item.copyWith(
            state: nextState,
            message: result.message,
            downloadedBytes: result.downloadedBytes,
            totalBytes: result.totalBytes,
          );
          if (updated.state != item.state ||
              updated.message != item.message ||
              updated.downloadedBytes != item.downloadedBytes ||
              updated.totalBytes != item.totalBytes) {
            refreshedHistory = [...refreshedHistory];
            refreshedHistory[index] = updated;
            historyChanged = true;
          }
          if (nextState == DownloadRequestState.running) {
            runningJob ??= result;
          }
        } on Exception {
          // A job result may not be available until the server queues it.
        }
      }
      if (runningJob != null) {
        final matchingItem = refreshedHistory.firstWhere(
          (item) => item.jobId == runningJob!.id,
        );
        status = status.copyWith(
          isDownloading: true,
          activeFile: runningJob.fileName ??
              matchingItem.customFilename ??
              runningJob.id,
          progress: runningJob.progress,
        );
      } else {
        status = status.copyWith(
          isDownloading: false,
          clearActiveFile: true,
          clearProgress: true,
        );
      }
      if (_config.port != status.port) {
        _config = _config.copyWith(port: status.port);
        unawaited(_platform.saveConfig(_config));
      }
      if (!mounted) return;
      setState(() {
        _authError = null;
        _receiver = status;
        if (historyChanged) _history = refreshedHistory;
      });
      if (historyChanged) unawaited(_platform.saveHistory(refreshedHistory));
      if (status.batteryLevel != null) {
        unawaited(
          _evaluateBatteryAlerts(status.batteryLevel!, status.isCharging),
        );
      }
    } on FtpAuthenticationException catch (error) {
      if (!mounted) return;
      setState(() {
        _authError = error.message;
      });
    } on FtpException catch (error) {
      _pollFailure(error.message);
    } on SocketException catch (error) {
      _pollFailure(error.message);
    } on TimeoutException {
      _pollFailure('FTP server did not respond in time.');
    } catch (_) {
      _pollFailure('Could not read FTP server status.');
    } finally {
      _isPolling = false;
    }
  }

  void _pollFailure(String message) {
    _consecutivePollFailures++;
    if (_consecutivePollFailures >= 2 && mounted && _receiver != null) {
      setState(() {
        _receiver = _receiver!.copyWith(
          isOnline: false,
          statusText: 'FTP server unreachable: $message',
        );
      });
    }
  }

  Future<void> _scanNetwork() async {
    if (_isScanning) return;
    if (_config.username.isEmpty || _config.password.isEmpty) {
      _showSnackBar('Enter the FTP username and password in Connection Settings.');
      return;
    }
    setState(() => _isScanning = true);
    try {
      final found = await _client.scanSubnetForReceiver(
        port: _config.port,
        username: _config.username,
        password: _config.password,
      );
      if (!mounted) return;
      if (found != null) {
        _config = _config.copyWith(serverIp: found.ip, port: found.port);
        unawaited(_platform.saveConfig(_config));
        setState(() {
          _authError = null;
          _receiver = found;
        });
        if (found.batteryLevel != null) {
          unawaited(
            _evaluateBatteryAlerts(found.batteryLevel!, found.isCharging),
          );
        }
        _showSnackBar('Connected to ${found.deviceName} (${found.ip})');
      } else {
        _showSnackBar(
          'No ftp_server phone found on Wi-Fi. Check both phones are on the same Wi-Fi or set IP manually.',
        );
      }
    } on FtpAuthenticationException catch (error) {
      if (mounted) {
        setState(() => _authError = error.message);
        _showSnackBar(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _isScanning = false);
      }
    }
  }

  Future<void> _evaluateBatteryAlerts(int batteryLevel, bool isCharging) async {
    final decision = _batteryAlerts.evaluate(batteryLevel);
    switch (decision.action) {
      case BatteryAlertAction.notifyLow:
        await _platform.cancelNotification(
          PlatformBridge.highBatteryNotificationId,
        );
        await _platform.showBatteryNotification(
          id: PlatformBridge.lowBatteryNotificationId,
          title: 'FTP Server Battery Low ($batteryLevel%)',
          body:
              'The ftp_server phone battery is below 30% ($batteryLevel%${isCharging ? ', charging' : ''}). Plug it in soon.',
        );
      case BatteryAlertAction.notifyHigh:
        await _platform.cancelNotification(
          PlatformBridge.lowBatteryNotificationId,
        );
        await _platform.showBatteryNotification(
          id: PlatformBridge.highBatteryNotificationId,
          title: 'FTP Server Battery High ($batteryLevel%)',
          body:
              'The ftp_server phone battery is above 90% ($batteryLevel%${isCharging ? ', charging' : ''}). You can unplug the charger.',
        );
      case BatteryAlertAction.clear:
        await _platform.cancelNotification(
          PlatformBridge.lowBatteryNotificationId,
        );
        await _platform.cancelNotification(
          PlatformBridge.highBatteryNotificationId,
        );
      case BatteryAlertAction.none:
        break;
    }
  }

  Future<void> _pasteUrl() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _showSnackBar('Clipboard is empty');
      return;
    }
    _urlController.text = text;
  }

  Future<void> _submitDownload() async {
    if (_isSending) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final ip = _receiver?.ip ?? _config.serverIp;
    final port = _receiver?.port ?? _config.port;
    if (ip == null || ip.isEmpty) {
      _showSnackBar(
        'No FTP server connected yet. Tap Scan Wi-Fi or enter its IP.',
      );
      return;
    }
    if (_config.username.isEmpty || _config.password.isEmpty) {
      _showSnackBar('Enter the FTP username and password in Connection Settings.');
      return;
    }

    final url = _urlController.text.trim();
    final customName = _filenameController.text.trim();

    setState(() => _isSending = true);
    try {
      final result = await _client.sendDownload(
        ip: ip,
        port: port,
        username: _config.username,
        password: _config.password,
        url: url,
        customFilename: customName.isEmpty ? null : customName,
      );

      final item = DownloadHistoryItem(
        url: url,
        customFilename: customName.isEmpty ? null : customName,
        sentAt: DateTime.now(),
        state: result.ok
            ? DownloadRequestState.queued
            : DownloadRequestState.failed,
        message: result.message,
        jobId: result.jobId,
      );

      final updatedHistory = [item, ..._history].take(25).toList();
      await _platform.saveHistory(updatedHistory);

      if (!mounted) return;
      setState(() {
        _history = updatedHistory;
        if (result.ok) {
          _urlController.clear();
          _filenameController.clear();
        }
      });

      _showSnackBar(result.message);
      if (result.ok) {
        unawaited(_pollReceiverNow());
      }
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  Future<void> _openConnectionSettings() async {
    final ipController = TextEditingController(
      text: _receiver?.ip ?? _config.serverIp ?? '',
    );
    final portController = TextEditingController(
      text: '${_receiver?.port ?? _config.port}',
    );
    final usernameController = TextEditingController(text: _config.username);
    final passwordController = TextEditingController(text: _config.password);

    final saved = await showDialog<ManagerConfig>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('FTP Server Connection'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ipController,
                decoration: const InputDecoration(
                  labelText: 'Server Phone IP (optional)',
                  hintText: 'e.g. 192.168.1.42',
                  border: OutlineInputBorder(),
                ),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: portController,
                decoration: const InputDecoration(
                  labelText: 'FTP Control Port',
                  hintText: '2121 (alternate 2122)',
                  border: OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: usernameController,
                decoration: const InputDecoration(
                  labelText: 'FTP Username',
                  hintText: 'ftp',
                  border: OutlineInputBorder(),
                ),
                textCapitalization: TextCapitalization.none,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordController,
                decoration: const InputDecoration(
                  labelText: 'FTP Password',
                  helperText: 'Shown in the FTP Server app settings.',
                  border: OutlineInputBorder(),
                ),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final ip = ipController.text.trim();
              final port = int.tryParse(portController.text.trim());
              if (port == null || port < 1 || port > 65535) {
                _showSnackBar('Enter a valid FTP control port (1–65535).');
                return;
              }
              Navigator.of(ctx).pop(
                ManagerConfig(
                  serverIp: ip.isEmpty ? null : ip,
                  port: port,
                  username: usernameController.text.trim().isEmpty
                      ? 'ftp'
                      : usernameController.text.trim(),
                  password: passwordController.text,
                ),
              );
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    ipController.dispose();
    portController.dispose();
    usernameController.dispose();
    passwordController.dispose();

    if (saved == null) return;
    _batteryAlerts.reset();
    await _platform.saveConfig(saved);
    if (!mounted) return;
    setState(() {
      _config = saved;
      _authError = null;
      if (saved.serverIp != null && saved.serverIp == _receiver?.ip) {
        _receiver = _receiver?.copyWith(
          ip: saved.serverIp,
          port: saved.port,
        );
      } else {
        _receiver = null;
      }
    });
    if (saved.serverIp != null) {
      unawaited(_pollReceiverNow());
    } else if (saved.password.isNotEmpty) {
      unawaited(_scanNetwork());
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String? _validateVideoUrl(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) {
      return 'Enter a direct video download URL';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return 'URL must be a valid http:// or https:// direct link';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final battery = _receiver?.batteryLevel;

    return Scaffold(
      appBar: AppBar(
        title: const Text('FTP Manager'),
        actions: [
          IconButton(
            tooltip: 'Scan Wi-Fi for ftp_server',
            onPressed: _isScanning ? null : _scanNetwork,
            icon: _isScanning
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.wifi_find),
          ),
          IconButton(
            tooltip: 'Connection Settings',
            onPressed: _openConnectionSettings,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _pollReceiverNow,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!_hasNotificationPermission) _buildPermissionBanner(theme),
            if (battery != null &&
                (battery < BatteryAlertController.lowThreshold ||
                    battery > BatteryAlertController.highThreshold))
              _buildBatteryThresholdBanner(
                theme,
                battery,
                _receiver?.isCharging ?? false,
              ),
            if (_authError != null) _buildAuthErrorBanner(theme, _authError!),
            _buildReceiverCard(theme),
            const SizedBox(height: 16),
            _buildDownloadFormCard(theme),
            const SizedBox(height: 16),
            _buildHistorySection(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionBanner(ThemeData theme) {
    return Card(
      color: theme.colorScheme.secondaryContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: const Icon(Icons.notifications_off_outlined),
        title: const Text('Notifications disabled'),
        subtitle: const Text(
          'Allow notifications to get alerted when the ftp_server phone battery goes below 30% or above 90%.',
        ),
        trailing: TextButton(
          onPressed: _requestNotifications,
          child: const Text('Allow'),
        ),
      ),
    );
  }

  Widget _buildBatteryThresholdBanner(
    ThemeData theme,
    int battery,
    bool isCharging,
  ) {
    final isLow = battery < BatteryAlertController.lowThreshold;
    final bgColor = isLow
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.tertiaryContainer;
    final fgColor = isLow
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onTertiaryContainer;

    return Card(
      color: bgColor,
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: Icon(
          isLow ? Icons.battery_alert : Icons.battery_charging_full,
          color: fgColor,
        ),
        title: Text(
          isLow
              ? 'Server Battery Below 30% ($battery%)'
              : 'Server Battery Above 90% ($battery%)',
          style: TextStyle(color: fgColor, fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          isLow
              ? 'Plug in the ftp_server phone soon${isCharging ? ' (currently charging)' : ''}.'
              : 'Server phone is nearly full${isCharging ? ' — consider unplugging charger' : ''}.',
          style: TextStyle(color: fgColor),
        ),
      ),
    );
  }

  Widget _buildAuthErrorBanner(ThemeData theme, String error) {
    return Card(
      color: theme.colorScheme.errorContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: Icon(Icons.lock_outline, color: theme.colorScheme.error),
        title: const Text('Authentication Failed'),
        subtitle: Text(error),
        trailing: TextButton(
          onPressed: _openConnectionSettings,
          child: const Text('Fix FTP Login'),
        ),
      ),
    );
  }

  Widget _buildReceiverCard(ThemeData theme) {
    final receiver = _receiver;
    final ip = receiver?.ip ?? _config.serverIp;
    final port = receiver?.port ?? _config.port;
    final isOnline = receiver?.isOnline ?? false;
    final battery = receiver?.batteryLevel;
    final isCharging = receiver?.isCharging ?? false;

    final Color batteryColor;
    final IconData batteryIcon;
    if (battery == null) {
      batteryColor = theme.colorScheme.outline;
      batteryIcon = Icons.battery_unknown;
    } else if (isCharging) {
      batteryColor = battery > 90 ? Colors.amber.shade700 : Colors.green;
      batteryIcon = Icons.battery_charging_full;
    } else if (battery < 30) {
      batteryColor = Colors.red;
      batteryIcon = Icons.battery_alert;
    } else if (battery > 90) {
      batteryColor = Colors.teal;
      batteryIcon = Icons.battery_full;
    } else {
      batteryColor = Colors.green;
      batteryIcon = battery >= 60 ? Icons.battery_5_bar : Icons.battery_3_bar;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isOnline ? Icons.smartphone : Icons.wifi_tethering_off,
                  color: isOnline ? Colors.green : theme.colorScheme.outline,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        receiver?.deviceName ?? 'FTP Server Phone',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        ip != null && ip.isNotEmpty
                            ? '$ip:$port'
                            : 'Searching local Wi-Fi FTP ports 2121/2122...',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Chip(
                  label: Text(
                    isOnline
                        ? 'Online'
                        : (ip != null ? 'Offline' : 'Searching'),
                  ),
                  backgroundColor: isOnline
                      ? Colors.green.withValues(alpha: 0.15)
                      : theme.colorScheme.surfaceContainerHighest,
                  side: BorderSide.none,
                ),
              ],
            ),
            const Divider(height: 24),
            Row(
              children: [
                Icon(batteryIcon, size: 36, color: batteryColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            battery != null ? '$battery%' : '--%',
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: batteryColor,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            battery == null
                                ? 'Battery unavailable'
                                : (isCharging ? 'Charging' : 'On Battery'),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: battery != null ? battery / 100.0 : null,
                          minHeight: 8,
                          color: batteryColor,
                          backgroundColor:
                              theme.colorScheme.surfaceContainerHighest,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Notifications trigger below 30% and above 90%',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (receiver != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        receiver.isDownloading
                            ? 'Downloading ${receiver.activeFile ?? 'a file'}'
                            : receiver.statusText,
                      style: theme.textTheme.bodySmall,
                    ),
                    if (receiver.isDownloading && receiver.progress != null) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: (receiver.progress!.clamp(0, 100)) / 100.0,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadFormCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Send Video Download Link',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'The link is sent as an FTP job; the server downloads it into its selected folder.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _urlController,
                validator: _validateVideoUrl,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Direct Video URL',
                  hintText: 'https://example.com/video.mp4',
                  border: const OutlineInputBorder(),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Paste URL',
                        onPressed: _pasteUrl,
                        icon: const Icon(Icons.content_paste),
                      ),
                      IconButton(
                        tooltip: 'Clear URL',
                        onPressed: () => _urlController.clear(),
                        icon: const Icon(Icons.clear),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _filenameController,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submitDownload(),
                decoration: const InputDecoration(
                  labelText: 'Custom Filename (optional)',
                  hintText: 'e.g. lecture_part1.mp4',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _isSending ? null : _submitDownload,
                icon: _isSending
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_for_offline_outlined),
                label: Text(
                  _isSending ? 'Sending...' : 'Download on Server Phone',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistorySection(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Recent Sent Links',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        if (_history.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'No video links sent yet.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          ..._history.map((item) {
            final failed = item.state == DownloadRequestState.failed;
            final completed = item.state == DownloadRequestState.completed;
            final running = item.state == DownloadRequestState.running;
            final stateColor = failed
                ? theme.colorScheme.error
                : completed
                ? Colors.green
                : theme.colorScheme.primary;
            final stateIcon = failed
                ? Icons.error_outline
                : completed
                ? Icons.check_circle_outline
                : running
                ? Icons.downloading
                : Icons.schedule;
            final timeStr =
                '${item.sentAt.hour.toString().padLeft(2, '0')}:'
                '${item.sentAt.minute.toString().padLeft(2, '0')}';
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(stateIcon, color: stateColor),
                title: Text(
                  item.customFilename ?? item.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${item.state.name.toUpperCase()} • ${item.message} • $timeStr\n${item.url}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                isThreeLine: true,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (item.totalBytes > 0 &&
                        (running || item.state == DownloadRequestState.queued))
                      SizedBox(
                        width: 42,
                        child: Text(
                          '${(item.downloadedBytes * 100 ~/ item.totalBytes).clamp(0, 100)}%',
                          textAlign: TextAlign.end,
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                    IconButton(
                      tooltip: 'Reuse URL',
                      icon: const Icon(Icons.replay),
                      onPressed: () {
                        _urlController.text = item.url;
                        if (item.customFilename != null) {
                          _filenameController.text = item.customFilename!;
                        }
                      },
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }
}
