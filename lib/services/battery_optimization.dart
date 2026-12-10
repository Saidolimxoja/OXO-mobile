import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Исключение из экономии батареи (только Android): HONOR, Xiaomi и другие
/// усыпляют свёрнутое приложение, и трек в рабочее время обрывается. На iOS
/// такой настройки нет — там всё считается уже разрешённым.
class BatteryOptimization {
  static const _channel = MethodChannel('uz.oxo.oxo_mobile/battery');
  static const _keyAskedOn = 'battery_exemption_asked_on';

  static Future<bool> isExempt() async {
    if (!Platform.isAndroid) return true;

    return await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations') ?? true;
  }

  /// Открывает системный запрос; на iOS ничего не делает.
  static Future<void> requestExemption() async {
    if (!Platform.isAndroid) return;

    await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
  }

  /// Просить можно, пока трек идёт, исключения нет и сегодня ещё не просили.
  static bool shouldAsk({
    required bool trackRunning,
    required bool exempt,
    required String? askedOn,
    required String today,
  }) =>
      trackRunning && !exempt && askedOn != today;

  /// День (yyyy-mm-dd), когда просили в последний раз: не чаще раза в день.
  static Future<String?> askedOn() async {
    final prefs = await SharedPreferences.getInstance();

    return prefs.getString(_keyAskedOn);
  }

  static Future<void> markAsked(String day) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAskedOn, day);
  }
}
