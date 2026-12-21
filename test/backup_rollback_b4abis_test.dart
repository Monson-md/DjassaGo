// Mission B4a-bis (point 2) : rollback complet d'une restauration v1 en mode
// remplacement, y compris après le nettoyage des conditionnements orphelins
// d'un produit local retiré et après l'élagage.

import 'dart:convert';
import 'dart:io';

import 'package:caisse_de_poche/models/categorie_depense.dart';
import 'package:caisse_de_poche/models/conditionnement.dart';
import 'package:caisse_de_poche/models/depense.dart';
import 'package:caisse_de_poche/models/dette.dart';
import 'package:caisse_de_poche/models/paiement_dette.dart';
import 'package:caisse_de_poche/models/produit.dart';
import 'package:caisse_de_poche/models/transaction.dart' as model;
import 'package:caisse_de_poche/services/backup_service.dart';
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

Map<String, dynamic> _produitJson(String id, {String nom = 'Produit'}) => {
  'id': id,
  'nom': nom,
  'prixAchat': 500,
  'prixVente': 700,
  'stockActuel': 10,
  'devise': 'XOF',
  'dateCreation': '2026-01-01T08:00:00.000',
  'dateModification': null,
  'synchronise': false,
  'prixAchatMineur': 500,
  'prixVenteMineur': 700,
  'deviceId': '',
  'lastModified': null,
  'uniteBase': 'unité',
};

Map<String, dynamic> _transactionJson(String id) => {
  'id': id,
  'date': '2026-01-03T10:00:00.000',
  'itemsVendus': [],
  'montantTotal': 2000,
  'margeBrute': 500,
  'devise': 'XOF',
  'synchronise': false,
  'montantTotalMineur': 2000,
  'margeBruteMineur': 500,
  'modePaiement': 'especes',
  'annulee': false,
  'dateAnnulation': null,
  'motifAnnulation': null,
  'deviceId': '',
  'lastModified': null,
};

Map<String, dynamic> _detteJson(String id) => {
  'id': id,
  'nomClient': 'Kouassi',
  'telephone': '',
  'montantDu': 3000,
  'dateDette': '2026-01-02T09:00:00.000',
  'statut': 'enCours',
  'devise': 'XOF',
  'montantInitial': 3000,
  'note': null,
  'synchronise': false,
  'montantDuMineur': 3000,
  'montantInitialMineur': 3000,
  'transactionId': null,
  'deviceId': '',
  'lastModified': null,
};

/// Sauvegarde v1 : les collections facultatives (paiementsDette, depenses,
/// conditionnements) sont volontairement absentes du fichier.
Map<String, dynamic> _sauvegardeV1({
  required List<Map<String, dynamic>> produits,
  required List<Map<String, dynamic>> transactions,
  required List<Map<String, dynamic>> dettes,
}) => {
  'formatVersion': 1,
  'exporteLe': '2026-01-04T10:00:00.000',
  'produits': produits,
  'transactions': transactions,
  'dettes': dettes,
};

Future<File> _ecrireSauvegarde(
  Directory dossier,
  Map<String, dynamic> contenu,
  String nom,
) async {
  final fichier = File('${dossier.path}/$nom');
  await fichier.writeAsString(jsonEncode(contenu));
  return fichier;
}

/// État local complet : deux produits locaux (dont un avec deux formats),
/// ainsi que des enregistrements dans les quatre autres boxes.
Future<void> _remplirEtatLocal() async {
  await HiveService.produitsBox.put(
    'prod-local-1',
    Produit(
      id: 'prod-local-1',
      nom: 'Riz local',
      prixAchat: 100,
      prixVente: 150,
      stockActuel: 8,
      devise: 'XOF',
      dateCreation: DateTime(2026, 1, 1, 8),
      synchronise: true,
    ),
  );
  await HiveService.produitsBox.put(
    'prod-local-2',
    Produit(
      id: 'prod-local-2',
      nom: 'Sucre local',
      prixAchat: 40,
      prixVente: 75,
      stockActuel: 12,
      devise: 'XOF',
      dateCreation: DateTime(2026, 1, 1, 9),
    ),
  );

  await HiveService.conditionnementsBox.put(
    'cond-local-1-unite',
    Conditionnement(
      id: 'cond-local-1-unite',
      produitId: 'prod-local-1',
      nom: 'Unité',
      quantiteEnUniteBase: 1,
      prixVente: 150,
      parDefaut: true,
      devise: 'XOF',
    ),
  );
  await HiveService.conditionnementsBox.put(
    'cond-local-1-casier',
    Conditionnement(
      id: 'cond-local-1-casier',
      produitId: 'prod-local-1',
      nom: 'Casier',
      quantiteEnUniteBase: 12,
      prixVente: 1800,
      parDefaut: false,
      devise: 'XOF',
    ),
  );
  await HiveService.conditionnementsBox.put(
    'cond-local-2-unite',
    Conditionnement(
      id: 'cond-local-2-unite',
      produitId: 'prod-local-2',
      nom: 'Sachet',
      quantiteEnUniteBase: 1,
      prixVente: 75,
      parDefaut: true,
      devise: 'XOF',
    ),
  );

  await HiveService.transactionsBox.put(
    'txn-local',
    model.Transaction(
      id: 'txn-local',
      date: DateTime(2026, 1, 3, 11, 30),
      itemsVendus: [],
      montantTotal: 150,
      margeBrute: 50,
      devise: 'XOF',
    ),
  );

  await HiveService.dettesBox.put(
    'dette-locale',
    Dette(
      id: 'dette-locale',
      nomClient: 'Kouassi',
      telephone: '+2250700000001',
      montantDu: 3000,
      dateDette: DateTime(2026, 1, 2, 9),
      devise: 'XOF',
      montantInitial: 3000,
      note: 'Note locale',
      synchronise: true,
      transactionId: 'txn-local',
      deviceId: 'appareil-local',
      lastModified: DateTime(2026, 1, 2, 9, 5),
    ),
  );

  await HiveService.paiementsDetteBox.put(
    'pm-local',
    PaiementDette(
      id: 'pm-local',
      detteId: 'dette-locale',
      montant: 1000,
      date: DateTime(2026, 1, 7, 10),
      devise: 'XOF',
      deviceId: 'appareil-local',
      lastModified: DateTime(2026, 1, 7, 10, 1),
    ),
  );

  await HiveService.depensesBox.put(
    'dep-local',
    Depense(
      id: 'dep-local',
      libelle: 'Transport',
      montant: 500,
      date: DateTime(2026, 1, 6),
      categorie: CategorieDepense.transport,
      devise: 'XOF',
    ),
  );
}

Map<String, Map<String, dynamic>> _instantaneBox<T>(
  Box<T> box,
  Map<String, dynamic> Function(T) versJson,
) {
  final cles = box.keys.cast<String>().toList()..sort();
  return {for (final cle in cles) cle: versJson(box.get(cle) as T)};
}

Map<String, Map<String, Map<String, dynamic>>> _instantaneSixBoxes() => {
  'produits': _instantaneBox(HiveService.produitsBox, (p) => p.versJson()),
  'conditionnements': _instantaneBox(
    HiveService.conditionnementsBox,
    (c) => c.versJson(),
  ),
  'dettes': _instantaneBox(HiveService.dettesBox, (d) => d.versJson()),
  'paiementsDette': _instantaneBox(
    HiveService.paiementsDetteBox,
    (p) => p.versJson(),
  ),
  'transactions': _instantaneBox(
    HiveService.transactionsBox,
    (t) => t.versJson(),
  ),
  'depenses': _instantaneBox(HiveService.depensesBox, (d) => d.versJson()),
};

Future<RestaurationSauvegardeEchoueeException> _restaurerAvecEchec(
  File fichier,
  String etape,
) async {
  RestaurationSauvegardeEchoueeException? echec;
  try {
    await BackupService().restaurer(
      fichier,
      remplacer: true,
      echecApresEtape: etape,
    );
  } on RestaurationSauvegardeEchoueeException catch (e) {
    echec = e;
  }
  expect(
    echec,
    isNotNull,
    reason: 'La restauration devait échouer après « $etape ».',
  );
  return echec!;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'caisse_de_poche_rollback_b4abis_test',
    );
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir);
    await Hive.close();
    HiveService.reinitialiserPourTest();
    await HiveService.init();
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

  test(
    'rollback v1 en remplacement après échec au nettoyage des '
    'conditionnements orphelins : les six boxes retrouvent leur état exact',
    () async {
      await _remplirEtatLocal();
      final avant = _instantaneSixBoxes();
      final fichier = await _ecrireSauvegarde(
        tempDir,
        _sauvegardeV1(
          produits: [_produitJson('p-importe', nom: 'Importe')],
          transactions: [_transactionJson('t-importe')],
          dettes: [_detteJson('d-importe')],
        ),
        'v1_rollback_orphelins.json',
      );

      final echec = await _restaurerAvecEchec(
        fichier,
        'nettoyage_conditionnements_orphelins',
      );

      expect(echec.donneesRestaurees, isTrue);
      expect(
        echec.cause.toString(),
        contains('nettoyage_conditionnements_orphelins'),
      );
      expect(HiveService.produitsBox.containsKey('p-importe'), isFalse);
      expect(HiveService.transactionsBox.containsKey('t-importe'), isFalse);
      expect(HiveService.dettesBox.containsKey('d-importe'), isFalse);
      expect(
        HiveService.conditionnementsBox.get('cond-local-1-unite'),
        isNotNull,
      );
      expect(
        HiveService.conditionnementsBox.get('cond-local-1-casier'),
        isNotNull,
      );
      expect(
        HiveService.conditionnementsBox.get('cond-local-2-unite'),
        isNotNull,
      );
      expect(HiveService.produitsBox.get('prod-local-1'), isNotNull);
      expect(HiveService.produitsBox.get('prod-local-2'), isNotNull);
      expect(HiveService.paiementsDetteBox.get('pm-local'), isNotNull);
      expect(HiveService.depensesBox.get('dep-local'), isNotNull);
      expect(_instantaneSixBoxes(), equals(avant));
    },
  );

  test('rollback v1 en remplacement après échec à l’élagage : les six boxes '
      'retrouvent leur état exact', () async {
    await _remplirEtatLocal();
    final avant = _instantaneSixBoxes();
    final fichier = await _ecrireSauvegarde(
      tempDir,
      _sauvegardeV1(
        produits: [_produitJson('p-importe', nom: 'Importe')],
        transactions: [_transactionJson('t-importe')],
        dettes: [_detteJson('d-importe')],
      ),
      'v1_rollback_elagage.json',
    );

    final echec = await _restaurerAvecEchec(fichier, 'elagage');

    expect(echec.donneesRestaurees, isTrue);
    expect(echec.cause.toString(), contains('elagage'));
    expect(HiveService.produitsBox.containsKey('p-importe'), isFalse);
    expect(HiveService.transactionsBox.containsKey('t-importe'), isFalse);
    expect(HiveService.dettesBox.containsKey('d-importe'), isFalse);
    expect(
      HiveService.conditionnementsBox.get('cond-local-1-unite'),
      isNotNull,
    );
    expect(
      HiveService.conditionnementsBox.get('cond-local-1-casier'),
      isNotNull,
    );
    expect(
      HiveService.conditionnementsBox.get('cond-local-2-unite'),
      isNotNull,
    );
    expect(HiveService.produitsBox.get('prod-local-1'), isNotNull);
    expect(HiveService.produitsBox.get('prod-local-2'), isNotNull);
    expect(HiveService.paiementsDetteBox.get('pm-local'), isNotNull);
    expect(HiveService.depensesBox.get('dep-local'), isNotNull);
    expect(_instantaneSixBoxes(), equals(avant));
  });
}
