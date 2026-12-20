import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/models/session_model.dart';
import 'package:session_based_tracking_app/src/providers/session_provider.dart';
import 'package:session_based_tracking_app/src/services/api_service.dart';
import 'package:session_based_tracking_app/src/views/tracking_screen.dart';
import 'package:session_based_tracking_app/src/widgets/participant_management_panel.dart';

class _ApprovalFakeApi extends ApiService {
  final List<String> calls = [];
  final Map<String, Completer<bool>> gates = {};
  Object? errorToThrow;

  @override
  Future<bool> approveParticipant(
    String code,
    String deviceId, {
    bool approve = true,
  }) async {
    calls.add('$code:$deviceId:$approve');
    final err = errorToThrow;
    if (err != null) throw err;
    final gate = gates[deviceId.trim().toLowerCase()];
    if (gate != null) return gate.future;
    return true;
  }
}

class _TestSessionNotifier extends SessionNotifier {
  _TestSessionNotifier(super.api, super.ref, SessionState initial) {
    state = initial;
  }

  void setStateForTest(SessionState next) {
    state = next;
  }
}

void main() {
  SessionState hostState({
    List<Participant> participants = const [
      Participant(deviceId: 'guest-1', name: 'Alex', status: 'pending'),
    ],
    Set<String> approvingDeviceIds = const {},
  }) {
    return SessionState(
      session: Session(code: 'AB12CD'),
      status: SessionStatus.tracking,
      deviceId: 'host-1',
      isHost: true,
      participantStatus: 'host',
      sessionStarted: true,
      participants: participants,
      approvingDeviceIds: approvingDeviceIds,
    );
  }

  group('SessionNotifier.approveParticipant in-flight guard', () {
    test('blocks concurrent duplicate requests for same deviceId (case-insensitive)',
        () async {
      final api = _ApprovalFakeApi();
      final gate = Completer<bool>();
      api.gates['guest-1'] = gate;

      late _TestSessionNotifier notifier;
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWith((ref) {
            notifier = _TestSessionNotifier(api, ref, hostState());
            return notifier;
          }),
        ],
      );
      addTearDown(container.dispose);

      // Read provider to instantiate notifier.
      container.read(sessionProvider);

      final first = notifier.approveParticipant('guest-1', approve: true);
      final second = notifier.approveParticipant('GUEST-1', approve: false);

      expect(await second, isFalse);
      expect(api.calls, ['AB12CD:guest-1:true']);
      expect(container.read(sessionProvider).isApproving('guest-1'), isTrue);
      expect(container.read(sessionProvider).isApproving('GUEST-1'), isTrue);

      gate.complete(true);
      expect(await first, isTrue);

      final finalState = container.read(sessionProvider);
      expect(finalState.isApproving('guest-1'), isFalse);
      expect(finalState.participants.single.status, 'approved');
    });

    test('allows concurrent approvals for different devices', () async {
      final api = _ApprovalFakeApi();
      final gate1 = Completer<bool>();
      final gate2 = Completer<bool>();
      api.gates['guest-1'] = gate1;
      api.gates['guest-2'] = gate2;

      late _TestSessionNotifier notifier;
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWith((ref) {
            notifier = _TestSessionNotifier(
              api,
              ref,
              hostState(
                participants: const [
                  Participant(deviceId: 'guest-1', name: 'Alex', status: 'pending'),
                  Participant(deviceId: 'guest-2', name: 'Sam', status: 'pending'),
                ],
              ),
            );
            return notifier;
          }),
        ],
      );
      addTearDown(container.dispose);
      container.read(sessionProvider);

      final f1 = notifier.approveParticipant('guest-1', approve: true);
      final f2 = notifier.approveParticipant('guest-2', approve: true);

      expect(api.calls.length, 2);
      expect(container.read(sessionProvider).isApproving('guest-1'), isTrue);
      expect(container.read(sessionProvider).isApproving('guest-2'), isTrue);

      gate1.complete(true);
      gate2.complete(true);
      expect(await f1, isTrue);
      expect(await f2, isTrue);
      expect(container.read(sessionProvider).approvingDeviceIds, isEmpty);
    });

    test('clears in-flight guard after error so retry works', () async {
      final api = _ApprovalFakeApi()..errorToThrow = Exception('network blip');

      late _TestSessionNotifier notifier;
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWith((ref) {
            notifier = _TestSessionNotifier(api, ref, hostState());
            return notifier;
          }),
        ],
      );
      addTearDown(container.dispose);
      container.read(sessionProvider);

      await expectLater(
        () => notifier.approveParticipant('guest-1', approve: true),
        throwsException,
      );
      expect(container.read(sessionProvider).isApproving('guest-1'), isFalse);

      api.errorToThrow = null;
      expect(await notifier.approveParticipant('guest-1', approve: true), isTrue);
      expect(api.calls.length, 2);
    });
  });

  group('Reactive approval UI loading state', () {
    testWidgets('ParticipantManagementPanel shows loading and blocks taps while in flight',
        (tester) async {
      final api = _ApprovalFakeApi();
      final gate = Completer<bool>();
      api.gates['guest-1'] = gate;

      late _TestSessionNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWith((ref) {
              notifier = _TestSessionNotifier(api, ref, hostState());
              return notifier;
            }),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final session = ref.watch(sessionProvider);
                  return ParticipantManagementPanel(
                    participants: session.participants,
                    presentMembers: session.presentMembers,
                    isHost: session.isHost,
                    onParticipantAction: (deviceId, approve) => ref
                        .read(sessionProvider.notifier)
                        .approveParticipant(deviceId, approve: approve),
                  );
                },
              ),
            ),
          ),
        ),
      );

      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Deny'), findsOneWidget);

      // First tap starts the request and puts guest-1 in flight.
      await tester.tap(find.text('Approve'));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
      expect(find.text('Approve'), findsNothing);
      expect(find.text('Deny'), findsNothing);
      expect(api.calls.length, 1);

      // Calling notifier again while spinner is visible is still blocked.
      expect(await notifier.approveParticipant('guest-1', approve: true), isFalse);
      expect(api.calls.length, 1);

      gate.complete(true);
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Approved'), findsOneWidget);
    });

    testWidgets('ParticipantManagementSheet reacts to updated provider state',
        (tester) async {
      final api = _ApprovalFakeApi();
      final gate = Completer<bool>();
      api.gates['guest-1'] = gate;

      late _TestSessionNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWith((ref) {
              notifier = _TestSessionNotifier(api, ref, hostState());
              return notifier;
            }),
          ],
          child: const MaterialApp(
            home: Scaffold(body: ParticipantManagementSheet()),
          ),
        ),
      );

      expect(find.text('Alex'), findsOneWidget);
      await tester.tap(find.text('Approve'));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNWidgets(2));

      gate.complete(true);
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Approved'), findsOneWidget);

      // External provider update appears in the already-open sheet.
      notifier.setStateForTest(
        hostState(
          participants: const [
            Participant(deviceId: 'guest-1', name: 'Alex', status: 'approved'),
            Participant(deviceId: 'guest-2', name: 'Sam', status: 'pending'),
          ],
        ),
      );
      await tester.pump();

      expect(find.text('Sam'), findsOneWidget);
    });

    testWidgets('ParticipantApprovalDialog shows loading and prevents duplicate POSTs',
        (tester) async {
      final api = _ApprovalFakeApi();
      final gate = Completer<bool>();
      api.gates['guest-1'] = gate;

      const participant =
          Participant(deviceId: 'guest-1', name: 'Alex', status: 'pending');
      bool? dialogResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWith(
              (ref) => _TestSessionNotifier(api, ref, hostState()),
            ),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showDialog<bool>(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) => const ParticipantApprovalDialog(
                        participant: participant,
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pump();

      final approveButton = find.widgetWithText(TextButton, 'Approve');
      final denyButton = find.widgetWithText(TextButton, 'Deny');
      expect(approveButton, findsOneWidget);
      expect(denyButton, findsOneWidget);

      // Tap Approve once; dialog stays open in loading state.
      await tester.tap(approveButton);
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(api.calls, ['AB12CD:guest-1:true']);

      // Both buttons are disabled while submitting.
      final disabledDeny = tester.widget<TextButton>(denyButton);
      expect(disabledDeny.onPressed, isNull);
      await tester.tap(denyButton, warnIfMissed: false);
      await tester.pump();
      expect(api.calls.length, 1);

      gate.complete(true);
      await tester.pumpAndSettle();

      expect(dialogResult, isTrue);
      expect(find.byType(ParticipantApprovalDialog), findsNothing);
    });
  });
}
