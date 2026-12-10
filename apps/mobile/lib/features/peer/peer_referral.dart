// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import 'peer_repository.dart';
import 'peer_ui.dart';

/// "Today, 10:00 AM" / "Tomorrow, 2:00 PM" / "Wed 27 Nov".
String referralNextAvailable(DateTime? t, {DateTime? now}) {
  if (t == null) return 'No open times yet';
  final day = peerDayLabel(t, now: now);
  return day == 'Today' || day == 'Tomorrow' ? '$day, ${peerTime(t)}' : day;
}

String referralDoctorPhotoPath(String doctorId) => '/doctors/$doctorId/photo';

/// Doctor referral from the peer chat (product owner board "Peer Navigator
/// Doctor Referral Workflow", 2026-12-04): 1 select a doctor, 2 write the
/// reason, 3 confirm and send. One route with three steps, so the sent
/// referral message pops straight back to the chat.
class PeerReferralFlow extends StatefulWidget {
  const PeerReferralFlow(
      {super.key,
      required this.repo,
      required this.chatId,
      required this.patientName});
  final PeerRepository repo;
  final String chatId, patientName;
  @override
  State<PeerReferralFlow> createState() => _PeerReferralFlowState();
}

class _PeerReferralFlowState extends State<PeerReferralFlow> {
  int _step = 0;
  final _search = TextEditingController();
  final _reason = TextEditingController();
  List<ReferralDoctor>? _doctors;
  String? _error, _specialty;
  ReferralDoctor? _doctor;
  bool _sending = false;

  static const _maxReason = 250, _minReason = 10;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final doctors = await widget.repo.referralDoctors(search: _search.text);
      if (mounted) {
        setState(() {
          _doctors = doctors;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = peerErrorText(e));
    }
  }

  Future<void> _send() async {
    final doctor = _doctor;
    if (doctor == null || _sending) return;
    setState(() => _sending = true);
    try {
      final message =
          await widget.repo.refer(widget.chatId, doctor.id, _reason.text);
      if (!mounted) return;
      Navigator.of(context).pop(message);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _back() {
    if (_step == 0) {
      Navigator.of(context).pop();
    } else {
      setState(() => _step--);
    }
  }

  @override
  Widget build(BuildContext context) {
    final titles = [
      'Refer to a Doctor',
      'Referral Details',
      'Confirm Referral'
    ];
    return PopScope(
        canPop: _step == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
                child: Column(children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
                  child: Row(children: [
                    IconButton(
                        key: const ValueKey('referral-back'),
                        tooltip: 'Back',
                        onPressed: _back,
                        icon: const Icon(Icons.arrow_back_rounded,
                            color: PeerTokens.navy)),
                    const SizedBox(width: 6),
                    Expanded(
                        child: Text(titles[_step],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                                color: PeerTokens.navy))),
                  ])),
              Expanded(
                  child: switch (_step) {
                0 => _selectStep(),
                1 => _reasonStep(),
                _ => _confirmStep(),
              }),
              Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: SizedBox(
                      width: double.infinity,
                      child: switch (_step) {
                        0 => PeerPrimaryButton(
                            key: const ValueKey('referral-continue'),
                            label: 'Continue',
                            onPressed: _doctor == null
                                ? null
                                : () => setState(() => _step = 1)),
                        1 => PeerPrimaryButton(
                            key: const ValueKey('referral-review'),
                            label: 'Review & Send',
                            onPressed: _reason.text.trim().length < _minReason
                                ? null
                                : () => setState(() => _step = 2)),
                        _ => PeerPrimaryButton(
                            key: const ValueKey('referral-send'),
                            label: 'Send Referral',
                            icon: Icons.send_rounded,
                            busy: _sending,
                            onPressed: _send),
                      })),
            ]))));
  }

  // 1. Select a doctor ------------------------------------------------------
  Widget _selectStep() {
    final doctors = _doctors;
    final specialties = <String>{
      for (final d in doctors ?? const <ReferralDoctor>[]) d.specialty
    }.where((s) => s.isNotEmpty).toList()
      ..sort();
    final shown = (doctors ?? const <ReferralDoctor>[])
        .where((d) => _specialty == null || d.specialty == _specialty)
        .toList();
    return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        children: [
          TextField(
              key: const ValueKey('referral-search'),
              controller: _search,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              onChanged: (v) {
                if (v.isEmpty) _load();
              },
              decoration: InputDecoration(
                  hintText: 'Search doctor (name or specialty)',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: const BorderSide(color: PeerTokens.line)),
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: const BorderSide(color: PeerTokens.line)))),
          const SizedBox(height: 14),
          SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _chip('All Doctors', _specialty == null,
                    () => setState(() => _specialty = null)),
                for (final s in specialties)
                  _chip(
                      s, _specialty == s, () => setState(() => _specialty = s)),
              ])),
          const SizedBox(height: 14),
          if (_error != null && doctors == null)
            Center(child: TextButton(onPressed: _load, child: Text(_error!)))
          else if (doctors == null)
            const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()))
          else if (shown.isEmpty)
            const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No doctors match this search.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: PeerTokens.grey)))
          else
            for (final d in shown) _doctorCard(d),
        ]);
  }

  Widget _chip(String label, bool active, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
          label: Text(label),
          selected: active,
          onSelected: (_) => onTap(),
          showCheckmark: false,
          selectedColor: PeerTokens.green,
          backgroundColor: Colors.white,
          side: BorderSide(color: active ? PeerTokens.green : PeerTokens.line),
          labelStyle: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: active ? Colors.white : PeerTokens.navy),
          shape: const StadiumBorder()));

  Widget _doctorCard(ReferralDoctor d) {
    final selected = _doctor?.id == d.id;
    return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
            color: selected ? PeerTokens.mintSoft : Colors.white,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                    color: selected ? PeerTokens.green : PeerTokens.line,
                    width: selected ? 1.6 : 1)),
            child: InkWell(
                key: ValueKey('referral-doctor-${d.id}'),
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _doctor = d),
                child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      _avatar(d.name, d.id, d.hasPhoto, 54),
                      const SizedBox(width: 14),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(d.name,
                                style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: PeerTokens.navy)),
                            const SizedBox(height: 2),
                            Text(d.specialty,
                                style: const TextStyle(
                                    fontSize: 13.5, color: PeerTokens.grey)),
                            const SizedBox(height: 6),
                            Row(children: [
                              const Icon(Icons.event_available_outlined,
                                  size: 16, color: PeerTokens.grey),
                              const SizedBox(width: 6),
                              Flexible(
                                  child: Text(
                                      'Next available: ${referralNextAvailable(d.nextAvailable)}',
                                      style: const TextStyle(
                                          fontSize: 12.5,
                                          color: PeerTokens.navy))),
                            ]),
                          ])),
                      Icon(
                          selected
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: selected ? PeerTokens.green : PeerTokens.line,
                          size: 28),
                    ])))));
  }

  Widget _avatar(String name, String id, bool hasPhoto, double size) =>
      PeerAvatar(name,
          size: size,
          api: widget.repo.api,
          photoPath: hasPhoto ? referralDoctorPhotoPath(id) : null);

  Widget _doctorSummary(ReferralDoctor d) => Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: PeerTokens.line)),
      child: Row(children: [
        _avatar(d.name, d.id, d.hasPhoto, 50),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(d.name,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: PeerTokens.navy)),
          const SizedBox(height: 2),
          Text(d.specialty,
              style: const TextStyle(fontSize: 13.5, color: PeerTokens.grey)),
        ])),
      ]));

  // 2. Referral reason ------------------------------------------------------
  Widget _reasonStep() =>
      ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 12), children: [
        _doctorSummary(_doctor!),
        const SizedBox(height: 22),
        const Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: 'Referral reason ',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              TextSpan(
                  text: '(required)', style: TextStyle(color: PeerTokens.grey)),
            ]),
            style: TextStyle(fontSize: 16, color: PeerTokens.navy)),
        const SizedBox(height: 10),
        TextField(
            key: const ValueKey('referral-reason'),
            controller: _reason,
            maxLength: _maxReason,
            minLines: 4,
            maxLines: 6,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 15.5, height: 1.4),
            decoration: InputDecoration(
                hintText:
                    'Why should ${widget.patientName} see this doctor? Keep it short.',
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: PeerTokens.line)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: PeerTokens.line)))),
        const Text(
            'Only you and the patient see this reason. It is never shown to Admins.',
            style: TextStyle(fontSize: 12.5, color: PeerTokens.grey)),
      ]);

  // 3. Confirm & send -------------------------------------------------------
  Widget _confirmStep() =>
      ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 12), children: [
        const SizedBox(height: 12),
        Center(
            child: Container(
                width: 104,
                height: 104,
                decoration: const BoxDecoration(
                    color: PeerTokens.mint, shape: BoxShape.circle),
                child: const Icon(Icons.medical_services_outlined,
                    size: 52, color: PeerTokens.green))),
        const SizedBox(height: 14),
        const Center(
            child: Text('Refer to Doctor',
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: PeerTokens.navy))),
        const SizedBox(height: 18),
        _doctorSummary(_doctor!),
        const SizedBox(height: 12),
        Container(
            key: const ValueKey('referral-confirm-reason'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: PeerTokens.line)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.assignment_outlined, color: PeerTokens.navy),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    const Text('Referral reason',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: PeerTokens.navy)),
                    const SizedBox(height: 4),
                    Text(_reason.text.trim(),
                        style: const TextStyle(
                            fontSize: 14.5,
                            height: 1.4,
                            color: PeerTokens.navy)),
                  ])),
            ])),
        const SizedBox(height: 12),
        Text(
            '${widget.patientName} will see a referral card in your chat and can book this doctor from it.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: PeerTokens.grey)),
      ]);
}

/// The referral as a chat card (both apps draw the same card; the patient's
/// has a Book Consultation button). [mine]: the peer's own view, "To <name>".
class PeerReferralCard extends StatelessWidget {
  const PeerReferralCard(
      {super.key,
      required this.referral,
      required this.patientName,
      required this.sentAt,
      required this.isRead,
      this.api});
  final PeerReferral referral;
  final String patientName;
  final DateTime sentAt;
  final bool isRead;
  final ApiClient? api;
  @override
  Widget build(BuildContext context) {
    Widget line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(children: [
          Icon(icon, size: 20, color: PeerTokens.navy),
          const SizedBox(width: 12),
          Expanded(
              child: Text(text,
                  style:
                      const TextStyle(fontSize: 14, color: PeerTokens.navy))),
        ]));
    return Align(
        alignment: Alignment.centerRight,
        child: Container(
            key: ValueKey('peer-referral-${referral.id}'),
            constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.82),
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: const Color(0xFFDDF3E5),
                borderRadius: BorderRadius.circular(20)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                    width: 42,
                    height: 42,
                    decoration: const BoxDecoration(
                        color: Colors.white, shape: BoxShape.circle),
                    child: const Icon(Icons.medical_services_outlined,
                        color: PeerTokens.green)),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      const Text('Doctor Referral',
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: PeerTokens.navy)),
                      Text('To $patientName',
                          style: const TextStyle(
                              fontSize: 13.5, color: PeerTokens.grey)),
                    ])),
              ]),
              const SizedBox(height: 10),
              Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14)),
                  child: Column(children: [
                    Row(children: [
                      PeerAvatar(referral.doctorName,
                          size: 46,
                          api: api,
                          photoPath: referral.doctorHasPhoto
                              ? referralDoctorPhotoPath(referral.doctorId)
                              : null),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(referral.doctorName,
                                style: const TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: PeerTokens.navy)),
                            Text(referral.specialty,
                                style: const TextStyle(
                                    fontSize: 13, color: PeerTokens.grey)),
                          ])),
                    ]),
                    const Divider(height: 22, color: PeerTokens.line),
                    line(Icons.calendar_month_outlined,
                        'Recommended: Within ${referral.recommendedWithinDays} days'),
                    line(
                        Icons.videocam_outlined, 'Consultation: Video or Chat'),
                  ])),
              const SizedBox(height: 8),
              Align(
                  alignment: Alignment.centerRight,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(peerTime(sentAt),
                        style: const TextStyle(
                            fontSize: 12.5, color: PeerTokens.grey)),
                    const SizedBox(width: 6),
                    Icon(isRead ? Icons.done_all_rounded : Icons.done_rounded,
                        size: 18,
                        color: isRead ? PeerTokens.green : PeerTokens.grey),
                  ])),
            ])));
  }
}
