import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/conditionnement.dart';
import '../models/produit.dart';
import '../utils/verrou_operations.dart';
import 'device_id_service.dart';
import 'hive_service.dart';

/// Gère le CRUD des produits ainsi que les mouvements de stock.
class ProduitService {
  static const _uuid = Uuid();

  /// Point d'injection réservé aux tests : permet de simuler un échec après
  /// la suppression des conditionnements pour vérifier la compensation.
  @visibleForTesting
  final void Function(String etape)? echecApresEtape;

  ProduitService({this.echecApresEtape});

  List<Produit> listerTous() {
    return HiveService.produitsBox.values.toList()
      ..sort((a, b) => a.nom.compareTo(b.nom));
  }

  List<Produit> listerEnRupture() {
    return listerTous().where((p) => p.enRupture).toList();
  }

  List<Produit> listerStockFaible() {
    return listerTous().where((p) => p.stockFaible).toList();
  }

  Produit? trouverParId(String id) {
    try {
      return HiveService.produitsBox.values.firstWhere((p) => p.id == id);
    } catch (_) {
      return null;
    }
  }

  Future<Produit> ajouter({
    required String nom,
    required double prixAchat,
    required double prixVente,
    required int stockActuel,
    required String devise,
    String uniteBase = 'unité',
  }) async {
    final produit = Produit(
      id: _uuid.v4(),
      nom: nom,
      prixAchat: prixAchat,
      prixVente: prixVente,
      stockActuel: stockActuel,
      devise: devise,
      deviceId: DeviceIdService.obtenir(),
      lastModified: DateTime.now(),
      uniteBase: uniteBase,
    );
    await HiveService.produitsBox.put(produit.id, produit);
    return produit;
  }

  Future<void> modifier(Produit produit) async {
    produit.dateModification = DateTime.now();
    produit.deviceId = DeviceIdService.obtenir();
    produit.lastModified = DateTime.now();
    await produit.save();
  }

  /// Supprime le produit et tous ses conditionnements en une seule opération
  /// sérialisée avec les ventes, annulations et paiements. Les formats sont
  /// retirés d'abord : si une étape échoue, les formats déjà supprimés sont
  /// compensés tant que le produit existe encore. Un produit sans format est
  /// acceptable (format synthétique), un format orphelin ne l'est jamais.
  Future<void> supprimer(String id) {
    return VerrouOperations.executer(() async {
      final formats = HiveService.conditionnementsBox.values
          .where((c) => c.produitId == id)
          .toList();
      final supprimes = <Conditionnement>[];
      try {
        for (final format in formats) {
          await HiveService.conditionnementsBox.delete(format.id);
          supprimes.add(format);
        }
        echecApresEtape?.call('conditionnements_supprimes');
        await HiveService.produitsBox.delete(id);
      } on Object catch (erreur) {
        if (HiveService.produitsBox.containsKey(id) && supprimes.isNotEmpty) {
          try {
            await HiveService.conditionnementsBox.putAll({
              for (final format in supprimes) format.id: format,
            });
          } on Object catch (erreurCompensation) {
            throw StateError(
              "Échec de la suppression du produit ($erreur) ; "
              'restauration de ses formats impossible '
              "($erreurCompensation). Le produit existe encore, sans format.",
            );
          }
        }
        rethrow;
      }
    });
  }

  /// Décrémente le stock lors d'une vente. Lève une exception si le stock
  /// disponible est insuffisant.
  Future<void> decrementerStock(String produitId, int quantite) async {
    final produit = trouverParId(produitId);
    if (produit == null) {
      throw Exception('Produit introuvable');
    }
    if (produit.stockActuel < quantite) {
      throw Exception('Stock insuffisant pour ${produit.nom}');
    }
    produit.stockActuel -= quantite;
    produit.deviceId = DeviceIdService.obtenir();
    produit.lastModified = DateTime.now();
    await produit.save();
  }

  /// Réapprovisionne le stock (achat/livraison).
  Future<void> reapprovisionner(String produitId, int quantite) async {
    final produit = trouverParId(produitId);
    if (produit == null) {
      throw Exception('Produit introuvable');
    }
    produit.stockActuel += quantite;
    produit.deviceId = DeviceIdService.obtenir();
    produit.lastModified = DateTime.now();
    await produit.save();
  }
}
