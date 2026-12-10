import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxo_mobile/config.dart';
import 'package:oxo_mobile/services/battery_optimization.dart';
import 'package:oxo_mobile/services/track_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TrackService.keepAliveDue', () {
    final now = DateTime(2026, 12, 10, 10);

    test('точек ещё не было — пора', () {
      expect(TrackService.keepAliveDue(null, now), isTrue);
    });

    test('последняя точка свежее интервала — рано', () {
      final lastPointAt = now.subtract(AppConfig.trackKeepAliveEvery - const Duration(seconds: 1));

      expect(TrackService.keepAliveDue(lastPointAt, now), isFalse);
    });

    test('прошёл интервал — пора', () {
      expect(TrackService.keepAliveDue(now.subtract(AppConfig.trackKeepAliveEvery), now), isTrue);
    });
  });

  group('TrackService.sameCoordinates', () {
    test('совпадение до 6 знаков — повтор', () {
      expect(TrackService.sameCoordinates(41.3111114, 69.2799994, 41.3111111, 69.2799991), isTrue);
    });

    test('разница в 6-м знаке — другая точка', () {
      expect(TrackService.sameCoordinates(41.311111, 69.279999, 41.311112, 69.279999), isFalse);
      expect(TrackService.sameCoordinates(41.311111, 69.279999, 41.311111, 69.279998), isFalse);
    });
  });

  group('BatteryOptimization.shouldAsk', () {
    const today = '2026-12-10';

    test('трек идёт, исключения нет, сегодня не просили — просим', () {
      expect(
        BatteryOptimization.shouldAsk(trackRunning: true, exempt: false, askedOn: '2026-12-09', today: today),
        isTrue,
      );
    });

    test('не просим: уже просили сегодня, есть исключение или трек не идёт', () {
      expect(
        BatteryOptimization.shouldAsk(trackRunning: true, exempt: false, askedOn: today, today: today),
        isFalse,
      );
      expect(
        BatteryOptimization.shouldAsk(trackRunning: true, exempt: true, askedOn: null, today: today),
        isFalse,
      );
      expect(
        BatteryOptimization.shouldAsk(trackRunning: false, exempt: false, askedOn: null, today: today),
        isFalse,
      );
    });
  });

  group('TrackService.flush', () {
    final track = TrackService.instance;
    final originalSend = track.sendTrack;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await track.reset();
      SharedPreferences.setMockInitialValues({
        'track_buffer': '[{"t":"2026-12-10T04:00:00Z","lat":41.311,"lon":69.279,"acc":10,"mock":false}]',
      });
      // Нерабочий день: буфер поднимается с диска, GPS не включается
      await track.sync(date: '2026-12-10', workingDay: false);
    });

    tearDown(() async {
      track.sendTrack = originalSend;
      await track.reset();
    });

    test('второй вызов ждёт идущую отправку', () async {
      final firstSend = Completer<int>();
      var calls = 0;
      track.sendTrack = (batch) {
        calls++;
        return calls == 1 ? firstSend.future : Future.value(batch.length);
      };

      final first = track.flush();
      var secondDone = false;
      final second = track.flush().then((_) => secondDone = true);
      await pumpEventQueue();

      expect(secondDone, isFalse);

      firstSend.complete(1);
      await first;
      await second;

      expect(secondDone, isTrue);
      expect(calls, 1);
      expect(track.pending, 0);
    });

    test('идущая отправка не удалась — второй вызов досылает оставшееся', () async {
      final firstSend = Completer<int>();
      var calls = 0;
      track.sendTrack = (batch) {
        calls++;
        return calls == 1 ? firstSend.future : Future.value(batch.length);
      };

      final first = track.flush();
      final second = track.flush();
      firstSend.completeError(Exception('network'));
      await first;
      await second;

      expect(calls, 2);
      expect(track.pending, 0);
    });
  });
}
