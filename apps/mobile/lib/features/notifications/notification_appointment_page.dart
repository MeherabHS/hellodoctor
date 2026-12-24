// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import '../../core/network/api_client.dart';
import '../../core/l10n/doctor_locale.dart';
import '../../core/theme/care_colors.dart';
import '../../core/theme/care_glass.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/motion.dart';

/// A focused, authenticated appointment destination. Reads current server state
/// on opening/retry; never auto-enters a clinical room or initiates a payment.
class NotificationAppointmentPage extends StatefulWidget {
  const NotificationAppointmentPage(
      {super.key, required this.api, required this.id});
  final ApiClient api;
  final String id;
  @override
  State<NotificationAppointmentPage> createState() => _AppointmentState();
}

class _AppointmentState extends State<NotificationAppointmentPage> {
  late Future<Map<String, dynamic>> _future;
  Future<Map<String, dynamic>> _load() async {
    final response = await widget.api.get('/appointments/${widget.id}');
    final data = Map<String, dynamic>.from(response.data['data'] as Map);
    if (data['id'] != widget.id) {
      throw const FormatException('Appointment mismatch');
    }
    return data;
  }

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  void _refresh() => setState(() {
        _future = _load();
      });
  @override
  Widget build(BuildContext context) {
    final l10n = doctorL10n(context);
    final statuses = {
      'CONFIRMED': l10n.appointmentStatusConfirmed,
      'WAITING': l10n.appointmentStatusWaiting,
      'IN_CONSULTATION': l10n.appointmentStatusInConsultation,
      'COMPLETED': l10n.appointmentStatusCompleted,
      'CANCELLED': l10n.appointmentStatusCancelled,
      'EXPIRED': l10n.appointmentStatusExpired,
      'DISPUTED': l10n.appointmentStatusDisputed,
      'PREMATURE_TERMINATION': l10n.appointmentStatusPrematureTermination,
    };
    return Scaffold(
        appBar: AppBar(title: Text(l10n.appointmentTitle), actions: [
          IconButton(
              tooltip: l10n.refreshButton,
              onPressed: _refresh,
              icon: const Icon(Icons.refresh))
        ]),
        body: FutureBuilder<Map<String, dynamic>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Skeleton(
                    count: 1,
                    height: 146,
                    radius: 20,
                    padding: EdgeInsets.fromLTRB(18, 12, 18, 24));
              }
              if (snapshot.hasError) {
                return Center(
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(l10n.notificationDestinationError),
                          TextButton(
                              onPressed: _refresh,
                              child: Text(l10n.retryButton))
                        ])));
              }
              final data = snapshot.data!;
              final text = Theme.of(context).textTheme;
              return ListView(
// Clear of Android's own buttons.
                  padding: EdgeInsets.fromLTRB(
                      18, 12, 18, 24 + MediaQuery.paddingOf(context).bottom),
                  children: [
                    Appear(
                        child: GlassCard(
                            radius: 20,
                            padding: const EdgeInsets.all(18),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    GlassIconTile(Icons.event_note_outlined,
                                        color: context.care.primaryInk),
                                    const SizedBox(width: 14),
                                    Expanded(
                                        child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                          Text(l10n.appointmentReference,
                                              style: text.labelLarge?.copyWith(
                                                  color: context.care.textSub)),
                                          const SizedBox(height: 2),
                                          Text(
                                              data['appointment_number']
                                                      ?.toString() ??
                                                  '',
                                              style: text.titleLarge),
                                        ])),
                                  ]),
                                  const SizedBox(height: 16),
                                  Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 12),
                                      decoration: BoxDecoration(
                                          color: context.glass.capsule,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                              color:
                                                  context.glass.capsuleLine)),
                                      child: Text(
                                          // A booking whose time passed unstarted is not "Confirmed".
                                          data['lapsed'] == true
                                              ? l10n.appointmentStatusLapsed
                                              : statuses[data['status']] ??
                                                  l10n.appointmentTitle,
                                          style: text.titleMedium)),
                                ]))),
                  ]);
            }));
  }
}
