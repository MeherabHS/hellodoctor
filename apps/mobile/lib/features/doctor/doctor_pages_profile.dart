// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Doctor profile. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});
  @override
  State<ProfilePage> createState() => _ProfileState();
}

class _ProfileState extends State<ProfilePage> {
  ProfileDto? profile;
  final name = TextEditingController();
  bool loading = true, saving = false, refreshing = false, offline = false;
  String? error;
  DateTime? lastUpdated;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final repo = context.read<DoctorCubit>().repo;
    final cached = await repo.cachedProfile();
    if (cached != null) {
      profile = cached;
      name.text = profile!.name;
      if (mounted) {
        setState(() {
          loading = false;
          refreshing = true;
          offline = false;
          lastUpdated = DateTime.now().toUtc();
          error = null;
        });
      }
    } else if (mounted) {
      setState(() {
        loading = true;
        refreshing = false;
        error = null;
      });
    }
    try {
      profile = await repo.profile();
      name.text = profile!.name;
      if (mounted) {
        setState(() {
          error = null;
          offline = false;
          refreshing = false;
          lastUpdated = DateTime.now().toUtc();
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          error = e.userMessage;
          offline = profile != null && (repo.isOffline || e.status == null);
          refreshing = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'Profile is unavailable.';
          offline = profile != null && repo.isOffline;
          refreshing = false;
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> save() async {
    final typed = name.text.trim();
    if (typed.isEmpty || saving) return;
    if (typed != profile?.name.trim() && !isPersonName(typed)) {
      showMessage(context, personNameProblem);
      return;
    }
    setState(() => saving = true);
    try {
      final saved = await context.read<DoctorCubit>().repo.updateProfile(typed);
      // A verified doctor's new name waits for an Admin; the old one again
      // asks for nothing.
      final waits = optionalText(saved['pending_name']) == typed;
      await load();
      if (mounted) {
        showMessage(context,
            waits ? 'Your new name was sent for review.' : 'Profile updated.');
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    if (loading) {
      return Scaffold(
          appBar: AppBar(title: const Text('Profile & Settings')),
          body: const Skeleton(
              count: 3, height: 120, padding: EdgeInsets.all(18)));
    }
    if (profile == null) {
      return Scaffold(
          appBar: AppBar(title: const Text('Profile & Settings')),
          body: ErrorPanel(error ?? 'Profile is unavailable.', onRetry: load));
    }
    return Scaffold(
        appBar: AppBar(title: const Text('Profile & Settings'), actions: [
          IconButton(
              tooltip: 'Log out',
              onPressed: () =>
                  confirmSignOut(c, () => c.read<AuthCubit>().logout()),
              icon: const Icon(Icons.logout))
        ]),
        body: ListView(padding: const EdgeInsets.all(18), children: [
          CacheStatusBar(
              offline: offline,
              refreshing: refreshing,
              lastUpdated: lastUpdated),
          // Always takes this place, so the cards below keep theirs and the
          // name field keeps its focus.
          error != null
              ? InlineError(error!, onRetry: load)
              : const SizedBox.shrink(),
          Appear(
              child: GlassCard(
                  radius: DoctorTokens.radius,
                  onTap: () => Navigator.of(c).push(MaterialPageRoute(
                      builder: (_) => DoctorArticlesPage(
                          api: c.read<DoctorCubit>().repo.api))),
                  child: const ListTile(
                      contentPadding: EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(Icons.article_outlined),
                      title: Text('My Articles'),
                      subtitle: Text('Write and publish educational articles'),
                      trailing: Icon(Icons.chevron_right)))),
          const SizedBox(height: 12),
          DoctorCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Center(
                    child: Appear(
                        index: 1, child: ProfilePhotoAvatar(radius: 36))),
                const SizedBox(height: 14),
                TextField(
                    controller: name,
                    maxLength: 120,
                    decoration: const InputDecoration(labelText: 'Full name')),
                if (profile!.pendingName case final waiting?) ...[
                  const SizedBox(height: 4),
                  AfyaSecurityNote(
                      'Your new name "$waiting" is being checked against the '
                      'KMPDC register. Patients see your current name until '
                      'then.'),
                  const SizedBox(height: 4),
                ],
                const SizedBox(height: 12),
                Appear(
                    index: 2,
                    child: Column(children: [
                      readOnly(c, 'Regulatory authority',
                          'Kenya Medical Practitioners and Dentists Council (${profile!.licenseAuthority})'),
                      readOnly(
                          c, 'Country', 'Kenya (${profile!.licenseCountry})'),
                      readOnly(
                          c, 'KMPDC Registration Number', profile!.license),
                      readOnly(c, 'Specialty', profile!.specialty),
                      readOnly(
                          c, 'Current hospital (verified)', profile!.hospital),
                      readOnly(c, 'Qualifications (verified)',
                          profile!.qualifications.join(', ')),
                      readOnly(c, 'Verification', profile!.verificationLabel),
                    ])),
                const SizedBox(height: 14),
                SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                        onPressed: saving ? null : save,
                        child: saving
                            ? const CircularProgressIndicator()
                            : const Text('Save profile')))
              ]))
        ]));
  }
}

/// A detail the doctor cannot change here: glass, where the name field above
/// it is solid.
Widget readOnly(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: InputDecorator(
        decoration: InputDecoration(
            labelText: label,
            fillColor: context.glass.capsule,
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: context.glass.capsuleLine))),
        child: Text(value.isEmpty ? '—' : value)));

/// The doctor's message being sent, until the server stores it.
class _PendingDoctorBubble extends StatelessWidget {
  const _PendingDoctorBubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerRight,
        child: Container(
          key: const ValueKey('message-pending'),
          constraints:
              BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              // The bubble green, so white text reads in dark mode too
              // (primaryInk is a light green there: 3.4:1; bug audit Care L4).
              // Solid and a shade deeper until it is stored: see-through, the
              // page made it too pale to read (3.4:1).
              color: Color.alphaBlend(Colors.black26, context.care.primary),
              borderRadius: BorderRadius.circular(12)),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text,
                    style: const TextStyle(color: Colors.white, height: 1.45)),
                const SizedBox(height: 4),
                const ReceiptTick(receipt: MessageReceipt.sending),
              ]),
        ),
      );
}
