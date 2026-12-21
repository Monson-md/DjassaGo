// Mission B4a (I8 + verrou partagé) : plafond métier des paiements de dette,
// compensation des écritures et sérialisation avec l'annulation de vente.

import 'dart:io';

import 'package:caisse_de_poche/config/hive_boxes.dart';
import 'package:caisse_de_poche/models/dette.dart';
import 'package:caisse_de_poche/models/item_vendu.dart';
import 'package:caisse_de_poche/models/produit.dart';
import 'package:caisse_de_poche/services/caisse_service.dart';
import 'package:caisse_de_poche/services/conditionnement_service.dart';
import 'package:caisse_de_poche/services/dette_service.dart';
import 'package:caisse_de_poche/services/hive_service.dart';
import 'package:caisse_de_poche/services/produit_service.dart';
import 'package:caisse_de_poche/utils/verrou_operations.dart';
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

Future<bool> _tentePaiement(
  DetteService service,
  Dette dette,
  double montant,
) async {
  try {
    await service.enregistrerPaiement(dette, montant);
    return true;
  } on PaiementInvalideException {
    return false;
  }
}

ItemVendu _item(Produit produit, int quantite) => ItemVendu(
  produitId: produit.id,
  nomProduit: produit.nom,
  quantite: quantite,
  prixUnitaireVente: produit.prixVente,
  prixUnitaireAchat: produit.prixAchat,
);

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('caisse_de_poche_b4a_i8');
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

  Future<Dette> dette(double montant) => DetteService().ajouter(
    nomClient: 'Awa',
    telephone: '+2250700000001',
    montantDu: montant,
    devise: 'XOF',
  );

  test('paiements partiel, exact puis dette soldée', () async {
    final service = DetteService();
    final d = await dette(1000);

    await service.enregistrerPaiement(d, 400);
    expect(d.montantDu, 600);
    expect(d.montantDuMineur, 600);
    expect(d.statut, StatutDette.partiellementPayee);

    await service.enregistrerPaiement(d, 600);
    expect(d.montantDu, 0);
    expect(d.montantDuMineur, 0);
    expect(d.statut, StatutDette.payee);
    expect(service.paiementsPour(d.id), hasLength(2));
  });

  test(
    'refus du dépassement : solde, historique et encaissements inchangés',
    () async {
      final service = DetteService();
      final caisse = CaisseService();
      final d = await dette(1000);
      await service.enregistrerPaiement(d, 300);
      final encaissementsAvant = caisse.encaissementsDuJourMineur();

      await expectLater(
        service.enregistrerPaiement(d, 800),
        throwsA(
          isA<PaiementInvalideException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('Le montant dépasse le restant dû'),
              contains('FCFA'),
            ),
          ),
        ),
      );

      final enBase = HiveService.dettesBox.get(d.id)!;
      expect(enBase.montantDu, 700);
      expect(enBase.montantDuMineur, 700);
      expect(enBase.statut, StatutDette.partiellementPayee);
      expect(service.paiementsPour(d.id).single.montant, 300);
      expect(caisse.encaissementsDuJourMineur(), encaissementsAvant);
    },
  );

  test(
    'refus sur dette soldée, montants nul, négatif, NaN et infini',
    () async {
      final service = DetteService();
      final d = await dette(1000);
      await service.enregistrerPaiement(d, 1000);

      await expectLater(
        service.enregistrerPaiement(d, 1),
        throwsA(
          isA<PaiementInvalideException>().having(
            (e) => e.message,
            'message',
            contains('déjà soldée'),
          ),
        ),
      );

      final autre = await dette(500);
      for (final montant in [0.0, -10.0, double.nan, double.infinity]) {
        await expectLater(
          service.enregistrerPaiement(autre, montant),
          throwsA(isA<PaiementInvalideException>()),
        );
      }
      expect(HiveService.dettesBox.get(autre.id)!.montantDu, 500);
      expect(service.paiementsPour(autre.id), isEmpty);
    },
  );

  test(
    'deux paiements concurrents dont la somme dépasse : un seul passe',
    () async {
      final service = DetteService();
      final d = await dette(1000);

      final resultats = await Future.wait([
        _tentePaiement(service, d, 700),
        _tentePaiement(service, d, 700),
      ]);
      expect(resultats.where((ok) => ok), hasLength(1));

      final paiements = service.paiementsPour(d.id);
      expect(paiements, hasLength(1));
      expect(paiements.single.montant, 700);
      expect(HiveService.dettesBox.get(d.id)!.montantDu, 300);
      expect(CaisseService().encaissementsDuJourMineur(), 700);
    },
  );

  test(
    'instance de dette périmée : le restant dû réel est relu sous verrou',
    () async {
      final service = DetteService();
      final d = await dette(1000);
      final ancienne = Dette.depuisJson(d.versJson());

      await service.enregistrerPaiement(d, 800);
      final ok = await _tentePaiement(service, ancienne, 300);

      expect(ok, isFalse);
      expect(HiveService.dettesBox.get(d.id)!.montantDu, 200);
      expect(service.paiementsPour(d.id), hasLength(1));
    },
  );

  test(
    'ancienne dette dont montantDuMineur vaut 0 : restant recalculé',
    () async {
      final service = DetteService();
      final legacy = Dette(
        id: 'legacy',
        nomClient: 'Koffi',
        telephone: '',
        montantDu: 1000,
        devise: 'XOF',
        dateDette: DateTime(2026),
        montantDuMineur: 0,
        montantInitialMineur: 0,
      );
      await HiveService.dettesBox.put(legacy.id, legacy);

      await service.enregistrerPaiement(legacy, 400);
      expect(HiveService.dettesBox.get('legacy')!.montantDuMineur, 600);

      final ok = await _tentePaiement(service, legacy, 700);
      expect(ok, isFalse);
      expect(HiveService.dettesBox.get('legacy')!.montantDuMineur, 600);
    },
  );

  test(
    'échec de la seconde écriture : dette restaurée, aucun paiement fantôme',
    () async {
      final service = DetteService(
        echecApresEtape: (etape) {
          if (etape == 'paiement_ecrit') {
            throw Exception('disque plein simulé');
          }
        },
      );
      final d = await dette(1000);

      await expectLater(
        service.enregistrerPaiement(d, 400),
        throwsA(isA<Exception>()),
      );

      final enBase = HiveService.dettesBox.get(d.id)!;
      expect(enBase.montantDu, 1000);
      expect(enBase.montantDuMineur, 1000);
      expect(enBase.statut, StatutDette.enCours);
      expect(HiveService.paiementsDetteBox.values, isEmpty);
      expect(CaisseService().encaissementsDuJourMineur(), 0);
    },
  );

  test(
    'paiement concurrent à l’annulation, annulation prioritaire : paiement refusé',
    () async {
      final produitService = ProduitService();
      final caisse = CaisseService(produitService: produitService);
      final detteService = DetteService();
      final produit = await produitService.ajouter(
        nom: 'Riz',
        prixAchat: 500,
        prixVente: 1000,
        stockActuel: 10,
        devise: 'XOF',
      );
      final vente = await caisse.finaliserVenteACredit(
        panier: [_item(produit, 2)],
        devise: 'XOF',
        nomClient: 'Awa',
        telephone: '+2250700000001',
      );
      final d = detteService.listerToutes().single;

      final annulation = caisse.annulerTransaction(
        transactionId: vente.id,
        motif: 'test',
      );
      await Future<void>.delayed(Duration.zero);
      final paiement = detteService.enregistrerPaiement(d, 500);

      await annulation;
      await expectLater(paiement, throwsA(isA<PaiementInvalideException>()));

      expect(HiveService.transactionsBox.get(vente.id)!.annulee, isTrue);
      expect(HiveService.dettesBox.get(d.id), isNull);
      expect(HiveService.paiementsDetteBox.values, isEmpty);
      expect(HiveService.produitsBox.get(produit.id)!.stockActuel, 10);
    },
  );

  test(
    'paiement concurrent à l’annulation, paiement prioritaire : annulation refusée',
    () async {
      final produitService = ProduitService();
      final caisse = CaisseService(produitService: produitService);
      final detteService = DetteService();
      final produit = await produitService.ajouter(
        nom: 'Huile',
        prixAchat: 500,
        prixVente: 1000,
        stockActuel: 10,
        devise: 'XOF',
      );
      final vente = await caisse.finaliserVenteACredit(
        panier: [_item(produit, 2)],
        devise: 'XOF',
        nomClient: 'Awa',
        telephone: '+2250700000001',
      );
      final d = detteService.listerToutes().single;

      final paiement = detteService.enregistrerPaiement(d, 500);
      await Future<void>.delayed(Duration.zero);
      final annulation = caisse.annulerTransaction(
        transactionId: vente.id,
        motif: 'test',
      );

      await paiement;
      await expectLater(
        annulation,
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('paiements ont déjà été reçus'),
          ),
        ),
      );

      expect(HiveService.transactionsBox.get(vente.id)!.annulee, isFalse);
      expect(HiveService.dettesBox.get(d.id)!.montantDu, 1500);
      expect(HiveService.paiementsDetteBox.values, hasLength(1));
      expect(HiveService.produitsBox.get(produit.id)!.stockActuel, 8);
    },
  );

  test('aucune opération verrouillée ne se bloque elle-même', () async {
    final produitService = ProduitService();
    final caisse = CaisseService(produitService: produitService);
    final detteService = DetteService();
    final condService = ConditionnementService();
    final produit = await produitService.ajouter(
      nom: 'Sucre',
      prixAchat: 300,
      prixVente: 600,
      stockActuel: 20,
      devise: 'XOF',
    );
    await condService.ajouter(
      produitId: produit.id,
      nom: 'Sachet',
      quantiteEnUniteBase: 1,
      prixVente: 600,
      devise: 'XOF',
      parDefaut: true,
    );

    await caisse
        .finaliserVente(panier: [_item(produit, 1)], devise: 'XOF')
        .timeout(const Duration(seconds: 5));
    final venteCreditAnnulee = await caisse
        .finaliserVenteACredit(
          panier: [_item(produit, 1)],
          devise: 'XOF',
          nomClient: 'Awa',
          telephone: '+2250700000001',
        )
        .timeout(const Duration(seconds: 5));
    await caisse
        .annulerTransaction(transactionId: venteCreditAnnulee.id, motif: 'test')
        .timeout(const Duration(seconds: 5));
    final venteCredit = await caisse
        .finaliserVenteACredit(
          panier: [_item(produit, 1)],
          devise: 'XOF',
          nomClient: 'Awa',
          telephone: '+2250700000001',
        )
        .timeout(const Duration(seconds: 5));
    final d = detteService.listerToutes().firstWhere(
      (dette) => dette.transactionId == venteCredit.id,
    );
    await detteService
        .enregistrerPaiement(d, 100)
        .timeout(const Duration(seconds: 5));
    await produitService
        .supprimer(produit.id)
        .timeout(const Duration(seconds: 5));
    await condService.reparerOrphelins().timeout(const Duration(seconds: 5));
    await VerrouOperations.executer(
      () async {},
    ).timeout(const Duration(seconds: 5));
  });
}
