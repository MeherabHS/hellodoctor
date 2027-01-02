// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/widgets/appear.dart';
import '../../../core/widgets/stale_note.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/keep_fresh.dart';
import '../../../l10n/app_localizations.dart';
import '../home/brand_header.dart';
import '../modules/afya_module_widgets.dart';
import '../modules/patient_modules.dart';
import 'facility_details_page.dart';
import 'facility_models.dart';
import 'facility_repository.dart';
import 'facility_widgets.dart';

/// Facility Services directory (reference: left and middle panels of
/// `docs/design/facilities/facility-services-flow.png`). Lists only facilities
/// an Admin has published. No location is requested or used (product owner,
/// 2026-11-13: no Nearby filter); each facility's Get Directions opens the
/// Admin's Google Maps link.
class FacilityDirectoryPage extends StatefulWidget {
  const FacilityDirectoryPage(
      {super.key, required this.repo, required this.nav, this.appHeader});
  final FacilityRepository repo;
  final PatientShellNav nav;
  final AppHeaderDeps? appHeader;
  @override
  State<FacilityDirectoryPage> createState() => _FacilityDirectoryPageState();
}

class _FacilityDirectoryPageState extends State<FacilityDirectoryPage> {
  final _scroll = ScrollController();
  final _searchController = TextEditingController();
  Timer? _debounce, _statusTimer;
  var _filter = const FacilityFilter();
  final _items = <FacilityDto>[];
  int? _nextOffset;
  bool _loading = false, _failed = false, _loaded = false, _loadingMore = false;

  /// The server gave no answer: what is listed is kept on the phone.
  bool _saved = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) _loadMore();
    });
    _openSaved();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _statusTimer?.cancel();
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Brings the open list up to date where it is: a facility that was added,
  /// changed or taken off, and the opening status, which the server computes.
  Future<void> _refresh() async {
    if (_loading || _loadingMore) return;
    if (!_loaded || _failed) return _reload(quiet: _loaded);
    final generation = _generation;
    try {
      final fresh = <FacilityDto>[];
      int? next = 0;
      do {
        final page = await widget.repo.list(_filter, offset: next!);
        if (page.saved) return; // no answer: nothing changes
        fresh.addAll(page.items);
        next = page.nextOffset;
      } while (next != null && fresh.length < _items.length);
      // Another filter or the next page was asked for meanwhile.
      if (!mounted || generation != _generation || _loadingMore) return;
      setState(() {
        _items
          ..clear()
          ..addAll(fresh);
        _nextOffset = next;
        _saved = false;
      });
      _scheduleStatusRefresh();
    } catch (_) {/* the next time */}
  }

  /// The facilities as last seen, at once, and then their present state.
  void _openSaved() {
    final saved = widget.repo.saved(_filter);
    if (saved != null) {
      _items.addAll(saved.items);
      _loaded = true;
    }
    _reload(quiet: saved != null);
  }

  Future<void> _reload({bool quiet = false}) async {
    final generation = ++_generation;
    setState(() {
      _failed = false;
      if (!quiet) _loading = true;
    });
    try {
      final page = await widget.repo.list(_filter);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _nextOffset = page.nextOffset;
        _loaded = true;
        _saved = page.saved;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _failed = true;
        // A new filter or search that failed must not leave the previous
        // results looking like its answer (bug audit F21).
        if (!quiet) {
          _items.clear();
          _nextOffset = null;
        }
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        _scheduleStatusRefresh();
      }
    }
  }

  Future<void> _loadMore() async {
    final offset = _nextOffset;
    if (offset == null || _loadingMore || _loading) return;
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.repo.list(_filter, offset: offset);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(page.items);
        _nextOffset = page.nextOffset;
        _saved = page.saved;
      });
    } catch (_) {
      // The list stays usable; scrolling again retries.
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// Re-fetch when the earliest listed opening or closing time passes, so an
  /// open screen does not keep showing a stale "Open".
  void _scheduleStatusRefresh() {
    _statusTimer?.cancel();
    final now = DateTime.now().toUtc();
    final next = _items
        .map((f) => f.statusNow.nextChangeAt)
        .whereType<DateTime>()
        .where((t) => t.isAfter(now))
        .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
    if (next == null) return;
    var wait = next.difference(now) + const Duration(seconds: 5);
    if (wait > const Duration(hours: 1)) wait = const Duration(hours: 1);
    _statusTimer = Timer(wait, () {
      if (mounted) _reload(quiet: true);
    });
  }

  void _setFilter(FacilityFilter next) {
    _filter = next;
    final saved = widget.repo.saved(next);
    if (saved != null) {
      setState(() {
        _items
          ..clear()
          ..addAll(saved.items);
        _nextOffset = null;
      });
    }
    _reload(quiet: saved != null);
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _setFilter(_filter.copyWith(search: value));
    });
  }

  void _open(FacilityDto f) => Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FacilityDetailsPage(
          facility: f, repo: widget.repo, nav: widget.nav)));

  Widget _chip(String label, bool on, VoidCallback onTap, {IconData? icon}) =>
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Semantics(
          button: true,
          selected: on,
          child: Material(
            color: on ? FacColors.chipOn : Colors.white,
            shape: StadiumBorder(
                side: BorderSide(
                    color: on ? FacColors.chipOn : FacColors.divider)),
            elevation: on ? 0 : 1,
            shadowColor: const Color(0x22000000),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[
                    Icon(icon,
                        size: 16, color: on ? Colors.white : FacColors.ink),
                    const SizedBox(width: 4),
                  ],
                  Text(label,
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: on ? Colors.white : FacColors.ink)),
                ]),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AfyaModuleScaffold(
      title: l.facilitiesTitle,
      nav: widget.nav,
      appHeader: widget.appHeader,
      builder: (context) => KeepFresh(
          refresh: _refresh,
          child: RefreshIndicator(
            onRefresh: () => _reload(quiet: true),
            child: ListView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: clearBottomBar(
                  context, const EdgeInsets.fromLTRB(20, 0, 20, 24)),
              children: appearAll([
                Text(l.facilitiesSubtitle,
                    style: const TextStyle(
                        fontSize: 14, height: 1.4, color: FacColors.body)),
                const SizedBox(height: 14),
                TextField(
                  controller: _searchController,
                  onChanged: _onSearch,
                  textInputAction: TextInputAction.search,
                  maxLength: 100,
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: l.facilitiesSearchHint,
                    prefixIcon: const Icon(Icons.search_rounded),
                    filled: true,
                    fillColor: FacColors.field,
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(28),
                        borderSide: BorderSide.none),
                  ),
                ),
                const SizedBox(height: 14),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    _chip(
                        l.facilitiesChipTesting,
                        _filter.testing,
                        () => _setFilter(
                            _filter.copyWith(testing: !_filter.testing))),
                    _chip(
                        l.facilitiesChipPrepArt,
                        _filter.prepArt,
                        () => _setFilter(
                            _filter.copyWith(prepArt: !_filter.prepArt))),
                    _chip(
                        l.facilitiesChipYouth,
                        _filter.youthFriendly,
                        () => _setFilter(_filter.copyWith(
                            youthFriendly: !_filter.youthFriendly))),
                  ]),
                ),
                const SizedBox(height: 8),
                if (_loading && _items.isEmpty)
                  for (var i = 0; i < 3; i++) const _SkeletonRow()
                else if (_failed && _items.isEmpty)
                  _ErrorPanel(onRetry: _reload)
                else if (_items.isEmpty)
                  FacilityEmptyState(filtered: _filter.isFiltered)
                else ...[
                  // A refresh failed: the list is the last one that loaded.
                  if (_failed || _saved)
                    Padding(
                      key: const ValueKey('facilities-stale'),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: StaleNote(
                          saved: _saved && !_failed,
                          error: l.facilitiesLoadError,
                          onRetry: () => _reload(quiet: true)),
                    ),
                  for (final f in _items)
                    FacilityCard(
                        facility: f, repo: widget.repo, onOpen: () => _open(f)),
                  if (_loadingMore)
                    const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator())),
                ],
                const SizedBox(height: 16),
              ]),
            ),
          )),
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow();
  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: const Color(0xFFEDF1F4),
            borderRadius: BorderRadius.circular(6)));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(children: [
        bar(92, 82),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            bar(160, 14),
            const SizedBox(height: 8),
            bar(110, 12),
            const SizedBox(height: 8),
            bar(130, 12),
          ]),
        ),
      ]),
    );
  }
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(children: [
        const Icon(Icons.wifi_off_rounded, size: 36, color: FacColors.muted),
        const SizedBox(height: 10),
        Text(l.facilitiesLoadError,
            textAlign: TextAlign.center,
            style: const TextStyle(color: FacColors.body)),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: onRetry, child: Text(l.facilitiesRetry)),
      ]),
    );
  }
}
