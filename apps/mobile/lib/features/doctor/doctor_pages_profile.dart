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
    if (name.text.trim().isEmpty || saving) return;
    setState(() => saving = true);
    try {
      await context.read<DoctorCubit>().repo.updateProfile(name.text.trim());
      await load();
      if (mounted) showMessage(context, 'Profile updated.');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (profile == null) {
      return Scaffold(
          appBar: AppBar(title: const Text('Profile & Settings')),
          body: ErrorPanel(error ?? 'Profile is unavailable.', onRetry: load));
    }
    return Scaffold(
        appBar: AppBar(title: const Text('Profile & Settings'), actions: [
          IconButton(
              onPressed: () => c.read<AuthCubit>().logout(),
              icon: const Icon(Icons.logout))
        ]),
        body: ListView(padding: const EdgeInsets.all(18), children: [
          CacheStatusBar(
              offline: offline,
              refreshing: refreshing,
              lastUpdated: lastUpdated),
          if (error != null) InlineError(error!, onRetry: load),
          DoctorCard(
              child: ListTile(
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('My Articles'),
                  subtitle:
                      const Text('Write and publish educational articles'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(c).push(MaterialPageRoute(
                      builder: (_) => DoctorArticlesPage(
                          api: c.read<DoctorCubit>().repo.api))))),
          DoctorCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Center(child: ProfilePhotoAvatar(radius: 36)),
                const SizedBox(height: 14),
                TextField(
                    controller: name,
                    maxLength: 150,
                    decoration: const InputDecoration(labelText: 'Full name')),
                const SizedBox(height: 12),
                readOnly('Regulatory authority',
                    'Kenya Medical Practitioners and Dentists Council (${profile!.licenseAuthority})'),
                readOnly('Country', 'Kenya (${profile!.licenseCountry})'),
                readOnly('KMPDC Registration Number', profile!.license),
                readOnly('Specialty', profile!.specialty),
                readOnly('Current hospital (verified)', profile!.hospital),
                readOnly('Qualifications (verified)',
                    profile!.qualifications.join(', ')),
                readOnly('Verification', profile!.verificationLabel),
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

Widget readOnly(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: InputDecorator(
        decoration: InputDecoration(labelText: label),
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
              color: context.care.primary.withValues(alpha: .75),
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
