import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/network/api_client.dart';
import 'package:hellodoctor_mobile/core/theme/care_glass.dart';
import 'package:hellodoctor_mobile/core/theme/tokens.dart';
import 'package:hellodoctor_mobile/core/widgets/motion.dart';
import 'package:hellodoctor_mobile/features/doctor/clinical_message_bubble.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_cubit.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_models.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_pages.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';
import 'doctor_widgets_test.dart' show repoHarness;

class ImagePickerFixture extends FilePicker {
  ImagePickerFixture({this.fileSize = 4});
  final int fileSize;
  int cleared = 0;
  @override
  Future<FilePickerResult?> pickFiles(
          {String? dialogTitle,
          String? initialDirectory,
          FileType type = FileType.any,
          List<String>? allowedExtensions,
          Function(FilePickerStatus)? onFileLoading,
          bool allowCompression = true,
          int compressionQuality = 30,
          bool allowMultiple = false,
          bool withData = false,
          bool withReadStream = false,
          bool lockParentWindow = false,
          bool readSequential = false}) async =>
      FilePickerResult([
        PlatformFile(
            name: 'clinical.jpg',
            size: fileSize,
            bytes: Uint8List.fromList([255, 216, 255, 0]))
      ]);
  @override
  Future<bool?> clearTemporaryFiles() async {
    cleared++;
    return true;
  }
}

class HistoryFixtureRepository extends DoctorRepository {
  HistoryFixtureRepository(this.completed) : super(ApiClient(dio: Dio()));
  final AppointmentDto completed;
  @override
  Future<List<AppointmentDto>> consultationHistory({int offset = 0}) async =>
      offset == 0 ? [completed] : [];
}

class FailedImageRepository extends DoctorRepository {
  FailedImageRepository() : super(ApiClient(dio: Dio()));
  final keys = <String>[];
  @override
  Future<List<MessageDto>> messages(String id) async => [];
  @override
  Future<MessageDto> uploadClinicalImage(
      String id, Uint8List bytes, String mime, String key) async {
    keys.add(key);
    throw const ApiException(409, 'Storage unavailable');
  }
}

Future<void> capture(WidgetTester tester, String name) async {
  if (!const bool.fromEnvironment('CAPTURE_PRE_E2E')) {
    return;
  }
  final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('capture-pre-e2e')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    final file =
        File('build/test_captures/existing_features_device_e2e/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

class VisualChatRepository extends FailedImageRepository {
  @override
  Future<List<MessageDto>> messages(String id) async => const [
        MessageDto(
            id: 'p',
            content: 'Hello doctor. This is a consultation test.',
            sentAt: '2026-10-16T00:00:00Z',
            senderId: 'patient-user'),
        MessageDto(
            id: 'd',
            content: 'Hello, I received your message.',
            sentAt: '2026-10-16T00:01:00Z',
            senderId: 'doctor-user'),
      ];
}

Widget productChat() => BlocProvider<DoctorCubit>(
    create: (_) {
      final cubit = DoctorCubit(VisualChatRepository());
      cubit.emit(const DoctorState(
          profile: ProfileDto(
              name: 'Dr. Test',
              license: 'Test',
              hospital: 'Test Clinic',
              specialty: 'General Medicine',
              verificationStatus: 'VERIFIED',
              qualifications: [],
              userId: 'doctor-user')));
      return cubit;
    },
    child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: DoctorTokens.theme(),
        home: ChatThreadPage(
            chat: ChatDto(
                id: 'c',
                patientName: 'Patient Test Account',
                expiresAt: DateTime.now()
                    .toUtc()
                    .add(const Duration(hours: 24))
                    .toIso8601String(),
                locked: false,
                modality: 'CHAT'))));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader('Plus Jakarta Sans')
      ..addFont(rootBundle.load('assets/fonts/PlusJakartaSans.ttf'));
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  testWidgets(
      'default queue uses server eligibility and preserves completed history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.now().toUtc();
    AppointmentDto item(
            String id, String status, bool actionable, int minutes) =>
        AppointmentDto.fromJson({
          'id': id,
          'patient_display_name': id,
          'status': status,
          'modality': 'CHAT',
          'start_time': now.add(Duration(minutes: minutes)).toIso8601String(),
          'queue_actionable': actionable
        });
    await tester.pumpWidget(repoHarness(
        const QueuePage(),
        DoctorState(queue: [
          item('Current', 'IN_CONSULTATION', true, -60),
          item('Nearest', 'CONFIRMED', true, 30),
          item('Later', 'CONFIRMED', true, 120),
          item('Tomorrow', 'CONFIRMED', false, 1440),
          item('Completed patient', 'COMPLETED', false, -120),
          item('Old unpaid', 'PENDING_PAYMENT', false, -180),
          item('Stale confirmed', 'CONFIRMED', false, -240)
        ]),
        HistoryFixtureRepository(
            item('Completed patient', 'COMPLETED', false, -120))));
    expect(find.text('Completed patient'), findsNothing);
    expect(find.text('Stale confirmed'), findsNothing);
    expect(find.text('Old unpaid'), findsNothing);
    expect(tester.getTopLeft(find.text('Current')).dy,
        lessThan(tester.getTopLeft(find.text('Nearest')).dy));
    expect(tester.getTopLeft(find.text('Nearest')).dy,
        lessThan(tester.getTopLeft(find.text('Later')).dy));
    expect(find.text('Later'), findsOneWidget);
    expect(find.text('Tomorrow'), findsNothing);
    expect(find.textContaining('Completed ('), findsNothing);
    await tester.ensureVisible(find.text('Consultation History'));
    await tester.tap(find.text('Consultation History'));
    await tester.pumpAndSettle();
    expect(find.text('Completed patient'), findsOneWidget);
    expect(find.text('Nearest'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('legacy cached records without server eligibility cannot enter upcoming',
      () {
    expect(
        AppointmentDto.fromJson(
                {'status': 'CONFIRMED', 'start_time': '2099-01-01T00:00:00Z'})
            .isQueueActionable,
        isFalse);
    expect(
        AppointmentDto.fromJson(
                {'status': 'COMPLETED', 'queue_actionable': true})
            .isQueueActionable,
        isFalse);
  });
  for (final mine in [true, false]) {
    testWidgets(
        'sender identity controls ${mine ? 'own green right' : 'incoming white left'} on history reload',
        (tester) async {
      for (var load = 0; load < 2; load++) {
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: ClinicalMessageBubble(
                    message: MessageDto.fromJson({
                      'id': 'm',
                      'sender_id': mine ? 'doctor-user' : 'patient-user',
                      'content':
                          'A long clinical message that wraps clearly across a narrow phone without clipping.',
                      'sent_at': '2026-10-16T00:00:00Z'
                    }),
                    myUserId: 'doctor-user'))));
        final container =
            tester.widget<Container>(find.byKey(const ValueKey('message-m')));
        expect((container.decoration as BoxDecoration).color,
            mine ? DoctorTokens.primary : DoctorTokens.surface);
        final align = tester.widget<Align>(find
            .ancestor(
                of: find.byKey(const ValueKey('message-m')),
                matching: find.byType(Align))
            .first);
        expect(align.alignment,
            mine ? Alignment.centerRight : Alignment.centerLeft);
        expect(find.text('3:00 AM'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }
  testWidgets(
      'paperclip opens clinical attachment flow; failed uploads have no false sent message and retry same key',
      (tester) async {
    FilePickerIO.registerWith();
    final original = FilePicker.platform;
    FilePicker.platform = ImagePickerFixture();
    addTearDown(() => FilePicker.platform = original);
    final repo = FailedImageRepository();
    await tester.pumpWidget(repoHarness(
        const ChatThreadPage(
            chat: ChatDto(
                id: 'c',
                patientName: 'Patient Test Account',
                expiresAt: '2099-01-01T00:00:00Z',
                locked: false,
                modality: 'CHAT')),
        const DoctorState(),
        repo));
    await tester.pumpAndSettle();
    final clip = find.byTooltip('Attach clinical image');
    expect(clip, findsOneWidget);
    expect(tester.getSize(clip).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(clip).height, greaterThanOrEqualTo(48));
    await tester.tap(clip);
    await tester.pumpAndSettle();
    expect(find.text('Attach to consultation'), findsOneWidget);
    expect(find.text('Take a photo'), findsOneWidget);
    expect(find.text('Choose from gallery'), findsOneWidget);
    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    expect(find.byType(ClinicalMessageBubble), findsNothing);
    expect(
        find.text(
            'Document upload is currently unavailable. Your image was not sent.'),
        findsOneWidget);
    expect(repo.keys, hasLength(1));
    await tester.tap(find.text('Retry image upload'));
    await tester.pumpAndSettle();
    expect(repo.keys, hasLength(2));
    expect(repo.keys[0], repo.keys[1]);
    expect(find.byType(ClinicalMessageBubble), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'oversized selected image clears picker temporary files without sending',
      (tester) async {
    FilePickerIO.registerWith();
    final original = FilePicker.platform;
    final picker = ImagePickerFixture(fileSize: 11 * 1024 * 1024);
    FilePicker.platform = picker;
    addTearDown(() => FilePicker.platform = original);
    final repo = FailedImageRepository();
    await tester.pumpWidget(repoHarness(
        const ChatThreadPage(
            chat: ChatDto(
                id: 'c',
                patientName: 'Patient Test Account',
                expiresAt: '2099-01-01T00:00:00Z',
                locked: false,
                modality: 'CHAT')),
        const DoctorState(),
        repo));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Attach clinical image'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a file'));
    await tester.pumpAndSettle();
    expect(picker.cleared, 1);
    expect(repo.keys, isEmpty);
    expect(find.byType(ClinicalMessageBubble), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'narrow chat composer stays above keyboard and navigation; empty send is disabled',
      (tester) async {
    tester.view.physicalSize = const Size(320, 850);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('capture-pre-e2e'), child: productChat()));
    await tester.pumpAndSettle();
    final send = find.byTooltip('Send message');
    expect(tester.widget<IconButton>(find.byType(IconButton).last).onPressed,
        isNull);
    expect(tester.getBottomRight(send).dy, lessThanOrEqualTo(826));
    await capture(tester, 'correction_doctor_chat_composer_320');
    await tester.enterText(find.byType(TextField),
        'A test message across multiple lines.\nSecond line.');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(tester.widget<IconButton>(find.byType(IconButton).last).onPressed,
        isNotNull);
    expect(tester.getBottomRight(send).dy, lessThanOrEqualTo(550));
    expect(tester.getSize(send).height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
    await capture(tester, 'correction_doctor_chat_keyboard_320');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Bug audit Care L3 (2026-12-22): after every send the reload swapped
  // the conversation for a spinner.
  testWidgets('sending keeps the conversation on screen while it reloads',
      (tester) async {
    final repo = _SlowReloadRepository();
    await tester.pumpWidget(BlocProvider<DoctorCubit>(
        create: (_) => DoctorCubit(repo),
        child: MaterialApp(
            home: ChatThreadPage(
                chat: ChatDto(
                    id: 'c',
                    patientName: 'Patient Test Account',
                    expiresAt: DateTime.now()
                        .toUtc()
                        .add(const Duration(hours: 24))
                        .toIso8601String(),
                    locked: false,
                    modality: 'CHAT')))));
    await tester.pumpAndSettle();
    expect(find.text('Hello, I received your message.'), findsOneWidget);
    repo.holdReload = Completer<List<MessageDto>>();
    await tester.enterText(find.byType(TextField).last, 'See you soon');
    await tester.pump();
    await tester.tap(find.byTooltip('Send message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(repo.sends, 1);
    expect(repo.reloads, greaterThan(0), reason: 'the reload is under way');
    expect(find.text('Hello, I received your message.'), findsOneWidget,
        reason: 'still on screen while it reloads');
    repo.holdReload!.complete(const <MessageDto>[]);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
  });

  // Motion (2026-12-24): only a message that comes in while the chat is open
  // moves, and polling never plays it again.
  testWidgets('a message that comes in rises into place once', (tester) async {
    final repo = _IncomingRepository();
    await tester.pumpWidget(_frostedThread(repo));
    await tester.pumpAndSettle();
    final entrance = find.descendant(
        of: find.byType(CustomScrollView), matching: find.byType(Appear));
    expect(find.text('Hello, I received your message.'), findsOneWidget);
    expect(entrance, findsNothing, reason: 'the history is simply there');
    repo.incoming = const [
      MessageDto(
          id: 'n',
          content: 'It still hurts.',
          sentAt: '2026-10-16T00:03:00Z',
          senderId: 'patient-user')
    ];
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('It still hurts.'), findsOneWidget);
    expect(entrance, findsOneWidget);
    final played = tester.state(entrance);
    final polls = repo.polls;
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(repo.polls, greaterThan(polls), reason: 'it polled again');
    expect(tester.state(entrance), same(played),
        reason: 'the same entrance, already finished');
    await tester.pumpWidget(const SizedBox());
  });

  // A sheet over a live call has no frosted page behind it (2026-12-24).
  for (final inCall in [false, true]) {
    testWidgets(
        'the chat ${inCall ? 'over a call has a solid page' : 'page lets the frosted page through'}',
        (tester) async {
      await tester
          .pumpWidget(_frostedThread(VisualChatRepository(), inCall: inCall));
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          inCall ? CareGlass.light.page : isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('chat list filters, and a failed refresh keeps the search',
      (tester) async {
    await tester.pumpWidget(repoHarness(const ChatListPage(),
        const DoctorState(chats: _listedChats), _ChatListRepository()));
    await tester.pumpAndSettle();
    expect(find.text('Open Patient'), findsOneWidget);
    expect(find.text('Past Patient'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-pill-Expired')));
    await tester.pumpAndSettle();
    expect(find.text('Open Patient'), findsNothing);
    expect(find.text('Past Patient'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('peer-pill-All Chats')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('doctor-chats-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('doctor-chats-query')), 'past');
    await tester.pumpAndSettle();
    expect(find.text('Open Patient'), findsNothing);
    final cubit = tester.element(find.byType(ChatListPage)).read<DoctorCubit>();
    cubit.emit(cubit.state.copyWith(error: 'Service unavailable'));
    // One pump delivers the new state, the next draws it.
    await tester.pump();
    await tester.pump();
    expect(find.text('Service unavailable'), findsOneWidget);
    expect(find.text('past'), findsOneWidget);
    expect(find.text('Past Patient'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

/// The chat thread in the signed-in Doctor theme.
Widget _frostedThread(DoctorRepository repo, {bool inCall = false}) =>
    BlocProvider<DoctorCubit>(
        create: (_) => DoctorCubit(repo),
        child: MaterialApp(
            theme: DoctorTokens.doctorTheme(),
            home: ChatThreadPage(
                inCall: inCall,
                chat: const ChatDto(
                    id: 'c',
                    patientName: 'Patient Test Account',
                    expiresAt: '2099-01-01T00:00:00Z',
                    locked: false,
                    modality: 'CHAT'))));

const _listedChats = [
  ChatDto(
      id: 'open',
      patientName: 'Open Patient',
      expiresAt: '2099-01-01T00:00:00Z',
      locked: false,
      modality: 'CHAT'),
  ChatDto(id: 'past', patientName: 'Past Patient', locked: true),
];

class _ChatListRepository extends DoctorRepository {
  _ChatListRepository() : super(ApiClient(dio: Dio()));
  @override
  Future<List<ChatDto>> chats({int limit = 25, int offset = 0}) async =>
      _listedChats;
}

class _IncomingRepository extends VisualChatRepository {
  List<MessageDto> incoming = const [];
  int polls = 0;
  @override
  Future<List<MessageDto>> newerMessages(String id, MessageDto after) async {
    polls++;
    return incoming;
  }
}

class _SlowReloadRepository extends VisualChatRepository {
  Completer<List<MessageDto>>? holdReload;
  Future<List<MessageDto>> allMessages() => super.messages('c');
  @override
  Future<List<MessageDto>> messages(String id) =>
      holdReload?.future ?? super.messages(id);

  int sends = 0, reloads = 0;

  /// The reload after a send asks only for newer messages.
  @override
  Future<List<MessageDto>> newerMessages(String id, MessageDto after) {
    reloads++;
    return holdReload?.future ?? Future.value(const <MessageDto>[]);
  }

  @override
  Future<Json> sendMessage(String id, String content) async {
    sends++;
    return {
      'id': 'sent-1',
      'content': content,
      'sent_at': '2026-10-16T00:02:00Z',
      'sender_id': 'doctor-user'
    };
  }
}
