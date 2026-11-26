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

enum DownloadRequestState { accepted, failed }

class DownloadHistoryItem {
  const DownloadHistoryItem({
    required this.url,
    required this.sentAt,
    required this.state,
    required this.message,
    this.customFilename,
  });

  final String url;
  final String? customFilename;
  final DateTime sentAt;
  final DownloadRequestState state;
  final String message;

  Map<String, dynamic> toJson() => {
    'url': url,
    if (customFilename != null) 'customFilename': customFilename,
    'sentAtMs': sentAt.millisecondsSinceEpoch,
    'state': state.name,
    'message': message,
  };

  static DownloadHistoryItem? fromJson(Map<String, dynamic> json) {
    final url = json['url'] as String?;
    final sentAtMs = json['sentAtMs'] as int?;
    final stateName = json['state'] as String?;
    final message = json['message'] as String?;
    if (url == null || sentAtMs == null || stateName == null || message == null) {
      return null;
    }
    final state = stateName == DownloadRequestState.accepted.name
        ? DownloadRequestState.accepted
        : DownloadRequestState.failed;
    return DownloadHistoryItem(
      url: url,
      customFilename: json['customFilename'] as String?,
      sentAt: DateTime.fromMillisecondsSinceEpoch(sentAtMs),
      state: state,
      message: message,
    );
  }
}

class ManagerConfig {
  const ManagerConfig({
    this.serverIp,
    this.port = 8085,
    this.pin = '482910',
  });

  final String? serverIp;
  final int port;
  final String pin;

  ManagerConfig copyWith({
    String? serverIp,
    int? port,
    String? pin,
  }) {
    return ManagerConfig(
      serverIp: serverIp ?? this.serverIp,
      port: port ?? this.port,
      pin: pin ?? this.pin,
    );
  }

  Map<String, dynamic> toJson() => {
    if (serverIp != null && serverIp!.isNotEmpty) 'serverIp': serverIp,
    'port': port,
    'pin': pin,
  };

  static ManagerConfig fromJson(Map<String, dynamic> json) {
    return ManagerConfig(
      serverIp: json['serverIp'] as String?,
      port: json['port'] is int ? json['port'] as int : 8085,
      pin: (json['pin'] as String?)?.isNotEmpty == true
          ? json['pin'] as String
          : '482910',
    );
  }
}
