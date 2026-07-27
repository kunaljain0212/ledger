import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'notification_planner.dart';
import 'providers.dart';

/// Whether ledger reminders are enabled. Default off; the OS permission is
/// only requested when the user turns this on (see the More screen row).
/// Persisted to the user's Firestore settings doc via the injected [persist]
/// hook, mirroring the hidden-balances pattern in
/// `data/firestore/firebase_providers.dart`.
final notificationsEnabledProvider =
    NotifierProvider<NotificationsEnabledNotifier, bool>(
        NotificationsEnabledNotifier.new);

class NotificationsEnabledNotifier extends Notifier<bool> {
  /// Injected by the Firebase layer to persist changes; no-op in fixture mode.
  Future<void> Function(bool)? persist;

  @override
  bool build() => false;

  void set(bool value) {
    state = value;
    persist?.call(value);
  }

  /// Sets from a remote snapshot without re-persisting.
  void setLocal(bool value) => state = value;
}

/// Thin wrapper over `flutter_local_notifications`, kept as a singleton
/// provider so init happens at most once per session.
final notificationServiceProvider =
    Provider<NotificationService>((_) => NotificationService());

class NotificationService {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  late tz.Location _kolkata;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'ledger_reminders',
      'Ledger reminders',
      channelDescription:
          'Credit-card due dates and recurring transactions awaiting review',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
    iOS: DarwinNotificationDetails(),
  );

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    _kolkata = tz.getLocation('Asia/Kolkata');
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Permission is requested explicitly when the user enables the
        // toggle, never implicitly at init.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    _initialized = true;
  }

  /// Asks the OS for notification permission (Android 13+ POST_NOTIFICATIONS,
  /// iOS alert/badge/sound). Returns true when granted.
  Future<bool> requestPermission() async {
    await _ensureInitialized();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();
    if (ios != null) {
      return await ios.requestPermissions(
              alert: true, badge: true, sound: true) ??
          false;
    }
    return false; // unsupported platform
  }

  /// Cancels everything previously scheduled (used when the toggle turns off).
  Future<void> cancelAll() async {
    await _ensureInitialized();
    await _plugin.cancelAll();
  }

  /// Idempotently replaces the scheduled set with [plan]: cancel-all first,
  /// and ids are deterministic (see `notification_planner.dart`), so repeated
  /// app opens never stack duplicates. Uses inexact Android scheduling — a
  /// payment reminder landing minutes late is fine, and it avoids the
  /// exact-alarm permission entirely.
  Future<void> schedule(List<PlannedNotification> plan) async {
    await _ensureInitialized();
    await _plugin.cancelAll();
    for (final n in plan) {
      final w = n.whenIst;
      await _plugin.zonedSchedule(
        id: n.id,
        title: n.title,
        body: n.body,
        scheduledDate:
            tz.TZDateTime(_kolkata, w.year, w.month, w.day, w.hour, w.minute),
        notificationDetails: _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
    if (kDebugMode) {
      debugPrint('[Ledger] scheduled ${plan.length} local notification(s)');
    }
  }
}

/// Recomputes and replaces the scheduled reminder set from the current ledger
/// snapshot — called after the on-open recurring/statement catch-up settles
/// (see `ledgerSyncProvider`). When the toggle is off this cancels whatever
/// was scheduled, so a disable on another device takes effect here too.
Future<void> rescheduleLedgerNotifications(Ref ref) async {
  final service = ref.read(notificationServiceProvider);
  if (!ref.read(notificationsEnabledProvider)) {
    await service.cancelAll();
    return;
  }
  await service.schedule(
      planLedgerNotifications(ref.read(ledgerRepositoryProvider)));
}
