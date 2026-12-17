// Tests widgets B3c : réglage « Redemander le code PIN » dans les
// Paramètres (visibilité selon le PIN, sélection, aide, échec d'écriture).

import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/providers/currency_provider.dart';
import 'package:caisse_de_poche/providers/pin_provider.dart';
import 'package:caisse_de_poche/screens/parametres/parametres_screen.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:caisse_de_poche/services/pin_service.dart';
import 'package:caisse_de_poche/services/reglage_delai_verrouillage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

import 'support/fake_reglage_delai_verrouillage.dart';
import 'support/fake_stockage_securise.dart';

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final Directory _dir;
  _FakePathProviderPlatform(this._dir);

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir.path;
}

Future<PinProvider> _creerPin({
  required bool avecPin,
  ReglageDelaiVerrouillage? reglage,
}) async {
  final service = PinService(
    stockage: FakeStockageSecurise(),
    iterations: 1,
    executerEnIsolate: false,
  );
  if (avecPin) {
    await service.definirPin(
      '1234',
      question: 'Question secrète ?',
      reponse: 'reponse',
    );
  }
  return PinProvider(
    service: service,
    reglageDelai: reglage,
    delaiReessai: Duration.zero,
  );
}

Widget _application(PinProvider pin) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => CurrencyProvider()),
      ChangeNotifierProvider<PinProvider>.value(value: pin),
    ],
    child: const MaterialApp(home: ParametresScreen()),
  );
}

Future<void> _pomper(WidgetTester tester, PinProvider pin) async {
  await tester.pumpWidget(_application(pin));
  await tester.pumpAndSettle();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'caisse_de_poche_parametres_delai_test',
    );
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir);
    await Hive.close();
    HiveService.reinitialiserPourTest();
    await HiveService.initialiser();
  });

  tearDown(() async {
    await Hive.close();
    HiveService.reinitialiserPourTest();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // Fichiers encore verrouillés : nettoyage système ultérieur.
      }
    }
  });

  testWidgets('tuile « Redemander le code PIN » absente sans PIN', (
    tester,
  ) async {
    final pin = await _creerPin(avecPin: false);
    addTearDown(pin.dispose);
    await _pomper(tester, pin);

    expect(pin.pinConfigure, isFalse);
    expect(find.text('Redemander le code PIN'), findsNothing);
  });

  testWidgets(
    'tuile présente avec PIN ; sélection met à jour le sous-titre et la box ; deux lignes d\'aide',
    (tester) async {
      final pin = await _creerPin(avecPin: true);
      addTearDown(pin.dispose);
      await _pomper(tester, pin);

      expect(find.text('Redemander le code PIN'), findsOneWidget);
      expect(find.text('Immédiatement'), findsOneWidget);

      // Le callback de sélection ouvre la feuille puis écrira dans Hive :
      // l'appel doit partir de la zone asynchrone réelle (runAsync) pour
      // que l'écriture disque se termine avant le tearDown.
      await tester.runAsync(() async {
        await tester.tap(find.text('Redemander le code PIN'));
      });
      await tester.pumpAndSettle();

      expect(find.byType(RadioListTile<DelaiVerrouillage>), findsNWidgets(4));
      expect(
        find.text(
          "Un redémarrage de l'application redemande toujours le code.",
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          "Avec un délai, le contenu de l'app peut rester visible dans la liste des applications récentes.",
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Après 5 minutes'));
      await tester.pumpAndSettle();
      // L'écriture Hive est une vraie E/S : lui laisser le temps réel de se
      // terminer (sinon son Future reste bloqué dans la zone fake-async).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Délai mis à jour'), findsOneWidget);
      expect(pin.delaiVerrouillage, DelaiVerrouillage.cinqMinutes);
      expect(
        find.text('Après 5 minutes'),
        findsOneWidget,
        reason: 'le sous-titre de la tuile affiche le nouveau délai',
      );
      expect(
        HiveService.parametresBox.get(ParametresKeys.delaiVerrouillageSecondes),
        300,
      );
    },
  );

  testWidgets(
    'échec d\'écriture : message d\'erreur et ancienne valeur conservée',
    (tester) async {
      final reglage = FakeReglageDelaiVerrouillage(
        valeur: DelaiVerrouillage.trenteSecondes,
        erreurEcriture: StateError('disque plein'),
      );
      final pin = await _creerPin(avecPin: true, reglage: reglage);
      addTearDown(pin.dispose);
      await _pomper(tester, pin);

      expect(find.text('Après 30 secondes'), findsOneWidget);

      await tester.tap(find.text('Redemander le code PIN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Après 1 minute'));
      await tester.pumpAndSettle();

      expect(find.text("Impossible d'enregistrer le réglage."), findsOneWidget);
      expect(pin.delaiVerrouillage, DelaiVerrouillage.trenteSecondes);
      expect(find.text('Après 30 secondes'), findsOneWidget);
    },
  );
}
