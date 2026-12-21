// Mission B4a (I8) : comportement de la feuille de détail d'une dette —
// restant dû affiché, bouton « Solder », refus lisible qui ne ferme pas la
// feuille, validation désactivée pendant l'opération.

import 'dart:async';
import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/models/dette.dart';
import 'package:caisse_de_poche/providers/currency_provider.dart';
import 'package:caisse_de_poche/providers/dette_provider.dart';
import 'package:caisse_de_poche/screens/dettes/dette_detail_sheet.dart';
import 'package:caisse_de_poche/services/dette_service.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final Directory _dir;
  _FakePathProviderPlatform(this._dir);

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir.path;
}

class _FakeDetteProvider extends DetteProvider {
  _FakeDetteProvider(this._dettesInitiales, {this.onPaiement});

  final List<Dette> _dettesInitiales;
  final Future<void> Function(Dette dette, double montant)? onPaiement;
  int appelsPaiement = 0;

  @override
  List<Dette> get dettes => List.unmodifiable(_dettesInitiales);

  @override
  void charger() {}

  @override
  String genererMessageRelance(Dette dette) => 'Relance ${dette.nomClient}';

  @override
  Future<void> enregistrerPaiement(Dette dette, double montantPaye) async {
    appelsPaiement++;
    await onPaiement?.call(dette, montantPaye);
  }
}

Dette _dette({double montant = 500}) => Dette(
  id: 'd1',
  nomClient: 'Awa',
  telephone: '+2250700000001',
  montantDu: montant,
  devise: 'XOF',
  dateDette: DateTime(2026),
  montantDuMineur: montant.toInt(),
  montantInitialMineur: montant.toInt(),
);

Future<void> _ouvrirFeuille(
  WidgetTester tester,
  Dette dette,
  _FakeDetteProvider provider,
) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => CurrencyProvider()),
        ChangeNotifierProvider<DetteProvider>.value(value: provider),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        Scaffold(body: DetteDetailSheet(dette: dette)),
                  ),
                ),
                child: const Text('Ouvrir'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Ouvrir'));
  await tester.pumpAndSettle();
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'caisse_de_poche_b4a_dette_widget',
    );
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir);
    await HiveService.init();
  });

  setUp(() async {
    await HiveService.parametresBox.put(ParametresKeys.paysCode, 'CI');
    await HiveService.parametresBox.put(ParametresKeys.indicatifPays, '225');
  });

  tearDownAll(() async {
    await Hive.deleteFromDisk();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets(
    'affiche le restant dû et « Solder » préremplit le montant exact',
    (tester) async {
      final dette = _dette();
      final provider = _FakeDetteProvider([dette]);
      await _ouvrirFeuille(tester, dette, provider);

      final texteRestant = tester.widget<Text>(
        find.textContaining('Restant dû :'),
      );
      expect(texteRestant.data, contains('500'));

      await tester.tap(find.text('Solder'));
      await tester.pump();

      final champs = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(champs.last.controller!.text, '500');
    },
  );

  testWidgets(
    'un refus affiche une erreur lisible et ne ferme pas la feuille',
    (tester) async {
      const message = 'Le montant dépasse le restant dû (500 FCFA).';
      final dette = _dette();
      final provider = _FakeDetteProvider(
        [dette],
        onPaiement: (_, _) async {
          throw const PaiementInvalideException(message);
        },
      );
      await _ouvrirFeuille(tester, dette, provider);

      await tester.enterText(find.byType(TextField).last, '900');
      await tester.tap(find.text('Valider'));
      await tester.pumpAndSettle();

      expect(find.text(message), findsOneWidget);
      expect(find.byType(DetteDetailSheet), findsOneWidget);
      expect(provider.appelsPaiement, 1);
    },
  );

  testWidgets(
    'validation désactivée pendant l’opération et feuille fermée au succès',
    (tester) async {
      final completer = Completer<void>();
      final dette = _dette();
      final provider = _FakeDetteProvider([
        dette,
      ], onPaiement: (_, _) => completer.future);
      await _ouvrirFeuille(tester, dette, provider);

      await tester.enterText(find.byType(TextField).last, '100');
      await tester.tap(find.text('Valider'));
      await tester.pump();

      expect(provider.appelsPaiement, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final bouton = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(bouton.onPressed, isNull);
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(provider.appelsPaiement, 1);

      completer.complete();
      await tester.pumpAndSettle();

      expect(find.byType(DetteDetailSheet), findsNothing);
      expect(find.text('Ouvrir'), findsOneWidget);
    },
  );
}
