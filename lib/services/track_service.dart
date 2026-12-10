import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mobile_api.dart';
import '../config.dart';

/// Трек и сигналы «на связи» в рабочее время.
///
/// Точки пишутся строго 09:00–18:00 рабочего дня, остальное время не нужно ни
/// Давомату, ни Ишлар ҳисоботи. GPS работает как foreground-сервис Android
/// (постоянное уведомление) и продолжает писать, когда приложение свёрнуто.
/// На iOS ту же роль играют фоновые обновления геолокации с синим индикатором.
///
/// Запустить сервис геолокации Android разрешает только из открытого приложения,
/// поэтому GPS включается при входе и при возврате в приложение (обычно это
/// «Келдим» утром) и сам выключается в 18:00 и в нерабочий день. Без интернета
/// сэмплы копятся на телефоне и уходят позже.
class TrackService extends ChangeNotifier {
  TrackService._();
  static final TrackService instance = TrackService._();

  static const _keyBuffer = 'track_buffer';

  /// Писать точку не чаще чем раз в это число метров пути.
  static const _distanceFilter = 20;

  /// Сервер сравнивает координаты с точностью до 6 знаков (common/geo.ts: sameCoordinates).
  static const _coordinateScale = 1e6;

  /// Рабочий ли день [_day] — по календарю сервера (праздники).
  bool workingDay = false;
  String? _day;

  /// Есть разрешение на геолокацию и трек ведётся (может ждать рабочего времени).
  bool enabled = false;

  bool get running => _positions != null;
  DateTime? lastSentAt;
  DateTime? lastFixAt;
  int pending = 0;

  /// Последняя записанная точка с координатами (сигналы «на связи» не в счёт) и
  /// когда она записана: по ним решается, пора ли запросить точку самому.
  Position? _lastPoint;
  DateTime? _lastPointAt;

  /// Когда точку запрашивали сами в последний раз: повтор координат и ошибка GPS
  /// не должны превращать запрос раз в 5 минут в запрос каждую минуту.
  DateTime? _keepAliveTriedAt;
  bool _keepAliveBusy = false;

  StreamSubscription<Position>? _positions;
  Timer? _clock;
  Timer? _sendTimer;
  Future<void>? _inFlight;
  final List<Map<String, dynamic>> _buffer = [];

  /// Отправка пачки на сервер; в тестах подменяется.
  @visibleForTesting
  late Future<int> Function(List<Map<String, dynamic>> samples) sendTrack = MobileApi.instance.sendTrack;

  static bool inWorkTime(DateTime tashkent) {
    final minutes = tashkent.hour * 60 + tashkent.minute;
    return minutes >= AppConfig.workStartMinutes && minutes < AppConfig.workEndMinutes;
  }

  /// Пора ли запросить точку самому: с последней точки с координатами прошло
  /// [AppConfig.trackKeepAliveEvery] или точек ещё не было.
  static bool keepAliveDue(DateTime? lastPointAt, DateTime now) =>
      lastPointAt == null || now.difference(lastPointAt) >= AppConfig.trackKeepAliveEvery;

  /// Совпадают ли координаты до 6 знаков. Такой повтор ничего не говорит о месте,
  /// а 10 одинаковых точек подряд сервер считает «замёрзшим GPS».
  static bool sameCoordinates(double lat1, double lon1, double lat2, double lon2) =>
      (lat1 * _coordinateScale).round() == (lat2 * _coordinateScale).round() &&
      (lon1 * _coordinateScale).round() == (lon2 * _coordinateScale).round();

  bool get _today => _day == ymd(tashkentNow());

  bool get collecting => running && workingDay && _today && inWorkTime(tashkentNow());

  /// GPS нужен до конца рабочего дня: с утра он включается заранее (точки до 09:00
  /// не пишутся), чтобы в 09:00 трек пошёл, даже если приложение уже свёрнуто.
  bool get _streamNeeded {
    final now = tashkentNow();

    return workingDay && _today && now.hour * 60 + now.minute < AppConfig.workEndMinutes;
  }

  /// Привести трек к дню [date]; вызывается при входе и при каждом возврате в приложение.
  Future<void> sync({required String date, required bool workingDay}) async {
    _day = date;
    this.workingDay = workingDay;
    enabled = true;
    await _restoreBuffer();

    _clock ??= Timer.periodic(AppConfig.pingEvery, (_) => _tick());
    _sendTimer ??= Timer.periodic(AppConfig.trackSendEvery, (_) => flush());

    if (_streamNeeded) {
      _startStream();
    } else {
      await _stopStream();
    }

    notifyListeners();
  }

  void _startStream() {
    if (running) return;

    _positions = Geolocator.getPositionStream(locationSettings: _streamSettings()).listen(
      addFix,
      onError: (_) {},
    );
  }

  LocationSettings _streamSettings() {
    if (Platform.isIOS) {
      // Без автопаузы: иначе iOS перестаёт присылать точки, пока сотрудник сидит в офисе
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: _distanceFilter,
        activityType: ActivityType.other,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    }

    return AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: _distanceFilter,
      intervalDuration: const Duration(minutes: 1),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'Ҳудуд назорати',
        notificationText: 'Иш вақтида (09:00–18:00) жойлашув ёзилади',
        notificationChannelName: 'Ҳудуд назорати — трек',
        enableWakeLock: true,
        setOngoing: true,
      ),
    );
  }

  Future<void> _stopStream() async {
    await _positions?.cancel();
    _positions = null;
  }

  /// Раз в минуту: сигнал «на связи», точка, если сотрудник давно на месте, и
  /// выключение GPS после 18:00 или со сменой дня.
  Future<void> _tick() async {
    if (collecting) {
      _add({'t': DateTime.now().toUtc().toIso8601String()});
      // Не ждём: точка ищется до 30 с, а выключение GPS в 18:00 не должно ждать её
      unawaited(_keepAlive());
    }

    if (running && !_streamNeeded) {
      await _stopStream();
      await flush();
      notifyListeners();
    }
  }

  /// Выход из учётной записи: всё выключить.
  Future<void> stop() async {
    await _stopStream();
    _clock?.cancel();
    _sendTimer?.cancel();
    _clock = null;
    _sendTimer = null;
    enabled = false;
    notifyListeners();
  }

  /// Точка GPS в трек: из потока, точка «Келдим» (сервер сверяет приход с последней
  /// точкой трека, ждать следующей точки потока нельзя) и точка, пока сотрудник на месте.
  void addFix(Position pos) {
    lastFixAt = DateTime.now();
    if (!collecting) return;

    _lastPoint = pos;
    _lastPointAt = DateTime.now();
    _add({
      't': pos.timestamp.toUtc().toIso8601String(),
      'lat': pos.latitude,
      'lon': pos.longitude,
      'acc': pos.accuracy.round(),
      'mock': pos.isMocked,
    });
  }

  /// Поток GPS пишет только после 20 м пути и молчит, пока сотрудник сидит на месте:
  /// раз в [AppConfig.trackKeepAliveEvery] трек берёт одну свежую точку сам. Точно
  /// такой же повтор последней точки не пишется.
  Future<void> _keepAlive() async {
    final now = DateTime.now();
    if (_keepAliveBusy || !keepAliveDue(_lastPointAt, now) || !keepAliveDue(_keepAliveTriedAt, now)) return;
    _keepAliveBusy = true;
    _keepAliveTriedAt = now;

    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: AppConfig.trackKeepAliveFixTimeout,
        ),
      );
      final last = _lastPoint;

      if (last != null && sameCoordinates(last.latitude, last.longitude, pos.latitude, pos.longitude)) {
        lastFixAt = DateTime.now();
        return;
      }
      addFix(pos);
    } catch (_) {
      // Точки нет (GPS выключен или не успел) — попробуем через trackKeepAliveEvery
    } finally {
      _keepAliveBusy = false;
    }
  }

  void _add(Map<String, dynamic> sample) {
    _buffer.add(sample);
    if (_buffer.length > AppConfig.maxTrackBuffer) {
      _buffer.removeRange(0, _buffer.length - AppConfig.maxTrackBuffer);
    }
    pending = _buffer.length;
    // Сразу на диск: если система закроет приложение до отправки, точки не пропадут
    _saveBuffer();
    notifyListeners();
  }

  /// Отправляет накопленное пачками; при ошибке сети сохраняет на телефоне.
  /// Если отправка уже идёт, дожидается её и досылает оставшееся: «Келдим» должен
  /// уйти после точек, записанных до него.
  Future<void> flush() async {
    while (_inFlight != null) {
      await _inFlight;
    }
    if (_buffer.isEmpty) return;

    final send = _send();
    _inFlight = send;
    try {
      await send;
    } finally {
      _inFlight = null;
    }
  }

  Future<void> _send() async {
    try {
      while (_buffer.isNotEmpty) {
        final batch = _buffer.take(AppConfig.maxTrackBatch).toList();
        await sendTrack(batch);
        _buffer.removeRange(0, batch.length);
        lastSentAt = DateTime.now();
      }
    } catch (_) {
      // нет сети — попробуем в следующий раз
    } finally {
      pending = _buffer.length;
      await _saveBuffer();
      notifyListeners();
    }
  }

  Future<void> _saveBuffer() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyBuffer, jsonEncode(_buffer));
  }

  Future<void> _restoreBuffer() async {
    if (_buffer.isNotEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyBuffer);
    if (raw == null) return;
    try {
      _buffer.addAll((jsonDecode(raw) as List).cast<Map<String, dynamic>>());
      pending = _buffer.length;
    } catch (_) {
      await prefs.remove(_keyBuffer);
    }
  }

  /// При выходе из учётной записи накопленное чужому пользователю не уходит.
  Future<void> reset() async {
    await stop();
    _buffer.clear();
    pending = 0;
    lastSentAt = null;
    _lastPoint = null;
    _lastPointAt = null;
    _keepAliveTriedAt = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyBuffer);
  }
}
