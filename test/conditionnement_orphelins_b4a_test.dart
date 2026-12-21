// Mission B4a (I5) : suppression produit + conditionnements, restauration
// avec remplacement, réparation des orphelins et concurrence vente/suppression.

import 'dart:convert';
import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/models/conditionnement.dart';
import 'package:caisse_de_poche/models/item_vendu.dart';
import 'package:caisse_de_poche/models/produit.dart';
import 'package:caisse_de_poche/services/backup_service.dart';
import 'package:caisse_de_poche/services/caisse_service.dart';
import 'package:caisse_de_poche/services/conditionnement_service.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:caisse_de_poche/services/produit_service.dart';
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

Map<String, dynamic> _conditionnementJson(String id, String produitId) => {
  'id': id,
  'produitId': produitId,
  'nom': 'Unité',
  'quantiteEnUniteBase': 1,
  'prixVente': 700,
  'parDefaut': true,
  'devise': 'XOF',
  'prixVenteMineur': 700,
  'deviceId': '',
  'lastModified': null,
};

Map<String, dynamic> _sauvegarde({
  required int version,
  required List<Map<String, dynamic>> produits,
  List<Map<String, dynamic>>? conditionnements,
}) => {
  'formatVersion': version,
  'exporteLe': '2026-01-04T10:00:00.000',
  'produits': produits,
  'transactions': <Map<String, dynamic>>[],
  'dettes': <Map<String, dynamic>>[],
  'conditionnements': ?conditionnements,
};

Future<File> _ecrire(
  Directory dir,
  String nom,
  Map<String, dynamic> json,
) async {
  final fichier = File('${dir.path}/$nom');
  await fichier.writeAsString(jsonEncode(json));
  return fichier;
}

ItemVendu _item(Produit produit, int quantite) => ItemVendu(
  produitId: produit.id,
  nomProduit: produit.nom,
  quantite: quantite,
  prixUnitaireVente: produit.prixVente,
  prixUnitaireAchat: produit.prixAchat,
  quantiteEnUniteBase: 1,
);

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('caisse_de_poche_b4a_i5');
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

  Future<(Produit, Conditionnement)> preparer(
    ProduitService produitService,
    ConditionnementService condService,
    String nom,
  ) async {
    final produit = await produitService.ajouter(
      nom: nom,
      prixAchat: 500,
      prixVente: 700,
      stockActuel: 10,
      devise: 'XOF',
    );
    final format = await condService.ajouter(
      produitId: produit.id,
      nom: 'Unité',
      quantiteEnUniteBase: 1,
      prixVente: 700,
      devise: 'XOF',
      parDefaut: true,
    );
    return (produit, format);
  }

  test(
    'supprimer un produit retire tous ses formats et seulement les siens',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final (p1, c1) = await preparer(produitService, condService, 'Riz');
      final (p2, c2) = await preparer(produitService, condService, 'Huile');
      final c1bis = await condService.ajouter(
        produitId: p1.id,
        nom: 'Casier',
        quantiteEnUniteBase: 10,
        prixVente: 7000,
        devise: 'XOF',
      );

      await produitService.supprimer(p1.id);

      expect(HiveService.produitsBox.get(p1.id), isNull);
      expect(HiveService.conditionnementsBox.get(c1.id), isNull);
      expect(HiveService.conditionnementsBox.get(c1bis.id), isNull);
      expect(HiveService.produitsBox.get(p2.id), isNotNull);
      expect(HiveService.conditionnementsBox.get(c2.id), isNotNull);
    },
  );

  test(
    'échec après suppression des formats : produit conservé, formats restaurés, aucun orphelin',
    () async {
      final condService = ConditionnementService();
      final produitService = ProduitService(
        echecApresEtape: (etape) {
          if (etape == 'conditionnements_supprimes') {
            throw Exception('échec simulé avant suppression du produit');
          }
        },
      );
      final (p, c) = await preparer(produitService, condService, 'Riz');

      await expectLater(
        produitService.supprimer(p.id),
        throwsA(isA<Exception>()),
      );

      expect(HiveService.produitsBox.get(p.id), isNotNull);
      expect(HiveService.conditionnementsBox.get(c.id), isNotNull);
      final idsProduits = HiveService.produitsBox.keys.cast<String>().toSet();
      expect(
        HiveService.conditionnementsBox.values
            .where((c) => !idsProduits.contains(c.produitId))
            .toList(),
        isEmpty,
      );
    },
  );

  test(
    'restauration v1 en remplacement : formats des produits disparus retirés, produit conservé intact',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final (pKeep, cKeep) = await preparer(
        produitService,
        condService,
        'À garder',
      );
      final (pGone, cGone) = await preparer(
        produitService,
        condService,
        'À retirer',
      );
      final fichier = await _ecrire(
        tempDir,
        'v1.json',
        _sauvegarde(
          version: 1,
          produits: [_produitJson(pKeep.id, nom: 'À garder')],
        ),
      );

      await BackupService().restaurer(fichier, remplacer: true);

      expect(HiveService.produitsBox.get(pKeep.id), isNotNull);
      expect(HiveService.conditionnementsBox.get(cKeep.id), isNotNull);
      expect(HiveService.produitsBox.get(pGone.id), isNull);
      expect(HiveService.conditionnementsBox.get(cGone.id), isNull);
    },
  );

  test(
    'import fusionné : aucun format local supprimé, référence invalide toujours refusée',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final (pLocal, cLocal) = await preparer(
        produitService,
        condService,
        'Local',
      );
      final fichier = await _ecrire(
        tempDir,
        'fusion.json',
        _sauvegarde(
          version: BackupService.formatVersion,
          produits: [_produitJson('p-import')],
          conditionnements: [_conditionnementJson('c-import', 'p-import')],
        ),
      );

      await BackupService().restaurer(fichier, remplacer: false);

      expect(HiveService.conditionnementsBox.get(cLocal.id), isNotNull);
      expect(HiveService.conditionnementsBox.get('c-import'), isNotNull);

      final invalide = await _ecrire(
        tempDir,
        'invalide.json',
        _sauvegarde(
          version: BackupService.formatVersion,
          produits: [_produitJson('p-import-2')],
          conditionnements: [
            _conditionnementJson('c-orphelin', 'produit-absent'),
          ],
        ),
      );
      await expectLater(
        BackupService().restaurer(invalide, remplacer: false),
        throwsA(isA<SauvegardeInvalideException>()),
      );
      expect(HiveService.conditionnementsBox.get('c-import'), isNotNull);
      expect(HiveService.produitsBox.get(pLocal.id), isNotNull);
    },
  );

  test(
    'reparerOrphelins est idempotente, conserve les formats valides et rend l’export restaurable',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final (p, c) = await preparer(produitService, condService, 'Riz');
      await HiveService.conditionnementsBox.put(
        'orphelin',
        Conditionnement(
          id: 'orphelin',
          produitId: 'produit-disparu',
          nom: 'Unité',
          quantiteEnUniteBase: 1,
          prixVente: 700,
          parDefaut: true,
          devise: 'XOF',
        ),
      );

      expect(await condService.reparerOrphelins(), 1);
      expect(await condService.reparerOrphelins(), 0);
      expect(HiveService.conditionnementsBox.get(c.id), isNotNull);
      expect(HiveService.conditionnementsBox.get('orphelin'), isNull);
      expect(HiveService.produitsBox.get(p.id), isNotNull);

      final backup = BackupService();
      final export = await backup.exporter();
      await backup.restaurer(export, remplacer: true);
      expect(HiveService.conditionnementsBox.get(c.id), isNotNull);
    },
  );

  test(
    'vente concurrente à une suppression : vente puis suppression reste cohérente',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final caisse = CaisseService(produitService: produitService);
      final (p, c) = await preparer(produitService, condService, 'Riz');

      final vente = caisse.finaliserVente(panier: [_item(p, 2)], devise: 'XOF');
      await Future<void>.delayed(Duration.zero);
      final suppression = produitService.supprimer(p.id);

      await vente;
      await suppression;
      expect(HiveService.transactionsBox.values, hasLength(1));
      expect(HiveService.produitsBox.get(p.id), isNull);
      expect(HiveService.conditionnementsBox.get(c.id), isNull);
    },
  );

  test(
    'vente concurrente à une suppression : suppression puis vente échoue proprement',
    () async {
      final produitService = ProduitService();
      final condService = ConditionnementService();
      final caisse = CaisseService(produitService: produitService);
      final (p, c) = await preparer(produitService, condService, 'Riz');

      final suppression = produitService.supprimer(p.id);
      await Future<void>.delayed(Duration.zero);
      final vente = caisse.finaliserVente(panier: [_item(p, 2)], devise: 'XOF');

      await suppression;
      await expectLater(vente, throwsA(isA<Exception>()));
      expect(HiveService.transactionsBox.values, isEmpty);
      expect(HiveService.produitsBox.get(p.id), isNull);
      expect(HiveService.conditionnementsBox.get(c.id), isNull);
    },
  );
}
