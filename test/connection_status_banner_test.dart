import 'package:carcare_mobileapp/features/customer/connection_status_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'online and offline notices count down, slide up and reset on changes',
    (tester) async {
      Widget screen({bool? online = true}) => MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('CarCare')),
          body: Column(
            children: [
              ConnectionStatusBanner(
                online: online,
                message: online == null
                    ? 'Checking'
                    : online
                    ? 'Online'
                    : 'Offline',
              ),
              const Text('Content'),
            ],
          ),
        ),
      );
      double remaining() => tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value!;

      await tester.pumpWidget(screen(online: false));
      await tester.pumpWidget(screen());
      final contentStart = tester.getTopLeft(find.text('Content')).dy;
      expect(remaining(), 1);
      await tester.pump(const Duration(seconds: 4));
      expect(remaining(), closeTo(0.5, 0.001));
      // Ordinary parent rebuilds must not restart the countdown.
      await tester.pumpWidget(screen());
      expect(remaining(), closeTo(0.5, 0.001));
      await tester.pump(const Duration(milliseconds: 3999));
      expect(find.text('Online'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Content')).dy, contentStart);
      await tester.pump(const Duration(milliseconds: 176));
      final slide = tester.widget<FractionalTranslation>(
        find.descendant(
          of: find.byType(ConnectionStatusBanner),
          matching: find.byType(FractionalTranslation),
        ),
      );
      expect(slide.translation.dy, inExclusiveRange(-1, 0));
      expect(
        tester.getTopLeft(find.text('Content')).dy,
        lessThan(contentStart),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Online'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.pumpWidget(screen(online: false));
      expect(find.text('Offline'), findsOneWidget);
      expect(remaining(), 1);
      await tester.pump(const Duration(seconds: 4));
      expect(remaining(), closeTo(0.5, 0.001));
      await tester.pumpWidget(screen(online: false));
      expect(remaining(), closeTo(0.5, 0.001));
      await tester.pump(const Duration(milliseconds: 4175));
      expect(
        tester.getTopLeft(find.text('Content')).dy,
        lessThan(contentStart),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Offline'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pumpWidget(screen());
      expect(find.text('Online'), findsOneWidget);
      expect(remaining(), 1);

      await tester.pumpWidget(screen(online: null));
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Checking'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'online notice requires a disconnect and ignores message changes',
    (tester) async {
      Widget screen(bool? online, String message) => MaterialApp(
        home: Scaffold(
          body: ConnectionStatusBanner(online: online, message: message),
        ),
      );
      await tester.pumpWidget(screen(true, 'Online'));
      expect(find.text('Online'), findsNothing);
      await tester.pumpWidget(
        screen(true, 'Online - account service unavailable'),
      );
      expect(find.textContaining('Online'), findsNothing);
      await tester.pumpWidget(screen(null, 'Checking'));
      await tester.pumpWidget(screen(true, 'Online'));
      expect(find.text('Online'), findsNothing);

      await tester.pumpWidget(screen(false, 'Offline'));
      await tester.pumpWidget(screen(null, 'Checking'));
      await tester.pumpWidget(screen(true, 'Online'));
      expect(find.text('Online'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpWidget(
        screen(true, 'Online - account service unavailable'),
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        closeTo(0.5, 0.001),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(screen(true, 'Online'));
      expect(find.textContaining('Online'), findsNothing);
      // Recreating the screen must also leave the notice hidden.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(screen(true, 'Online'));
      expect(find.text('Online'), findsNothing);
    },
  );
}
