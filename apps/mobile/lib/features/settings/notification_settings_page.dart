// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import '../../core/l10n/doctor_locale.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/doctor_widgets.dart';
import '../../core/widgets/motion.dart';
import '../doctor/doctor_pages.dart' show showMessage;
import '../notifications/notification_cubit.dart';
import '../notifications/notification_models.dart';

/// Milestone 3 task 11: a simple notification-settings screen using this
/// app's existing settings patterns (`SecuritySettingsPage`'s Scaffold/
/// AppBar shape, `DoctorCard` rows, `showTimePicker` the same way
/// `doctor_pages.dart`'s schedule-slot creation already does).
///
/// The saved notification language also selects the localized inbox and
/// notification-settings UI. Other Doctor features retain their existing UI.
class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});
  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  NotificationPreferencesDto? _prefs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// The settings on the server now. The page opens with the last ones seen;
  /// a change made before the present ones are here waits for them, so it can
  /// never put back a setting changed on another phone.
  NotificationPreferencesDto? _server;
  Future<void>? _loadingNow;

  Future<void> _load() => _loadingNow = _fetch();

  Future<void> _fetch() async {
    setState(() {
      _prefs ??= context.read<NotificationCubit>().repo.savedPreferences;
      _loading = _prefs == null;
      _error = null;
    });
    try {
      final controller = DoctorLocaleScope.maybeOf(context);
      await controller?.serverSync;
      if (!mounted) return;
      final revision = controller?.revision;
      final prefs =
          await context.read<NotificationCubit>().repo.getPreferences();
      if (mounted) {
        await DoctorLocaleScope.maybeOf(context)
            ?.setLanguage(prefs.preferredLanguage, expectedRevision: revision);
      }
      if (!mounted) return;
      setState(() {
        _server = prefs;
        if (!_saving) _prefs = prefs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Unable to load notification settings.';
        _loading = false;
      });
    }
  }

  Future<void> _save(
      NotificationPreferencesDto Function(NotificationPreferencesDto now)
          change) async {
    final previous = _prefs;
    if (previous == null) return;
    setState(() {
      _prefs = change(previous);
      _saving = true;
    });
    await _loadingNow;
    if (!mounted) return;
    final server = _server;
    if (server == null) {
      setState(() => _saving = false); // the page shows that loading failed
      return;
    }
    final next = change(server);
    try {
      final repo = context.read<NotificationCubit>().repo;
      final saved = await repo.updatePreferences(
        operationalEnabled: next.operationalEnabled,
        engagementEnabled: next.engagementEnabled,
        quietHoursEnabled: next.quietHoursEnabled,
        quietHoursStartLocal: next.quietHoursStartLocal,
        quietHoursEndLocal: next.quietHoursEndLocal,
        greetingNotificationsEnabled: next.greetingNotificationsEnabled,
        religiousGreetingsEnabled: next.religiousGreetingsEnabled,
        language: next.preferredLanguage,
      );
      if (!mounted) return;
      await DoctorLocaleScope.maybeOf(context)
          ?.setLanguage(saved.preferredLanguage);
      if (!mounted) return;
      setState(() {
        _prefs = _server = saved;
        _saving = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _prefs = server;
        _saving = false;
      });
      showMessage(context, doctorL10n(context).notificationSettingsError);
    }
  }

  /// Quiet-hours times are stored/sent as `HH:mm` (24h, the backend
  /// contract) — this only changes how that stored value is *displayed*.
  String _displayTime(String hhmm) {
    final parts = hhmm.split(':');
    final hour = int.tryParse(parts.isNotEmpty ? parts[0] : '');
    final minute = int.tryParse(parts.length > 1 ? parts[1] : '');
    if (hour == null || minute == null) return hhmm;
    return formatTime12h(DateTime(2000, 1, 1, hour, minute));
  }

  Future<void> _pickTime(
      {required bool isStart,
      required NotificationPreferencesDto current}) async {
    final raw =
        isStart ? current.quietHoursStartLocal : current.quietHoursEndLocal;
    final parts = raw.split(':');
    final initial = TimeOfDay(
        hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 22,
        minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (!mounted || picked == null) return;
    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    await _save((now) => isStart
        ? now.copyWith(quietHoursStartLocal: formatted)
        : now.copyWith(quietHoursEndLocal: formatted));
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    final l10n = doctorL10n(context);
    return Scaffold(
        appBar: AppBar(title: Text(l10n.settingsTitle)),
        body: _loading
            ? const Skeleton(gap: 10, padding: EdgeInsets.all(16))
            : _error != null
                ? Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(l10n.settingsLoadError,
                        style: TextStyle(color: context.care.textSub)),
                    const SizedBox(height: 12),
                    OutlinedButton(
                        onPressed: _load, child: Text(l10n.retryButton)),
                  ]))
                : prefs == null
                    ? const SizedBox.shrink()
                    : ListView(
// Clear of Android's own buttons.
                        padding: EdgeInsets.fromLTRB(16, 16, 16,
                            16 + MediaQuery.paddingOf(context).bottom),
                        children: [
                            Appear(
                                child: DoctorCard(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                  Text(l10n.notificationLanguage,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 10),
                                  Row(children: [
                                    Expanded(
                                        child: _LanguageChip(
                                            label: 'English',
                                            selected: prefs.preferredLanguage ==
                                                'en',
                                            onTap: _saving
                                                ? null
                                                : () => _save((now) =>
                                                    now.copyWith(
                                                        preferredLanguage:
                                                            'en')))),
                                    const SizedBox(width: 8),
                                    Expanded(
                                        child: _LanguageChip(
                                            label: 'Kiswahili',
                                            selected: prefs.preferredLanguage ==
                                                'sw',
                                            onTap: _saving
                                                ? null
                                                : () => _save((now) =>
                                                    now.copyWith(
                                                        preferredLanguage:
                                                            'sw')))),
                                  ]),
                                ]))),
                            const SizedBox(height: 10),
                            Appear(
                                index: 1,
                                child: DoctorCard(
                                    child: _SettingSwitch(
                                        title: l10n.settingsGreetings,
                                        help: l10n.settingsGreetingsHelp,
                                        value:
                                            prefs.greetingNotificationsEnabled,
                                        onChanged: _saving
                                            ? null
                                            : (value) => _save((now) =>
                                                now.copyWith(
                                                    greetingNotificationsEnabled:
                                                        value))))),
                            Appear(
                                index: 2,
                                child: _Reveal(
                                    open: prefs.greetingNotificationsEnabled,
                                    child: Padding(
                                        padding: const EdgeInsets.only(top: 10),
                                        child: DoctorCard(
                                            child: _SettingSwitch(
                                                title: l10n.settingsReligious,
                                                help:
                                                    l10n.settingsReligiousHelp,
                                                value: prefs
                                                    .religiousGreetingsEnabled,
                                                onChanged: _saving
                                                    ? null
                                                    : (value) => _save((now) =>
                                                        now.copyWith(
                                                            religiousGreetingsEnabled:
                                                                value))))))),
                            const SizedBox(height: 10),
                            Appear(
                                index: 3,
                                child: DoctorCard(
                                    child: _SettingSwitch(
                                        title: l10n.settingsRoutine,
                                        help: l10n.settingsRoutineHelp,
                                        value: prefs.operationalEnabled,
                                        onChanged: _saving
                                            ? null
                                            : (value) => _save((now) =>
                                                now.copyWith(
                                                    operationalEnabled:
                                                        value))))),
                            const SizedBox(height: 10),
                            Appear(
                                index: 4,
                                child: DoctorCard(
                                    child: _SettingSwitch(
                                        title: l10n.settingsAnnouncements,
                                        help: l10n.settingsAnnouncementsHelp,
                                        value: prefs.engagementEnabled,
                                        onChanged: _saving
                                            ? null
                                            : (value) => _save((now) =>
                                                now.copyWith(
                                                    engagementEnabled:
                                                        value))))),
                            const SizedBox(height: 10),
                            Appear(
                                index: 5,
                                child: DoctorCard(
                                    child: Column(children: [
                                  _SettingSwitch(
                                      title: l10n.settingsQuietHours,
                                      help: l10n.settingsQuietHoursHelp,
                                      value: prefs.quietHoursEnabled,
                                      onChanged: _saving
                                          ? null
                                          : (value) => _save((now) =>
                                              now.copyWith(
                                                  quietHoursEnabled: value))),
                                  _Reveal(
                                      open: prefs.quietHoursEnabled,
                                      child: Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Material(
                                              color: context.glass.capsule,
                                              shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                  side: BorderSide(
                                                      color: context
                                                          .glass.capsuleLine)),
                                              clipBehavior: Clip.antiAlias,
                                              child: Column(children: [
                                                ListTile(
                                                    title: Text(
                                                        l10n.settingsStartsAt),
                                                    trailing: Text(
                                                        _displayTime(prefs
                                                            .quietHoursStartLocal),
                                                        style: const TextStyle(
                                                            fontWeight:
                                                                FontWeight
                                                                    .w700)),
                                                    onTap: _saving
                                                        ? null
                                                        : () => _pickTime(
                                                            isStart: true,
                                                            current: prefs)),
                                                Divider(
                                                    height: 1,
                                                    color: context
                                                        .glass.capsuleLine),
                                                ListTile(
                                                    title: Text(
                                                        l10n.settingsEndsAt),
                                                    trailing: Text(
                                                        _displayTime(prefs
                                                            .quietHoursEndLocal),
                                                        style: const TextStyle(
                                                            fontWeight:
                                                                FontWeight
                                                                    .w700)),
                                                    onTap: _saving
                                                        ? null
                                                        : () => _pickTime(
                                                            isStart: false,
                                                            current: prefs)),
                                              ])))),
                                ]))),
                          ]));
  }
}

/// One on/off setting inside a card. The see-through [Material] keeps the
/// tile's press effect visible on the glass.
class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch(
      {required this.title,
      required this.help,
      required this.value,
      required this.onChanged});
  final String title, help;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title:
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(help,
              style: TextStyle(fontSize: 12, color: context.care.textSub)),
          value: value,
          onChanged: onChanged));
}

/// Opens and closes the part of the page that depends on a switch.
class _Reveal extends StatelessWidget {
  const _Reveal({required this.open, required this.child});
  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final part = open ? child : const SizedBox(width: double.infinity);
    // Not a zero duration: AnimatedSize cannot finish inside its own layout.
    return motionOff(context)
        ? part
        : AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: part);
  }
}

class _LanguageChip extends StatelessWidget {
  const _LanguageChip(
      {required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Pressable(
      enabled: onTap != null,
      child: Material(
          color: selected ? context.care.primary : context.glass.capsule,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                  color: selected
                      ? context.care.primaryInk
                      : context.glass.capsuleLine)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              onTap: onTap,
              child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  alignment: Alignment.center,
                  child: Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color:
                              selected ? Colors.white : context.care.navy))))));
}
