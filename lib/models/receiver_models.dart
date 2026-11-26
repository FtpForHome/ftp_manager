class ReceiverStatus {
  const ReceiverStatus({
    required this.ip,
    required this.port,
    required this.deviceName,
    required this.isOnline,
    required this.lastSeen,
    this.batteryLevel,
    this.isCharging = false,
    this.statusText = 'Connected',
    this.isDownloading = false,
    this.activeFile,
    this.progress,
  });

  final String ip;
  final int port;
  final String deviceName;
  final bool isOnline;
  final DateTime lastSeen;
  final int? batteryLevel;
  final bool isCharging;
  final String statusText;
  final bool isDownloading;
  final String? activeFile;
  final int? progress;

  ReceiverStatus copyWith({
    String? ip,
    int? port,
    String? deviceName,
    bool? isOnline,
    DateTime? lastSeen,
    int? batteryLevel,
    bool clearBattery = false,
    bool? isCharging,
    String? statusText,
    bool? isDownloading,
    String? activeFile,
    bool clearActiveFile = false,
    int? progress,
    bool clearProgress = false,
  }) {
    return ReceiverStatus(
      ip: ip ?? this.ip,
      port: port ?? this.port,
      deviceName: deviceName ?? this.deviceName,
      isOnline: isOnline ?? this.isOnline,
      lastSeen: lastSeen ?? this.lastSeen,
      batteryLevel: clearBattery ? null : (batteryLevel ?? this.batteryLevel),
      isCharging: isCharging ?? this.isCharging,
      statusText: statusText ?? this.statusText,
      isDownloading: isDownloading ?? this.isDownloading,
      activeFile: clearActiveFile ? null : (activeFile ?? this.activeFile),
      progress: clearProgress ? null : (progress ?? this.progress),
    );
  }
}

enum DownloadRequestState { accepted, queued, running, completed, failed }

class DownloadHistoryItem {
  const DownloadHistoryItem({
    required this.url,
    required this.sentAt,
    required this.state,
    required this.message,
    this.jobId,
    this.customFilename,
    this.downloadedBytes = 0,
    this.totalBytes = -1,
  });

  final String url;
  final String? jobId;
  final String? customFilename;
  final DateTime sentAt;
  final DownloadRequestState state;
  final String message;
  final int downloadedBytes;
  final int totalBytes;

  DownloadHistoryItem copyWith({
    DownloadRequestState? state,
    String? message,
    int? downloadedBytes,
    int? totalBytes,
  }) {
    return DownloadHistoryItem(
      url: url,
      jobId: jobId,
      customFilename: customFilename,
      sentAt: sentAt,
      state: state ?? this.state,
      message: message ?? this.message,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
    );
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    if (jobId != null) 'jobId': jobId,
    if (customFilename != null) 'customFilename': customFilename,
    'sentAtMs': sentAt.millisecondsSinceEpoch,
    'state': state.name,
    'message': message,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
  };

  static DownloadHistoryItem? fromJson(Map<String, dynamic> json) {
    final url = json['url'] as String?;
    final sentAtMs = json['sentAtMs'] as int?;
    final stateName = json['state'] as String?;
    final message = json['message'] as String?;
    if (url == null || sentAtMs == null || stateName == null || message == null) {
      return null;
    }
    final state = DownloadRequestState.values.firstWhere(
      (value) => value.name == stateName,
      orElse: () => DownloadRequestState.failed,
    );
    return DownloadHistoryItem(
      url: url,
      jobId: json['jobId'] as String?,
      customFilename: json['customFilename'] as String?,
      sentAt: DateTime.fromMillisecondsSinceEpoch(sentAtMs),
      state: state,
      message: message,
      downloadedBytes: json['downloadedBytes'] as int? ?? 0,
      totalBytes: json['totalBytes'] as int? ?? -1,
    );
  }
}

class ManagerConfig {
  static const int defaultControlPort = 2121;
  static const int legacyHttpPort = 8085;

  const ManagerConfig({
    this.serverIp,
    this.port = defaultControlPort,
    this.username = 'ftp',
    this.password = '',
  });

  final String? serverIp;
  final int port;
  final String username;
  final String password;

  ManagerConfig copyWith({
    String? serverIp,
    int? port,
    String? username,
    String? password,
  }) {
    return ManagerConfig(
      serverIp: serverIp ?? this.serverIp,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
    );
  }

  Map<String, dynamic> toJson() => {
    if (serverIp != null && serverIp!.isNotEmpty) 'serverIp': serverIp,
    'port': port,
    'username': username,
    'password': password,
  };

  static ManagerConfig fromJson(Map<String, dynamic> json) {
    final savedPort = json['port'] is int
        ? json['port'] as int
        : defaultControlPort;
    final savedPassword = json['password'] as String? ?? json['pin'] as String?;
    return ManagerConfig(
      serverIp: json['serverIp'] as String?,
      port: savedPort == legacyHttpPort ? defaultControlPort : savedPort,
      username: json['username'] as String? ?? 'ftp',
      password: savedPassword ?? '',
    );
  }
}
