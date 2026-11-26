import 'package:flutter_test/flutter_test.dart';
import 'package:ftp_manager/services/battery_alert_controller.dart';

void main() {
  group('BatteryAlertController', () {
    test('notifies once when dropping below 30% and again on 5% drop', () {
      final controller = BatteryAlertController();

      expect(controller.evaluate(35).action, BatteryAlertAction.none);
      expect(controller.evaluate(30).action, BatteryAlertAction.none);

      final firstLow = controller.evaluate(29);
      expect(firstLow.action, BatteryAlertAction.notifyLow);
      expect(firstLow.zone, BatteryAlertZone.low);

      expect(controller.evaluate(28).action, BatteryAlertAction.none);
      expect(controller.evaluate(25).action, BatteryAlertAction.none);
      expect(controller.evaluate(24).action, BatteryAlertAction.notifyLow);

      final cleared = controller.evaluate(30);
      expect(cleared.action, BatteryAlertAction.clear);
      expect(cleared.zone, BatteryAlertZone.normal);
    });

    test('notifies once when rising above 90% and again at 100%', () {
      final controller = BatteryAlertController();

      expect(controller.evaluate(90).action, BatteryAlertAction.none);

      final firstHigh = controller.evaluate(91);
      expect(firstHigh.action, BatteryAlertAction.notifyHigh);
      expect(firstHigh.zone, BatteryAlertZone.high);

      expect(controller.evaluate(95).action, BatteryAlertAction.none);
      expect(controller.evaluate(100).action, BatteryAlertAction.notifyHigh);

      final cleared = controller.evaluate(90);
      expect(cleared.action, BatteryAlertAction.clear);
      expect(cleared.zone, BatteryAlertZone.normal);
    });
  });
}
