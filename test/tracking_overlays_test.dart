import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:session_based_tracking_app/src/widgets/tracking/tracking_status_banners.dart';

void main() {
  Widget buildHarness({
    required bool isDisconnected,
    required LatLng? myPos,
    required LatLng? peerPos,
    required List<LatLng> routePoints,
    required VoidCallback onMapTap,
    required VoidCallback onEndTap,
    required VoidCallback onRecenterTap,
    required VoidCallback onParticipantsTap,
    String peerName = 'Peer',
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const Key('map-surface'),
                behavior: HitTestBehavior.opaque,
                onTap: onMapTap,
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              top: 52,
              left: 16,
              child: ElevatedButton(
                onPressed: onEndTap,
                child: const Text('End'),
              ),
            ),
            Positioned(
              top: 52,
              right: 16,
              child: ElevatedButton(
                onPressed: onRecenterTap,
                child: const Text('Recenter'),
              ),
            ),
            Positioned(
              top: 52,
              right: 120,
              child: ElevatedButton(
                onPressed: onParticipantsTap,
                child: const Text('Participants'),
              ),
            ),
            TrackingStatusOverlays(
              isDisconnected: isDisconnected,
              myPos: myPos,
              peerPos: peerPos,
              routePoints: routePoints,
              peerName: peerName,
            ),
          ],
        ),
      ),
    );
  }

  testWidgets('waiting for peer shows non-blocking banner with no full-screen scrim',
      (tester) async {
    var mapTaps = 0;
    var endTaps = 0;
    var recenterTaps = 0;
    var participantTaps = 0;

    await tester.pumpWidget(
      buildHarness(
        isDisconnected: false,
        myPos: const LatLng(13.0, 80.2),
        peerPos: null,
        routePoints: const [],
        onMapTap: () => mapTaps++,
        onEndTap: () => endTaps++,
        onRecenterTap: () => recenterTaps++,
        onParticipantsTap: () => participantTaps++,
        peerName: 'Alex',
      ),
    );

    expect(find.text('Waiting for Alex signal...'), findsOneWidget);
    expect(find.text('Calculating route...'), findsNothing);

    // Confirm no full-screen black scrim exists.
    final containers = tester.widgetList<Container>(find.byType(Container));
    expect(
      containers.where((c) => c.color == Colors.black45 || c.color == Colors.black87),
      isEmpty,
    );

    await tester.tap(find.byKey(const Key('map-surface')));
    await tester.tap(find.text('End'));
    await tester.tap(find.text('Recenter'));
    await tester.tap(find.text('Participants'));

    expect(mapTaps, 1);
    expect(endTaps, 1);
    expect(recenterTaps, 1);
    expect(participantTaps, 1);
  });

  testWidgets('peer arriving before self GPS shows GPS waiting banner, not route blocker',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        isDisconnected: false,
        myPos: null,
        peerPos: const LatLng(13.1, 80.3),
        routePoints: const [],
        onMapTap: () {},
        onEndTap: () {},
        onRecenterTap: () {},
        onParticipantsTap: () {},
      ),
    );

    expect(find.text('Waiting for your GPS signal...'), findsOneWidget);
    expect(find.text('Calculating route...'), findsNothing);
    expect(find.text('Waiting for Peer signal...'), findsNothing);
  });

  testWidgets('route calculation shows non-blocking banner when both positions exist',
      (tester) async {
    var mapTaps = 0;

    await tester.pumpWidget(
      buildHarness(
        isDisconnected: false,
        myPos: const LatLng(13.0, 80.2),
        peerPos: const LatLng(13.1, 80.3),
        routePoints: const [],
        onMapTap: () => mapTaps++,
        onEndTap: () {},
        onRecenterTap: () {},
        onParticipantsTap: () {},
      ),
    );

    expect(find.text('Calculating route...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byKey(const Key('map-surface')));
    expect(mapTaps, 1);
  });

  testWidgets('route loading and waiting banners disappear once route exists',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        isDisconnected: false,
        myPos: const LatLng(13.0, 80.2),
        peerPos: const LatLng(13.1, 80.3),
        routePoints: const [LatLng(13.0, 80.2), LatLng(13.1, 80.3)],
        onMapTap: () {},
        onEndTap: () {},
        onRecenterTap: () {},
        onParticipantsTap: () {},
      ),
    );

    expect(find.text('Calculating route...'), findsNothing);
    expect(find.text('Waiting for Peer signal...'), findsNothing);
    expect(find.text('Waiting for your GPS signal...'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('disconnect banner stacks cleanly without blocking controls',
      (tester) async {
    var endTaps = 0;

    await tester.pumpWidget(
      buildHarness(
        isDisconnected: true,
        myPos: const LatLng(13.0, 80.2),
        peerPos: null,
        routePoints: const [],
        onMapTap: () {},
        onEndTap: () => endTaps++,
        onRecenterTap: () {},
        onParticipantsTap: () {},
      ),
    );

    expect(find.text('Connection lost — reconnecting…'), findsOneWidget);
    expect(find.text('Waiting for Peer signal...'), findsOneWidget);
    await tester.tap(find.text('End'));
    expect(endTaps, 1);
  });
}
