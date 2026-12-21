// Mission B4a-bis (point 3) : tous les champs d'une dette (hors montants,
// statut et métadonnées de modification) sont préservés par un paiement
// partiel puis par un paiement soldant.

import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/models/dette.dart';
import 'package:caisse_de_poche/services/dette_service.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final Directory _dir;
  _FakePathProviderPlatform(this._dir);

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir.path;
}

const _champsPouvantChanger = {
  'montantDu',
  'montantDuMineur',
  'statut',
  'deviceId',
  'lastModified',
};

/// Vérifie que tous les champs hors ceux autorisés à évoluer sont identiques.
void _verifierSeulsChampsAutorisesModifies(
  Map<String, dynamic> avant,
  Map<String, dynamic> apres,
) {
  expect(apres.keys.toSet(), avant.keys.toSet());
  for (final entree in avant.entries) {
    if (_champsPouvantChanger.contains(entree.key)) continue;
    expect(
      apres[entree.key],
      entree.value,
      reason: 'Le champ « ${entree.key} » ne devait pas changer.',
    );
  }
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'caisse_de_poche_preservation_b4abis_test',
    );
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir);
    await HiveService.init();
  });

  setUp(() async {
    await HiveService.produitsBox.clear();
    await HiveService.transactionsBox.clear();
    await HiveService.dettesBox.clear();
    await HiveService.devisesBox.clear();
    await HiveService.paiementsDetteBox.clear();
    await HiveService.depensesBox.clear();
    await HiveService.conflitsSynchronisationBox.clear();
    await HiveService.conditionnementsBox.clear();
    await HiveService.parametresBox.put(ParametresKeys.paysCode, 'CI');
    await HiveService.parametresBox.put(ParametresKeys.indicatifPays, '225');
  });

  tearDownAll(() async {
    await Hive.deleteFromDisk();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('paiements partiel puis soldant : seuls montantDu, montantDuMineur, '
      'statut, deviceId et lastModified changent dans la box', () async {
    const id = 'dette-champs-complets';
    final dateDette = DateTime(2026, 2, 3, 9, 30);
    final lastModifiedInitiale = DateTime(2026, 2, 3, 9, 35);
    final initiale = Dette(
      id: id,
      nomClient: 'Awa Koné',
      telephone: '+2250700000001',
      montantDu: 100,
      dateDette: dateDette,
      statut: StatutDette.enCours,
      devise: 'EUR',
      montantInitial: 100,
      note: 'Vente à crédit de riz, livraison mardi',
      synchronise: true,
      montantDuMineur: 10000,
      montantInitialMineur: 10000,
      transactionId: 'txn-credit-001',
      deviceId: 'appareil-initial',
      lastModified: lastModifiedInitiale,
    );
    await HiveService.dettesBox.put(id, initiale);
    final service = DetteService();

    final avant = Map<String, dynamic>.from(
      HiveService.dettesBox.get(id)!.versJson(),
    );

    // Paiement partiel de 30,25 EUR sur 100,00 EUR.
    await service.enregistrerPaiement(initiale, 30.25);

    final partielle = HiveService.dettesBox.get(id)!;
    final apresPartiel = Map<String, dynamic>.from(partielle.versJson());
    _verifierSeulsChampsAutorisesModifies(avant, apresPartiel);
    expect(partielle.montantDu, 69.75);
    expect(partielle.montantDuMineur, 6975);
    expect(partielle.statut, StatutDette.partiellementPayee);
    expect(partielle.deviceId, isNotEmpty);
    expect(partielle.deviceId, isNot('appareil-initial'));
    expect(partielle.lastModified, isNot(lastModifiedInitiale));
    expect(HiveService.paiementsDetteBox.values, hasLength(1));

    await Future<void>.delayed(const Duration(milliseconds: 2));

    // Paiement soldant de 69,75 EUR.
    await service.enregistrerPaiement(initiale, 69.75);

    final soldee = HiveService.dettesBox.get(id)!;
    final apresSoldant = Map<String, dynamic>.from(soldee.versJson());
    _verifierSeulsChampsAutorisesModifies(apresPartiel, apresSoldant);
    expect(soldee.montantDu, 0);
    expect(soldee.montantDuMineur, 0);
    expect(soldee.statut, StatutDette.payee);
    expect(soldee.lastModified!.isAfter(partielle.lastModified!), isTrue);
    expect(HiveService.paiementsDetteBox.values, hasLength(2));
  });
}
