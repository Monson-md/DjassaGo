// Tests widgets B3c : grâce du délai de 30 s, bouton retour pendant/après
// la grâce, avec horloge et réglage injectés.

import 'package:caisse_de_poche/providers/pin_provider.dart';
import 'package:caisse_de_poche/screens/verrouillage/pin_lock_screen.dart';
import 'package:caisse_de_poche/services/pin_service.dart';
import 'package:caisse_de_poche/services/reglage_delai_verrouillage.dart';
import 'package:caisse_de_poche/widgets/gardien_retour.dart';
import 'package:caisse_de_poche/widgets/verrouillage_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_reglage_delai_verrouillage.dart';
import 'support/fake_stockage_securise.dart';

Widget _application(PinProvider pin) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<PinProvider>.value(value: pin)],
    child: GardienRetour(
      pin: pin,
      child: MaterialApp(
        builder: (context, child) =>
            VerrouillageOverlay(child: child ?? const SizedBox.shrink()),
        home: const _EcranTest(),
      ),
    ),
  );
}

class _EcranTest extends StatelessWidget {
  const _EcranTest();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('ACCUEIL TEST'),
            ElevatedButton(
              key: const Key('push'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const _RouteTest()),
              ),
              child: const Text('Pousser'),
            ),
          ],
        ),
      ),
    );
  }
}

class _RouteTest extends StatelessWidget {
  const _RouteTest();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('ROUTE TEST')));
  }
}

Future<void> _laisserSeStabiliser(
  WidgetTester tester, [
  Duration duree = const Duration(milliseconds: 350),
]) async {
  await tester.pump();
  await tester.pump(duree);
}

Future<PinProvider> _pomper(
  WidgetTester tester, {
  required FakeReglageDelaiVerrouillage reglage,
  required DateTime Function() horloge,
}) async {
  final service = PinService(
    stockage: FakeStockageSecurise(),
    iterations: 1,
    executerEnIsolate: false,
  );
  await service.definirPin(
    '1234',
    question: 'Question secrète ?',
    reponse: 'reponse',
  );
  final pin = PinProvider(
    service: service,
    reglageDelai: reglage,
    horloge: horloge,
    delaiReessai: Duration.zero,
  );
  addTearDown(pin.dispose);
  await tester.pumpWidget(_application(pin));
  await _laisserSeStabiliser(tester);
  return pin;
}

Future<void> _deverrouiller(WidgetTester tester, String code) async {
  final champ = find.descendant(
    of: find.byType(PinLockScreen),
    matching: find.byType(TextField),
  );
  expect(champ, findsOneWidget);
  await tester.enterText(champ, code);
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, 'Déverrouiller'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
}

Future<void> _cycle(
  WidgetTester tester, {
  required AppLifecycleState etat,
}) async {
  tester.binding.handleAppLifecycleStateChanged(etat);
  await tester.pump();
}

void main() {
  testWidgets(
    'délai 30 s : pause + 10 s => pas de PinLockScreen ; pause + 31 s => PinLockScreen',
    (tester) async {
      var maintenant = DateTime(2026, 1, 1, 12);
      final pin = await _pomper(
        tester,
        reglage: FakeReglageDelaiVerrouillage(
          valeur: DelaiVerrouillage.trenteSecondes,
        ),
        horloge: () => maintenant,
      );
      await _deverrouiller(tester, '1234');
      expect(find.byType(PinLockScreen), findsNothing);

      await _cycle(tester, etat: AppLifecycleState.paused);
      maintenant = maintenant.add(const Duration(seconds: 10));
      await _cycle(tester, etat: AppLifecycleState.resumed);
      await _laisserSeStabiliser(tester);
      expect(pin.verrouille, isFalse);
      expect(find.byType(PinLockScreen), findsNothing);

      await _cycle(tester, etat: AppLifecycleState.paused);
      maintenant = maintenant.add(const Duration(seconds: 31));
      await _cycle(tester, etat: AppLifecycleState.resumed);
      await _laisserSeStabiliser(tester);
      expect(pin.verrouille, isTrue);
      expect(find.byType(PinLockScreen), findsOneWidget);
    },
  );

  testWidgets(
    'bouton retour : fonctionne pendant la grâce, bloqué après verrouillage',
    (tester) async {
      var maintenant = DateTime(2026, 1, 1, 12);
      await _pomper(
        tester,
        reglage: FakeReglageDelaiVerrouillage(
          valeur: DelaiVerrouillage.trenteSecondes,
        ),
        horloge: () => maintenant,
      );
      await _deverrouiller(tester, '1234');

      await tester.tap(find.byKey(const Key('push')));
      await _laisserSeStabiliser(tester);
      expect(find.text('ROUTE TEST'), findsOneWidget);

      // Grâce : 10 s < 30 s, le retour système fonctionne encore.
      await _cycle(tester, etat: AppLifecycleState.paused);
      maintenant = maintenant.add(const Duration(seconds: 10));
      await _cycle(tester, etat: AppLifecycleState.resumed);
      await _laisserSeStabiliser(tester);
      expect(find.byType(PinLockScreen), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('ROUTE TEST'), findsNothing);
      expect(find.text('ACCUEIL TEST'), findsOneWidget);

      // Retour vers une nouvelle route, puis dépassement du délai.
      await tester.tap(find.byKey(const Key('push')));
      await _laisserSeStabiliser(tester);
      expect(find.text('ROUTE TEST'), findsOneWidget);

      await _cycle(tester, etat: AppLifecycleState.paused);
      maintenant = maintenant.add(const Duration(seconds: 31));
      await _cycle(tester, etat: AppLifecycleState.resumed);
      await _laisserSeStabiliser(tester);
      expect(find.byType(PinLockScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PinLockScreen), findsOneWidget);
      expect(find.text('ROUTE TEST'), findsOneWidget);
    },
  );
}
