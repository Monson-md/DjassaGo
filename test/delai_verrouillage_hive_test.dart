// Tests B3c : réglage Hive du délai de redemande du PIN (valeurs inconnues,
// persistance entre redémarrages, export utilisateur sans le réglage).

import 'dart:convert';
import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/providers/pin_provider.dart';
import 'package:caisse_de_poche/services/backup_service.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:caisse_de_poche/services/pin_service.dart';
import 'package:caisse_de_poche/services/reglage_delai_verrouillage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fake_stockage_securise.dart';

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final Directory _dir;
  _FakePathProviderPlatform(this._dir);

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir.path;
}

Future<void> _attendrePret(PinProvider pin) async {
  for (var i = 0; i < 200 && !pin.pret; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(
    pin.pret,
    isTrue,
    reason: 'PinProvider devrait avoir fini son chargement',
  );
}

Future<PinService> _serviceAvecPin(FakeStockageSecurise stockage) async {
  final service = PinService(
    stockage: stockage,
    iterations: 1,
    executerEnIsolate: false,
  );
  await service.definirPin(
    '1234',
    question: 'Question secrète ?',
    reponse: 'reponse',
  );
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'caisse_de_poche_delai_verrouillage_test',
    );
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir);
    await Hive.close();
    HiveService.reinitialiserPourTest();
    await HiveService.initialiser();
  });

  tearDown(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // Fichiers encore verrouillés par le système : le répertoire
        // temporaire système nettoiera plus tard.
      }
    }
  });

  test('valeurs inconnues (45, \'300\', 30.0, null) => immédiat', () async {
    const reglage = ReglageDelaiVerrouillageHive();
    final box = HiveService.parametresBox;

    final valeurs = <Object?>[45, '300', 30.0, null, true, -30];
    for (final brut in valeurs) {
      await box.put(ParametresKeys.delaiVerrouillageSecondes, brut);
      expect(
        reglage.lire(),
        DelaiVerrouillage.immediat,
        reason: 'valeur brute : $brut (${brut.runtimeType})',
      );
    }

    await box.delete(ParametresKeys.delaiVerrouillageSecondes);
    expect(reglage.lire(), DelaiVerrouillage.immediat);
  });

  test('valeurs valides 0, 30, 60, 300 relues correctement', () async {
    const reglage = ReglageDelaiVerrouillageHive();
    final box = HiveService.parametresBox;
    const attendus = {
      0: DelaiVerrouillage.immediat,
      30: DelaiVerrouillage.trenteSecondes,
      60: DelaiVerrouillage.uneMinute,
      300: DelaiVerrouillage.cinqMinutes,
    };
    for (final entree in attendus.entries) {
      await box.put(ParametresKeys.delaiVerrouillageSecondes, entree.key);
      expect(reglage.lire(), entree.value, reason: '${entree.key} s');
    }
  });

  test('sans Hive ouvert, lire => immédiat et écrire échoue', () async {
    await Hive.close();
    HiveService.reinitialiserPourTest();
    const reglage = ReglageDelaiVerrouillageHive();

    expect(reglage.lire(), DelaiVerrouillage.immediat);
    await expectLater(
      reglage.ecrire(DelaiVerrouillage.cinqMinutes),
      throwsA(isA<Object>()),
    );
  });

  test(
    'persistance : écrire 300, recréer le provider (ou rouvrir Hive) => 300',
    () async {
      final stockage = FakeStockageSecurise();
      final service = await _serviceAvecPin(stockage);
      final premier = PinProvider(
        service: service,
        delaiReessai: Duration.zero,
      );
      await _attendrePret(premier);

      expect(
        await premier.definirDelaiVerrouillage(DelaiVerrouillage.cinqMinutes),
        isTrue,
      );
      expect(
        HiveService.parametresBox.get(ParametresKeys.delaiVerrouillageSecondes),
        300,
      );
      premier.dispose();

      // Redémarrage simulé : Hive fermé puis rouvert, nouveau provider.
      await Hive.close();
      HiveService.reinitialiserPourTest();
      await HiveService.initialiser();

      expect(
        HiveService.parametresBox.get(ParametresKeys.delaiVerrouillageSecondes),
        300,
      );
      final second = PinProvider(service: service, delaiReessai: Duration.zero);
      addTearDown(second.dispose);
      expect(second.delaiVerrouillage, DelaiVerrouillage.cinqMinutes);
      await _attendrePret(second);
      expect(second.delaiVerrouillage, DelaiVerrouillage.cinqMinutes);
      expect(second.verrouille, isTrue);
    },
  );

  test(
    'échec d\'écriture avec Hive fermé conserve l\'ancienne valeur',
    () async {
      final stockage = FakeStockageSecurise();
      final service = await _serviceAvecPin(stockage);
      final pin = PinProvider(
        service: service,
        reglageDelai: const ReglageDelaiVerrouillageHive(),
        delaiReessai: Duration.zero,
      );
      addTearDown(pin.dispose);
      await _attendrePret(pin);
      expect(
        await pin.definirDelaiVerrouillage(DelaiVerrouillage.trenteSecondes),
        isTrue,
      );

      // La lecture du provider reste trenteSecondes ; on ferme Hive pour
      // provoquer l'échec de la prochaine écriture.
      await Hive.close();
      HiveService.reinitialiserPourTest();
      expect(
        await pin.definirDelaiVerrouillage(DelaiVerrouillage.cinqMinutes),
        isFalse,
      );
      expect(pin.delaiVerrouillage, DelaiVerrouillage.trenteSecondes);
    },
  );

  test(
    'export utilisateur : le JSON ne contient pas delai_verrouillage_secondes',
    () async {
      await HiveService.parametresBox.put(
        ParametresKeys.delaiVerrouillageSecondes,
        300,
      );

      final fichier = await BackupService().exporter();
      final contenu = await fichier.readAsString();
      final json = jsonDecode(contenu) as Map<String, dynamic>;

      expect(json.containsKey('delai_verrouillage_secondes'), isFalse);
      expect(contenu, isNot(contains('delai_verrouillage_secondes')));
    },
  );
}
