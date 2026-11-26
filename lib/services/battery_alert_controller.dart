enum BatteryAlertZone { normal, low, high }

enum BatteryAlertAction { none, notifyLow, notifyHigh, clear }

class BatteryAlertDecision {
  const BatteryAlertDecision({
    required this.action,
    required this.zone,
    required this.batteryLevel,
  });

  final BatteryAlertAction action;
  final BatteryAlertZone zone;
  final int batteryLevel;
}

/// Tracks threshold transitions so notifications fire when the ftp_server
/// phone battery drops below 30% or rises above 90%, without spamming on
/// every poll tick.
class BatteryAlertController {
  static const int lowThreshold = 30;
  static const int highThreshold = 90;

  BatteryAlertZone _zone = BatteryAlertZone.normal;
  int? _lastNotifiedLowLevel;
  int? _lastNotifiedHighLevel;

  BatteryAlertZone get currentZone => _zone;

  BatteryAlertDecision evaluate(int batteryLevel) {
    if (batteryLevel < lowThreshold) {
      final enteredLow = _zone != BatteryAlertZone.low;
      final droppedSignificantly =
          _lastNotifiedLowLevel != null &&
          (_lastNotifiedLowLevel! - batteryLevel) >= 5;

      _zone = BatteryAlertZone.low;
      _lastNotifiedHighLevel = null;

      if (enteredLow || droppedSignificantly) {
        _lastNotifiedLowLevel = batteryLevel;
        return BatteryAlertDecision(
          action: BatteryAlertAction.notifyLow,
          zone: _zone,
          batteryLevel: batteryLevel,
        );
      }

      return BatteryAlertDecision(
        action: BatteryAlertAction.none,
        zone: _zone,
        batteryLevel: batteryLevel,
      );
    }

    if (batteryLevel > highThreshold) {
      final enteredHigh = _zone != BatteryAlertZone.high;
      final reachedFull =
          batteryLevel == 100 &&
          _lastNotifiedHighLevel != null &&
          _lastNotifiedHighLevel! < 100;

      _zone = BatteryAlertZone.high;
      _lastNotifiedLowLevel = null;

      if (enteredHigh || reachedFull) {
        _lastNotifiedHighLevel = batteryLevel;
        return BatteryAlertDecision(
          action: BatteryAlertAction.notifyHigh,
          zone: _zone,
          batteryLevel: batteryLevel,
        );
      }

      return BatteryAlertDecision(
        action: BatteryAlertAction.none,
        zone: _zone,
        batteryLevel: batteryLevel,
      );
    }

    final wasAlerting = _zone != BatteryAlertZone.normal;
    _zone = BatteryAlertZone.normal;
    _lastNotifiedLowLevel = null;
    _lastNotifiedHighLevel = null;

    return BatteryAlertDecision(
      action: wasAlerting ? BatteryAlertAction.clear : BatteryAlertAction.none,
      zone: _zone,
      batteryLevel: batteryLevel,
    );
  }

  void reset() {
    _zone = BatteryAlertZone.normal;
    _lastNotifiedLowLevel = null;
    _lastNotifiedHighLevel = null;
  }
}
