// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Schedule: day slider, slot cards and slot actions. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

class SchedulePage extends StatefulWidget {
  const SchedulePage({super.key, this.header});

  /// The Home logo bar (DoctorTopBar), supplied by the shell.
  final Widget? header;
  @override
  State<SchedulePage> createState() => _ScheduleState();
}

class _ScheduleState extends State<SchedulePage> {
  late final ScreenRefresh _screenRefresh;
  @override
  void initState() {
    super.initState();
    final cubit = context.read<DoctorCubit>();
    unawaited(cubit.refreshSlots(day: selectedDate));
    _screenRefresh = ScreenRefresh(() {
      _followMidnight();
      return cubit.refreshSlots(day: selectedDate);
    },
        interval: const Duration(seconds: 30),
        hasError: () => cubit.state.error != null,
        networkChanges: cubit.connectivity?.changes);
  }

  /// A page left open past midnight goes on to the new day: yesterday cannot
  /// be chosen here, yet its visits stayed under "Today" (edge cases
  /// 2027-01-02, EC-45).
  void _followMidnight() {
    final today = _calendarDate(kenyaTime(ServerClock.now()));
    if (mounted && selectedDate.isBefore(today)) {
      setState(() => selectedDate = today);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenRefresh.attach(context);
  }

  @override
  void dispose() {
    _screenRefresh.dispose();
    super.dispose();
  }

  bool busy = false;

  /// A day or filter was tapped: its slots appear at once. On opening they
  /// follow the sections above them.
  bool picked = false;
  String filter = 'all';
  late DateTime selectedDate = _calendarDate(kenyaTime(ServerClock.now()));

  @override
  Widget build(BuildContext c) {
    final s = c.watch<DoctorCubit>().state;
    final allSlots = s.slots.cast<SlotDto>().toList()
      ..sort(
          (a, b) => (a.start ?? DateTime(0)).compareTo(b.start ?? DateTime(0)));
    final today = kenyaTime(ServerClock.now());
    final todaySlots = allSlots
        .where((x) => x.start != null && _sameDate(kenyaTime(x.start!), today));
    // Patients only: free and blocked slots count in neither figure.
    final todayBooked = todaySlots.where((x) => x.status == 'BOOKED');
    final leftToday = todayBooked.where((x) => _stillToSee(s, x, today)).length;
    final completedToday = todayBooked.where((x) => _seen(s, x, today)).length;

    final visible = allSlots
        .where((x) => x.status != 'CANCELLED')
        .where((x) =>
            x.start != null && _sameDate(kenyaTime(x.start!), selectedDate))
        .where((x) =>
            filter == 'all' ||
            (filter == 'booked' && x.status == 'BOOKED') ||
            (filter == 'blocked' && x.status == 'BLOCKED') ||
            (filter == 'available' && x.status == 'AVAILABLE' && x.bookable))
        .toList();
    final dayBooked = allSlots
        .where((x) =>
            x.start != null &&
            _sameDate(kenyaTime(x.start!), selectedDate) &&
            x.status == 'BOOKED')
        .length;
    final dayAvailable = allSlots
        .where((x) =>
            x.start != null &&
            _sameDate(kenyaTime(x.start!), selectedDate) &&
            x.status == 'AVAILABLE' &&
            x.bookable)
        .length;

    final dayCount = allSlots
        .where((x) =>
            x.start != null &&
            _sameDate(kenyaTime(x.start!), selectedDate) &&
            x.status != 'CANCELLED')
        .length;
    void setFilter(String v) => setState(() {
          filter = v;
          picked = true;
        });

    // No AppBar here, so without this the header below renders straight
    // under the status bar (confirmed on-device).
    return SafeArea(
        bottom: false,
        child: Scaffold(
            body: s.loading && s.slots.isEmpty
                ? const Skeleton(
                    height: 120,
                    radius: 18,
                    gap: 14,
                    padding: EdgeInsets.fromLTRB(14, 16, 14, 0))
                : RefreshIndicator(
                    onRefresh: () =>
                        c.read<DoctorCubit>().refreshSlots(day: selectedDate),
                    child: ListView(
                        // Ends above the floating bottom bar.
                        padding: EdgeInsets.only(
                            bottom: MediaQuery.paddingOf(c).bottom),
                        children: [
                          if (widget.header != null) widget.header!,
                          const _ScheduleTitle(),
                          // One list item, so an error that comes or goes with
                          // a refresh leaves the sections below in place.
                          Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // The references have no "last updated" line;
                                // the time is still shown when offline, as on
                                // Home.
                                CacheStatusBar(
                                    offline: s.offline,
                                    refreshing: s.refreshing,
                                    showsTime: false,
                                    lastUpdated:
                                        s.offline ? s.lastUpdatedAt : null),
                                if (s.error != null)
                                  InlineError(s.error!,
                                      onRetry: () => c
                                          .read<DoctorCubit>()
                                          .refreshSlots(day: selectedDate)),
                              ]),
                          Appear(
                              child: _ScheduleSummaryBanner(
                                  leftToday: leftToday,
                                  completedToday: completedToday,
                                  bookedToday: todayBooked.length,
                                  busy: busy,
                                  onCreateSlots: createBulkSlots)),
                          Appear(
                              index: 1,
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            16, 0, 8, 8),
                                        child: Row(children: [
                                          Expanded(
                                              child: Text('Select Date',
                                                  style: TextStyle(
                                                      fontSize: 17,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: c.care.schInk))),
                                          _DayButton(
                                              day: selectedDate,
                                              onTap: _pickDay),
                                          TextButton.icon(
                                              onPressed:
                                                  busy ? null : createSlot,
                                              style: TextButton.styleFrom(
                                                  foregroundColor:
                                                      c.care.primaryInk),
                                              icon: const Icon(Icons.add,
                                                  size: 22),
                                              label: const Text('Add Slot',
                                                  style: TextStyle(
                                                      fontSize: 15,
                                                      fontWeight:
                                                          FontWeight.w700)))
                                        ])),
                                    _DateSlider(
                                        selected: selectedDate,
                                        onSelected: _showDay),
                                  ])),
                          Appear(
                              index: 2,
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            14, 12, 14, 12),
                                        child: Row(children: [
                                          Expanded(
                                              flex: 12,
                                              child: _SchedulePill(
                                                  'All Slots ($dayCount)',
                                                  filter == 'all',
                                                  () => setFilter('all'))),
                                          const SizedBox(width: 8),
                                          Expanded(
                                              flex: 9,
                                              child: _SchedulePill(
                                                  'Blocked',
                                                  filter == 'blocked',
                                                  () => setFilter('blocked'))),
                                          const SizedBox(width: 8),
                                          Expanded(
                                              flex: 10,
                                              child: _SchedulePill(
                                                  dayBooked > 0
                                                      ? 'Booked ($dayBooked)'
                                                      : 'Booked',
                                                  filter == 'booked',
                                                  () => setFilter('booked'))),
                                          const SizedBox(width: 8),
                                          Expanded(
                                              flex: 11,
                                              child: _SchedulePill(
                                                  dayAvailable > 0
                                                      ? 'Available ($dayAvailable)'
                                                      : 'Available',
                                                  filter == 'available',
                                                  () =>
                                                      setFilter('available'))),
                                        ])),
                                    Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            18, 0, 18, 16),
                                        child: Wrap(
                                            spacing: 24,
                                            runSpacing: 6,
                                            children: [
                                              _SlotLegend('Available',
                                                  c.care.schAvailable),
                                              _SlotLegend(
                                                  'Booked', c.care.schBooked),
                                              _SlotLegend(
                                                  'Blocked', c.care.schBlocked),
                                            ])),
                                  ])),
                          if (visible.isEmpty)
                            Appear(
                                key: ValueKey('empty-$filter-$selectedDate'),
                                index: picked ? 0 : 3,
                                child: _ScheduleEmptyCard(
                                    busy: busy, onAddSlot: createSlot))
                          else
                            for (final (i, slot) in visible.indexed)
                              Appear(
                                  key: ValueKey(slot.id),
                                  index: picked ? i : i + 3,
                                  child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          14, 0, 14, 14),
                                      child: _ScheduleSlotCard(
                                          slot: slot,
                                          busy: busy,
                                          onCancel: () => cancelSlot(slot.id),
                                          onBlock: () => updateSlotStatus(
                                              slot.id, 'BLOCKED'),
                                          onUnblock: () => updateSlotStatus(
                                              slot.id, 'AVAILABLE'),
                                          appointment:
                                              _matchingAppointment(s, slot),
                                          chat: _matchingChat(s, slot))))
                        ]))));
  }

  /// A booked consultation still to come or in progress. Ended early or
  /// recorded as missed, it no longer counts even if its slot time is not over.
  bool _stillToSee(DoctorState s, SlotDto slot, DateTime now) {
    final a = _matchingAppointment(s, slot);
    if (a?.status == 'IN_CONSULTATION') return !a!.joinBlocked;
    if (a != null && _stillOpen(a)) return true;
    return slot.end != null &&
        slot.end!.isAfter(now) &&
        (a == null ||
            (!a.isMissed && const ['CONFIRMED', 'WAITING'].contains(a.status)));
  }

  /// Not started yet, and it still can be: the room of a video visit stays
  /// open for an hour after the slot (edge cases 2027-01-01, EC-05).
  static bool _stillOpen(AppointmentDto a) =>
      a.canStart && a.isQueueActionable && !a.isMissed && !a.joinBlocked;

  /// A completed consultation, as Home counts it. While a booking's details
  /// are not loaded, its slot time decides.
  bool _seen(DoctorState s, SlotDto slot, DateTime now) {
    final a = _matchingAppointment(s, slot);
    return a == null
        ? slot.end != null && !slot.end!.isAfter(now)
        : a.status == 'COMPLETED';
  }

  AppointmentDto? _matchingAppointment(DoctorState s, SlotDto slot) {
    if (slot.appointmentId == null) return null;
    for (final a in s.queue.cast<AppointmentDto>()) {
      if (a.id == slot.appointmentId) return a;
    }
    return null;
  }

  ChatDto? _matchingChat(DoctorState s, SlotDto slot) {
    if (slot.appointmentId == null) return null;
    for (final x in s.chats.cast<ChatDto>()) {
      if (x.appointmentId == slot.appointmentId) return x;
    }
    return null;
  }

  void _showDay(DateTime day) {
    setState(() {
      selectedDate = day;
      picked = true;
    });
    unawaited(context.read<DoctorCubit>().refreshSlots(day: day));
  }

  /// The calendar, over every day a time can be opened on.
  Future<DateTime?> _askDay() async {
    final today = _calendarDate(kenyaTime(ServerClock.now()));
    final day = await showDatePicker(
        context: context,
        firstDate: today,
        lastDate: today.add(const Duration(days: _daysAhead)),
        currentDate: today,
        initialDate: selectedDate.isBefore(today) ? today : selectedDate);
    return day == null ? null : _calendarDate(day);
  }

  Future<void> _pickDay() async {
    final day = await _askDay();
    if (mounted && day != null) _showDay(day);
  }

  Future<void> createSlot() async {
    final cubit = context.read<DoctorCubit>();
    final now = kenyaTime(ServerClock.now());
    final date = await _askDay();
    if (!mounted || date == null) return;
    final startTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 2))));
    if (!mounted || startTime == null) return;
    final start = kenyaWallTime(
        date.year, date.month, date.day, startTime.hour, startTime.minute);
    final endTime = await showTimePicker(
        context: context,
        initialTime:
            TimeOfDay.fromDateTime(start.add(const Duration(minutes: 10))));
    if (!mounted || endTime == null) return;
    final end = kenyaWallTime(
        date.year, date.month, date.day, endTime.hour, endTime.minute);
    if (!start.isAfter(now) || !end.isAfter(start)) {
      showMessage(
          context, 'Choose a future date with an end time after start.');
      return;
    }
    setState(() => busy = true);
    try {
      await cubit.repo.createSlot(start, end);
      // Load the day the slot is on, which the page then shows (bug audit
      // Care L1: it loaded the day shown before, then switched to the new
      // day with the old day's slots).
      final day = _calendarDate(date);
      await cubit.refreshSlots(day: day);
      if (mounted) {
        setState(() => selectedDate = day);
      }
    } catch (e) {
      if (mounted) {
        showError(context, e, conflict: 'That time overlaps an existing slot.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// "⚡ Create 10-Min Slots" in the prototype has no dedicated bulk-create
  /// endpoint behind it — there is only POST /doctor/slots for one slot at a
  /// time. This reproduces the same real, sequential create for 6
  /// consecutive 10-minute slots from a chosen start, reporting exactly how
  /// many succeeded (e.g. an overlap conflict can fail one in the middle
  /// without silently claiming the whole batch worked).
  Future<void> createBulkSlots() async {
    final cubit = context.read<DoctorCubit>();
    final now = kenyaTime(ServerClock.now());
    final startTime = await showTimePicker(
        context: context,
        helpText: 'START OF FIRST 10-MIN SLOT',
        initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))));
    if (!mounted || startTime == null) return;
    final date = _calendarDate(selectedDate).isBefore(_calendarDate(now))
        ? DateTime(now.year, now.month, now.day)
        : selectedDate;
    var cursor = kenyaWallTime(
        date.year, date.month, date.day, startTime.hour, startTime.minute);
    setState(() => busy = true);
    var created = 0;
    String? lastError;
    try {
      for (var i = 0; i < 6; i++) {
        final end = cursor.add(const Duration(minutes: 10));
        try {
          await cubit.repo.createSlot(cursor, end);
          created++;
        } on ApiException catch (e) {
          lastError = e.userMessage;
        }
        cursor = end;
      }
      await cubit.refreshSlots(day: selectedDate);
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (!mounted) return;
    if (created < 6) {
      showMessage(
          context,
          'Created $created of 6 slots.'
          '${lastError != null ? ' ($lastError)' : ''}');
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Row(children: [
      // The message bar is dark in light mode and light in dark mode.
      SuccessTick(
          color: context.care.pick(CareDark.primaryText, CareDark.primary),
          size: 22),
      const SizedBox(width: 10),
      const Expanded(child: Text('Created 6 ten-minute slots.')),
    ])));
  }

  Future<void> cancelSlot(String id) async {
    final cubit = context.read<DoctorCubit>();
    setState(() => busy = true);
    try {
      await cubit.repo.cancelSlot(id);
      await cubit.refreshSlots(day: selectedDate);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> updateSlotStatus(String id, String status) async {
    final cubit = context.read<DoctorCubit>();
    setState(() => busy = true);
    try {
      await cubit.repo.updateSlotStatus(id, status);
      await cubit.refreshSlots(day: selectedDate);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

// ---------------------------------------------------------------------------
// Consultation Schedule, built to the product-owner references (2026-11-13):
// docs/design/afyamkononi-doctor-schedule-empty-reference.png and
// docs/design/afyamkononi-doctor-schedule-populated-reference.png.
// Colours are sampled from those images; the page, cards and unselected
// controls are frosted glass since 2026-12-24.
// ---------------------------------------------------------------------------

const _schGreen = Color(0xFF027E52);
const _schGreenDark = Color(0xFF006441);
const _schInk = Color(0xFF0D1B26);
const _schMuted = Color(0xFF4A5565);
const _schLink = Color(0xFF0A7040);
const _schAvailable = Color(0xFFFDEBB1);
const _schBooked = Color(0xFFCBE1FB);
const _schBlocked = Color(0xFFE7EEEE);

/// Dark counterparts of this file's own colours (light values unchanged).
extension on CareColors {
  Color get schGreenFill => pick(_schGreen, CareDark.primary);
  Color get schInk => pick(_schInk, CareDark.text);
  Color get schMuted => pick(_schMuted, CareDark.secondary);
  Color get schLink => pick(_schLink, CareDark.primaryText);
  Color get schAvailable => pick(_schAvailable, CareDark.available);
  Color get schBooked => pick(_schBooked, CareDark.booked);
  Color get schBlocked => pick(_schBlocked, CareDark.blocked);
}

/// Title block: "Consultation Schedule", its subtitle and the stethoscope
/// artwork extracted from the reference.
class _ScheduleTitle extends StatelessWidget {
  const _ScheduleTitle();
  @override
  Widget build(BuildContext context) => SizedBox(
      height: 84,
      child: Stack(children: [
        Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            child: Image.asset(
                context.care.illustration(
                    'assets/doctor/schedule_header_stethoscope.webp'),
                fit: BoxFit.fitHeight,
                excludeFromSemantics: true)),
        Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 92, 0),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Consultation Schedule',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 25,
                      height: 1.15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      color: context.care.schInk)),
              const SizedBox(height: 6),
              Text(
                  'Manage your live availability and calendar slots for patient consultations.',
                  maxLines: 2,
                  style: TextStyle(
                      fontSize: 13.5,
                      height: 1.3,
                      color: context.care.schMuted)),
            ])),
      ]));
}

/// "TODAY'S SCHEDULE" card. With nothing on today's calendar it reads
/// "0 Booked / Consultations" (empty reference); otherwise
/// "N Left To See (M Completed)" (populated reference).
class _ScheduleSummaryBanner extends StatelessWidget {
  const _ScheduleSummaryBanner(
      {required this.leftToday,
      required this.completedToday,
      required this.bookedToday,
      required this.busy,
      required this.onCreateSlots});
  final int leftToday, completedToday, bookedToday;
  final bool busy;
  final VoidCallback onCreateSlots;
  @override
  Widget build(BuildContext c) {
    final empty = leftToday == 0 && completedToday == 0;
    return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
        child: GlassCard(
            hero: true,
            radius: 18,
            padding: const EdgeInsets.fromLTRB(16, 13, 12, 13),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text("TODAY'S SCHEDULE",
                        style: TextStyle(
                            fontSize: 11,
                            letterSpacing: .6,
                            fontWeight: FontWeight.w800,
                            color: c.care
                                .pick(const Color(0xFF3E4252), CareDark.body))),
                    const SizedBox(height: 4),
                    if (empty) ...[
                      Text('$bookedToday Booked',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 22,
                              height: 1.1,
                              fontWeight: FontWeight.w800,
                              color: c.care.schInk)),
                      const SizedBox(height: 2),
                      Text('Consultations',
                          style: TextStyle(
                              fontSize: 14.5, color: c.care.schMuted)),
                    ] else
                      // "(N Completed)" drops under the count when the
                      // phone is too narrow for both on one line.
                      Wrap(
                          crossAxisAlignment: WrapCrossAlignment.end,
                          spacing: 8,
                          children: [
                            // The whole line changes with the count, so it
                            // stays one text that can wrap.
                            Appear(
                                key: ValueKey(leftToday),
                                always: true,
                                child: Text('$leftToday Left To See',
                                    style: TextStyle(
                                        fontSize: 20,
                                        height: 1.15,
                                        fontWeight: FontWeight.w800,
                                        color: c.care.schInk))),
                            Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text('($completedToday Completed)',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: c.care.schMuted))),
                          ]),
                  ])),
              const SizedBox(width: 8),
              FilledButton.icon(
                  onPressed: busy ? null : onCreateSlots,
                  style: FilledButton.styleFrom(
                      backgroundColor: c.care.schGreenFill,
                      foregroundColor: Colors.white,
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minimumSize: const Size(0, 38),
                      textStyle: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700)),
                  icon: const Icon(Icons.bolt,
                      size: 17, color: Color(0xFFF0D330)),
                  label: const Text('Create 10-Min Slots')),
            ])));
  }
}

/// How far ahead a time can be opened.
const _daysAhead = 90;

/// The day shown, and the way to one further ahead: the peer schedule's pill.
class _DayButton extends StatelessWidget {
  const _DayButton({required this.day, required this.onTap});
  final DateTime day;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
      container: true,
      button: true,
      label: 'Pick a date',
      child: Pressable(
          child: Material(
              color: context.glass.capsule,
              shape: StadiumBorder(
                  side: BorderSide(color: context.glass.capsuleLine)),
              child: InkWell(
                  key: const ValueKey('schedule-date'),
                  customBorder: const StadiumBorder(),
                  onTap: onTap,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.calendar_month_outlined,
                            size: 18, color: context.care.schInk),
                        const SizedBox(width: 6),
                        Text('${day.day} ${_monthNames[day.month - 1]}',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: context.care.schInk)),
                      ]))))));
}

/// Today and the next five days, filling the width (both references); every
/// later day a time can be opened on is a swipe away (edge cases 2027-01-01,
/// EC-23: a time opened for next week could not be seen again).
class _DateSlider extends StatefulWidget {
  const _DateSlider({required this.selected, required this.onSelected});
  final DateTime selected;
  final ValueChanged<DateTime> onSelected;
  @override
  State<_DateSlider> createState() => _DateSliderState();
}

class _DateSliderState extends State<_DateSlider> {
  static const _days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  static const _gap = 8.0;
  final _scroll = ScrollController();
  double _step = 0;

  @override
  void didUpdateWidget(_DateSlider old) {
    super.didUpdateWidget(old);
    if (_sameDate(old.selected, widget.selected)) return;
    // Picked in the calendar: bring it into view. A tapped one is there.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final today = _calendarDate(kenyaTime(ServerClock.now()));
      final at = widget.selected.difference(today).inDays * _step;
      final position = _scroll.position;
      if (at >= position.pixels - 1 &&
          at + _step <= position.pixels + position.viewportDimension) {
        return;
      }
      final to = (at - 2 * _step).clamp(0.0, position.maxScrollExtent);
      if (motionOff(context)) return _scroll.jumpTo(to);
      _scroll.animateTo(to,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final today = _calendarDate(kenyaTime(ServerClock.now()));
    return LayoutBuilder(builder: (c, box) {
      final width = (box.maxWidth - 2 * 14 - 5 * _gap) / 6;
      _step = width + _gap;
      return SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(children: [
            for (var i = 0; i <= _daysAhead; i++) ...[
              if (i > 0) const SizedBox(width: _gap),
              SizedBox(
                  width: width,
                  child: _chip(c, today.add(Duration(days: i)), i)),
            ]
          ]));
    });
  }

  Widget _chip(BuildContext context, DateTime d, int i) {
    final on = _sameDate(d, widget.selected);
    final ink = on
        ? Colors.white
        : context.care.pick(const Color(0xFF415263), CareDark.secondary);
    final thisMonth = d.month == kenyaTime(ServerClock.now()).month;
    return Pressable(
        child: InkWell(
            onTap: () => widget.onSelected(d),
            borderRadius: BorderRadius.circular(16),
            child: AnimatedContainer(
                duration: _schSelect(context),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 9),
                decoration: BoxDecoration(
                    color:
                        on ? context.care.schGreenFill : context.glass.capsule,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                        color: on
                            ? context.care.schGreenFill
                            : context.glass.capsuleLine)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(i == 0 ? 'Today' : _days[d.weekday % 7],
                      style: TextStyle(fontSize: 12, color: ink)),
                  const SizedBox(height: 2),
                  Text('${d.day}',
                      style: TextStyle(
                          fontSize: 20,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          color: on ? Colors.white : context.care.schInk)),
                  const SizedBox(height: 3),
                  // Marks today, as in both references; a day in another month
                  // says which, in the space below without growing the tile.
                  SizedBox(
                      height: 5,
                      child: thisMonth
                          ? Container(
                              width: 5,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: i != 0
                                      ? Colors.transparent
                                      : on
                                          ? context.care.surface
                                          : context.care.primaryInk))
                          : OverflowBox(
                              maxHeight: 18,
                              child: Text(_monthNames[d.month - 1],
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      height: 1,
                                      fontWeight: FontWeight.w600,
                                      color: ink)))),
                ]))));
  }
}

/// How long a date tile or filter takes to turn green.
Duration _schSelect(BuildContext context) =>
    Duration(milliseconds: motionOff(context) ? 0 : 200);

class _SchedulePill extends StatelessWidget {
  const _SchedulePill(this.label, this.selected, this.onTap);
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
          duration: _schSelect(context),
          curve: Curves.easeOutCubic,
          height: 34,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
              color:
                  selected ? context.care.schGreenFill : context.glass.capsule,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                  color: selected
                      ? context.care.schGreenFill
                      : context.glass.capsuleLine)),
          child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? Colors.white
                          : context.care.pick(
                              const Color(0xFF29494D), CareDark.body))))));
}

class _SlotLegend extends StatelessWidget {
  const _SlotLegend(this.label, this.color);
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: context.care.muted))),
        const SizedBox(width: 8),
        Text(label,
            style: TextStyle(
                fontSize: 13,
                color: context.care
                    .pick(const Color(0xFF495565), CareDark.secondary)))
      ]);
}

/// Empty state from the empty reference: illustration, message, Add Slot.
class _ScheduleEmptyCard extends StatelessWidget {
  const _ScheduleEmptyCard({required this.busy, required this.onAddSlot});
  final bool busy;
  final VoidCallback onAddSlot;
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 20),
      child: GlassCard(
          radius: 18,
          padding: const EdgeInsets.all(18),
          child: Column(children: [
            Image.asset(
                context.care.illustration(
                    'assets/doctor/schedule_empty_illustration.webp'),
                height: 150,
                fit: BoxFit.contain,
                excludeFromSemantics: true),
            const SizedBox(height: 14),
            Text('No consultations scheduled yet',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: context.care.schInk)),
            const SizedBox(height: 6),
            Text(
                'Create new time slots or wait for patient bookings to appear here.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 14, height: 1.35, color: context.care.schMuted)),
            const SizedBox(height: 16),
            FilledButton.icon(
                onPressed: busy ? null : onAddSlot,
                style: FilledButton.styleFrom(
                    backgroundColor: context.care.schGreenFill,
                    shape: const StadiumBorder(),
                    minimumSize: const Size(176, 44),
                    textStyle: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 15,
                        fontWeight: FontWeight.w700)),
                icon: const Icon(Icons.add, size: 20),
                label: const Text('Add Slot')),
          ])));
}

class _ScheduleSlotCard extends StatelessWidget {
  const _ScheduleSlotCard(
      {required this.slot,
      required this.busy,
      required this.onCancel,
      required this.onBlock,
      required this.onUnblock,
      this.appointment,
      this.chat});
  final SlotDto slot;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onBlock;
  final VoidCallback onUnblock;
  final AppointmentDto? appointment;
  final ChatDto? chat;

  String get _range {
    final s = slot.start, e = slot.end;
    if (s == null || e == null) return 'Time unavailable';
    return '${_shortTime(kenyaTime(s).toIso8601String())} – '
        '${_shortTime(kenyaTime(e).toIso8601String())}';
  }

  @override
  Widget build(BuildContext c) {
    final now = kenyaTime(ServerClock.now());
    final blocked = slot.status == 'BLOCKED';
    final booked = slot.status == 'BOOKED';
    // One that runs over its slot time is still in progress.
    final live = booked &&
        (appointment?.status == 'IN_CONSULTATION' ||
            slot.start != null &&
                slot.end != null &&
                now.isAfter(slot.start!) &&
                now.isBefore(slot.end!));
    final past = slot.end != null && !slot.end!.isAfter(now);
    final late = booked &&
        past &&
        !live &&
        appointment != null &&
        _ScheduleState._stillOpen(appointment!);
    // Only the server says "completed". Without the visit's details its slot
    // time decides.
    final done = booked &&
        !live &&
        (appointment == null ? past : appointment!.status == 'COMPLETED');
    final notHeld = booked && past && !live && !late && !done;
    // Recorded as missed by the server: never shown as "Completed".
    final missed = booked && appointment?.isMissed == true;
    // (label, icon, accent, row tint, pill bg, pill text)
    final (label, icon, accent, tint, pillBg, pillText) = blocked
        ? (
            'Blocked',
            Icons.block,
            const Color(0xFF9CA3AF),
            c.care.pick(const Color(0xFFF5F7F7), CareDark.subtle),
            c.care.schBlocked,
            c.care.pick(const Color(0xFF5B656B), CareDark.secondary)
          )
        : !booked
            ? (
                // Named as in the legend; the body line says it is open
                // on the patient booking calendar.
                slot.bookable ? 'Available' : 'Past opening',
                Icons.event_available_outlined,
                const Color(0xFFF5B83D),
                c.care.pick(const Color(0xFFFFFBEF), CareDark.warningContainer),
                c.care.pick(const Color(0xFFFEF3C7), CareDark.warningContainer),
                c.care.pick(const Color(0xFFB45309), CareDark.onWarning)
              )
            : missed || notHeld
                ? (
                    missed ? 'Missed' : 'Not held',
                    Icons.event_busy_outlined,
                    const Color(0xFFF87171),
                    c.care.pick(const Color(0xFFFEF6F6), CareDark.subtle),
                    c.care.roseLight,
                    c.care.danger
                  )
                : done
                    ? (
                        'Completed',
                        Icons.check_circle,
                        const Color(0xFF22C052),
                        c.care.pick(const Color(0xFFF0FBF7), CareDark.subtle),
                        c.care
                            .pick(const Color(0xFFD0FCD6), CareDark.highlight),
                        c.care
                            .pick(const Color(0xFF0B7A35), CareDark.primaryText)
                      )
                    : late
                        ? (
                            'Not started',
                            Icons.running_with_errors,
                            const Color(0xFFF5B83D),
                            c.care.pick(const Color(0xFFFFFBEF),
                                CareDark.warningContainer),
                            c.care.pick(const Color(0xFFFEF3C7),
                                CareDark.warningContainer),
                            c.care.pick(
                                const Color(0xFFB45309), CareDark.onWarning)
                          )
                        : live
                            ? (
                                'In Progress',
                                Icons.videocam,
                                const Color(0xFF22C052),
                                c.care.pick(
                                    const Color(0xFFF0FBF7), CareDark.subtle),
                                c.care.pick(const Color(0xFFD0FCD6),
                                    CareDark.highlight),
                                c.care.pick(const Color(0xFF0B7A35),
                                    CareDark.primaryText)
                              )
                            : (
                                'Upcoming',
                                Icons.calendar_month_outlined,
                                const Color(0xFF5CA7FD),
                                c.care.pick(
                                    const Color(0xFFF4F9FE), CareDark.subtle),
                                c.care.pick(const Color(0xFFD9EBFE),
                                    CareDark.infoContainer),
                                // Light blue on the dark pill (was 2.4:1; bug audit
                                // Care L4).
                                c.care.pick(
                                    const Color(0xFF1D4ED8), CareDark.onInfo)
                              );
    final minutes = slot.start != null && slot.end != null
        ? slot.end!.difference(slot.start!).inMinutes
        : null;
    return GlassCard(
        radius: 18,
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Time row with the coloured accent bar.
          Container(
              height: 40,
              decoration: BoxDecoration(
                  color: tint, borderRadius: BorderRadius.circular(14)),
              child: Row(children: [
                Container(
                    width: 3.5,
                    height: 28,
                    decoration: BoxDecoration(
                        color: accent, borderRadius: BorderRadius.circular(4))),
                const SizedBox(width: 11),
                // Time and length take the space left of the status pill,
                // which stays pinned right as in the reference.
                Expanded(
                    child: Row(children: [
                  Icon(Icons.schedule,
                      size: 18,
                      color: c.care
                          .pick(const Color(0xFF0B6D3E), CareDark.primaryText)),
                  const SizedBox(width: 8),
                  // Scales down rather than cutting the time off.
                  Flexible(
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(_range,
                              maxLines: 1,
                              style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: c.care.schInk)))),
                  if (minutes != null) ...[
                    Container(
                        width: 1,
                        height: 18,
                        margin: const EdgeInsets.symmetric(horizontal: 7),
                        color: c.care
                            .pick(const Color(0xFFCBD5D1), CareDark.border)),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                            color: c.care.pick(
                                const Color(0xFFDDF0E2), CareDark.highlight),
                            borderRadius: BorderRadius.circular(10)),
                        child: Text('${minutes}m',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: c.care.schInk))),
                  ],
                ])),
                const SizedBox(width: 6),
                Container(
                    margin: const EdgeInsets.only(right: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                        color: pillBg, borderRadius: BorderRadius.circular(14)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(icon,
                          size: 15,
                          color: label == 'Completed'
                              ? c.care.pick(
                                  const Color(0xFF0BB63C), CareDark.primaryText)
                              : pillText),
                      const SizedBox(width: 5),
                      Text(label,
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pillText)),
                    ])),
              ])),
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: booked
                  ? _bookedBody(c)
                  : blocked
                      ? _blockedBody(c)
                      : _openBody(c)),
        ]));
  }

  Widget _bookedBody(BuildContext c) {
    final a = appointment;
    final name = slot.patientName ?? 'Patient';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(
          onTap: a == null
              ? null
              : () => Navigator.push(
                  c,
                  MaterialPageRoute(
                      builder: (_) => ConsultationPage(appointment: a))),
          borderRadius: BorderRadius.circular(12),
          child: Row(children: [
            Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          c.care.pick(
                              const Color(0xFFE6FDEE), CareDark.highlight),
                          c.care
                              .pick(const Color(0xFFCBF5DD), CareDark.highlight)
                        ]),
                    borderRadius: BorderRadius.circular(11)),
                child: Text(_personInitials(name),
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: c.care.pick(
                            const Color(0xFF0A5B35), CareDark.primaryText)))),
            Container(
                width: 1,
                height: 26,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                color: c.glass.cardLine),
            Expanded(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: c.care.schInk))),
            if (a != null)
              Icon(Icons.chevron_right,
                  size: 24,
                  color:
                      c.care.pick(const Color(0xFF60676D), CareDark.secondary)),
          ])),
      const SizedBox(height: 10),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.lock_outline,
                size: 16,
                color:
                    c.care.pick(const Color(0xFF5B656B), CareDark.secondary))),
        const SizedBox(width: 8),
        Expanded(
            child: Text(
                'Booked — cannot be self-cancelled. Contact patient support to reschedule.',
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: c.care
                        .pick(const Color(0xFF5B656B), CareDark.secondary)))),
      ]),
      const SizedBox(height: 10),
      Divider(height: 1, color: c.glass.cardLine),
      const SizedBox(height: 10),
      if (a != null)
        _SlotConsultationActions(appointment: a)
      else
        Text('Refresh appointments to load consultation details.',
            style: TextStyle(fontSize: 12.5, color: c.care.schMuted)),
    ]);
  }

  Widget _blockedBody(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Blocked — unavailable for patient booking',
            style: TextStyle(
                fontSize: 13,
                color: context.care
                    .pick(const Color(0xFF5B656B), CareDark.secondary))),
        const SizedBox(height: 10),
        OutlinedButton(
            onPressed: busy ? null : onUnblock,
            style: OutlinedButton.styleFrom(
                foregroundColor: context.care.primaryInk,
                side: BorderSide(color: context.care.primaryInk),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                minimumSize: const Size(0, 42)),
            child: const Text('Unblock Slot')),
      ]);

  Widget _openBody(BuildContext c) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('10-minute slot open on the patient booking calendar',
            style: TextStyle(
                fontSize: 13,
                color:
                    c.care.pick(const Color(0xFF5B656B), CareDark.secondary))),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: OutlinedButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final confirmed = await showDialog<bool>(
                              context: c,
                              builder: (dialogContext) => AlertDialog(
                                      title: const Text('Cancel this slot?'),
                                      content: Text(
                                          'This removes the open ${_timeRange(slot.start, slot.end)} slot from the patient booking calendar. This cannot be undone.'),
                                      actions: [
                                        TextButton(
                                            onPressed: () => Navigator.pop(
                                                dialogContext, false),
                                            child: const Text('Keep slot')),
                                        HoldToConfirm(
                                            label: 'Hold to cancel slot',
                                            danger: true,
                                            onConfirmed: () => Navigator.pop(
                                                dialogContext, true)),
                                      ]));
                          if (confirmed == true) onCancel();
                        },
                  style: OutlinedButton.styleFrom(
                      foregroundColor: c.care.danger,
                      side: const BorderSide(color: Color(0xFFF3C7C7)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      minimumSize: const Size(0, 42)),
                  child: const Text('Cancel Slot ✕'))),
          const SizedBox(width: 10),
          Expanded(
              child: OutlinedButton(
                  onPressed: busy ? null : onBlock,
                  style: OutlinedButton.styleFrom(
                      foregroundColor: c.care
                          .pick(const Color(0xFF5B656B), CareDark.secondary),
                      side: BorderSide(color: c.glass.capsuleLine),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      minimumSize: const Size(0, 42)),
                  child: const Text('Block'))),
        ]),
      ]);
}

/// The booked-slot actions of the populated reference. Same behaviour as
/// [ConsultationActions]: start (video or chat) and Write prescription while
/// the consultation can start; afterwards Follow-up messages and the
/// consultation history.
class _SlotConsultationActions extends StatefulWidget {
  const _SlotConsultationActions({required this.appointment});
  final AppointmentDto appointment;
  @override
  State<_SlotConsultationActions> createState() =>
      _SlotConsultationActionsState();
}

class _SlotConsultationActionsState extends State<_SlotConsultationActions> {
  bool busy = false;

  Future<void> openChat() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final chat = await context
          .read<DoctorCubit>()
          .repo
          .conversationForAppointment(widget.appointment);
      if (mounted) {
        await Navigator.push(context,
            MaterialPageRoute(builder: (_) => ChatThreadPage(chat: chat)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _link(IconData icon, String label, VoidCallback? onTap) => InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 19, color: context.care.schLink),
            const SizedBox(width: 7),
            Flexible(
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label,
                        maxLines: 1,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: context.care.schLink)))),
          ])));

  @override
  Widget build(BuildContext context) {
    final a = widget.appointment;
    if (a.canStart) {
      return Row(children: [
        Expanded(
            flex: 11,
            child: FilledButton.icon(
                onPressed: busy || !a.isQueueActionable || a.joinBlocked
                    ? null
                    : a.isChat
                        ? openChat
                        : () => _callScreenGuard.push(
                            context, (_) => AgoraPage(appointmentId: a.id)),
                style: FilledButton.styleFrom(
                    backgroundColor: _schGreenDark,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    minimumSize: const Size(0, 46),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 14,
                        fontWeight: FontWeight.w700)),
                icon: Icon(
                    a.isChat ? Icons.chat_outlined : Icons.videocam_outlined,
                    size: 20),
                label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(busy
                        ? 'Opening consultation...'
                        : (a.joinLockedLabel ?? a.startLabel))))),
        const SizedBox(width: 10),
        Expanded(
            flex: 8,
            child: OutlinedButton.icon(
                // Prescribing opens once the consultation has started.
                onPressed: rxDispatchAllowed(a)
                    ? () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => ScannerPage(initialAppointment: a)))
                    : null,
                style: OutlinedButton.styleFrom(
                    foregroundColor: context.care
                        .pick(const Color(0xFF0A5B35), CareDark.primaryText),
                    backgroundColor: context.glass.capsule,
                    side: BorderSide(color: context.glass.capsuleLine),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    minimumSize: const Size(0, 46),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 14,
                        fontWeight: FontWeight.w700)),
                icon: const Icon(Icons.description_outlined, size: 19),
                label: const FittedBox(
                    fit: BoxFit.scaleDown, child: Text('Write prescription')))),
      ]);
    }
    final followUp = a.modality == 'VIDEO' && a.conversationId != null;
    final chatHistory = a.isChat && a.conversationId != null;
    final links = <Widget>[
      if (followUp)
        _link(Icons.chat_bubble_outline, 'Follow-up messages',
            busy ? null : openChat),
      _link(
          Icons.history,
          'View consultation history',
          busy
              ? null
              : chatHistory
                  ? openChat
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => HistoryPage(appointmentId: a.id)))),
    ];
    return Row(children: [
      for (var i = 0; i < links.length; i++) ...[
        if (i > 0)
          Container(
              width: 1,
              height: 26,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: context.glass.cardLine),
        Expanded(
            flex: links.length == 2 && i == 1 ? 6 : 5,
            child: Center(child: links[i])),
      ]
    ]);
  }
}

const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec'
];

String _mediumDateTime(String? iso) {
  final parsed = DateTime.tryParse(iso ?? '');
  final t = parsed == null ? null : kenyaTime(parsed);
  if (t == null) return 'Date unavailable';
  return '${_monthNames[t.month - 1]} ${t.day} · ${_shortTime(t.toIso8601String())}';
}

List<(Color, Color)> _avatarPalette(BuildContext context) => [
      (
        context.care.pick(const Color(0xFFFEE2E2), CareDark.dangerContainer),
        context.care.pick(const Color(0xFFDC2626), CareDark.onDanger)
      ),
      (
        context.care.pick(const Color(0xFFF3E8FF), CareDark.purpleContainer),
        context.care.pick(const Color(0xFF7E22CE), CareDark.onPurple)
      ),
      (
        context.care.pick(const Color(0xFFFEF3C7), CareDark.warningContainer),
        context.care.pick(const Color(0xFFB45309), CareDark.onWarning)
      ),
      (
        context.care.pick(const Color(0xFFECFDF5), CareDark.highlight),
        context.care.pick(const Color(0xFF059669), CareDark.primaryText)
      ),
      (
        context.care.pick(const Color(0xFFEFF6FF), CareDark.infoContainer),
        context.care.pick(const Color(0xFF2563EB), CareDark.onInfo)
      ),
    ];
(Color, Color) _avatarColors(BuildContext context, String seed) {
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  final palette = _avatarPalette(context);
  return palette[hash % palette.length];
}

String _personInitials(String name) {
  final parts = name.trim().split(RegExp(r'\s+'));
  final initials = parts
      .where((p) => p.isNotEmpty)
      .take(2)
      .map((p) => p[0])
      .join()
      .toUpperCase();
  return initials.isEmpty ? '?' : initials;
}

String _shortTime(String? iso) {
  final parsed = DateTime.tryParse(iso ?? '');
  final time = parsed == null ? null : kenyaTime(parsed);
  if (time == null) return '—';
  final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  return '$hour:${time.minute.toString().padLeft(2, '0')} ${time.hour >= 12 ? 'PM' : 'AM'}';
}
