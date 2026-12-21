import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/hive_boxes.dart';
import '../models/dette.dart';
import '../models/paiement_dette.dart';
import '../utils/devises_disponibles.dart';
import '../utils/indicatifs_telephoniques.dart';
import '../utils/money.dart';
import '../utils/telephone.dart';
import '../utils/verrou_operations.dart';
import 'device_id_service.dart';
import 'hive_service.dart';

/// Paiement refusé avant toute écriture : montant invalide, dette absente ou
/// déjà soldée, ou montant supérieur au restant dû. Le message est destiné
/// à être affiché tel quel à l'utilisateur.
class PaiementInvalideException implements Exception {
  final String message;

  const PaiementInvalideException(this.message);

  @override
  String toString() => message;
}

/// Gère le carnet de dettes : CRUD, paiements, et génération de messages
/// de relance prêts à être envoyés par WhatsApp ou SMS.
class DetteService {
  static const _uuid = Uuid();

  /// Point d'injection réservé aux tests : permet de simuler un échec après
  /// l'écriture du paiement pour vérifier la compensation.
  @visibleForTesting
  final void Function(String etape)? echecApresEtape;

  DetteService({this.echecApresEtape});

  List<Dette> listerToutes() {
    return HiveService.dettesBox.values.toList()
      ..sort((a, b) => b.dateDette.compareTo(a.dateDette));
  }

  List<Dette> listerEnCours() {
    return listerToutes().where((d) => d.statut != StatutDette.payee).toList();
  }

  /// Retrouve la dette générée par une vente à crédit (voir
  /// CaisseService.finaliserVenteACredit / annulerTransaction). `null` si la
  /// transaction n'a pas de dette liée, ou si elle a déjà été supprimée.
  Dette? trouverParTransactionId(String transactionId) {
    try {
      return HiveService.dettesBox.values.firstWhere(
        (d) => d.transactionId == transactionId,
      );
    } catch (_) {
      return null;
    }
  }

  double totalDettesEnCours() {
    return listerEnCours().fold<double>(0, (s, d) => s + d.montantDu);
  }

  /// Indicatif téléphonique du pays choisi à l'onboarding (voir Phase 6 /
  /// lib/utils/telephone.dart). Repli par pays si l'installation a fait
  /// l'onboarding avant l'introduction de ce réglage.
  String _indicatifPaysActuel() {
    final box = HiveService.parametresBox;
    final stocke = box.get(ParametresKeys.indicatifPays) as String?;
    if (stocke != null) return stocke;
    final codePays =
        box.get(ParametresKeys.paysCode, defaultValue: 'CI') as String;
    return indicatifPourPays(codePays);
  }

  Future<Dette> ajouter({
    required String nomClient,
    required String telephone,
    required double montantDu,
    required String devise,
    DateTime? dateDette,
    String? note,
    String? transactionId,
  }) async {
    final dette = Dette(
      id: _uuid.v4(),
      nomClient: nomClient,
      telephone: normaliserTelephone(telephone, _indicatifPaysActuel()),
      montantDu: montantDu,
      dateDette: dateDette ?? DateTime.now(),
      devise: devise,
      note: note,
      transactionId: transactionId,
      deviceId: DeviceIdService.obtenir(),
      lastModified: DateTime.now(),
    );
    await HiveService.dettesBox.put(dette.id, dette);
    return dette;
  }

  /// Enregistre un paiement (total ou partiel) contre une dette. Contrairement
  /// au chiffre d'affaires (reconnu au moment de la vente à crédit), ceci est
  /// un encaissement pur : il ne doit jamais être recompté comme une vente.
  /// Un [PaiementDette] immuable est conservé pour l'historique et pour le
  /// calcul des encaissements du jour (voir CaisseService.encaissementsDuJourMineur).
  ///
  /// Refuse (sans aucune écriture) un montant non fini, non positif ou
  /// supérieur au restant dû courant. La dette est relue par son identifiant
  /// sous le verrou global : l'instance fournie par l'appelant peut être
  /// périmée. L'écriture « dette + paiement » est compensée si la seconde
  /// écriture échoue, pour ne jamais laisser de solde réduit sans paiement ni
  /// de paiement sans solde mis à jour.
  Future<void> enregistrerPaiement(Dette dette, double montantPaye) {
    return VerrouOperations.executer(() async {
      final actuelle = HiveService.dettesBox.get(dette.id);
      if (actuelle == null) {
        throw const PaiementInvalideException("Cette dette n'existe plus.");
      }

      final decimales = decimalesPourCodeIso(actuelle.devise);
      final restantMineur = _restantMineur(actuelle, decimales);
      if (actuelle.statut == StatutDette.payee || restantMineur <= 0) {
        throw const PaiementInvalideException('Cette dette est déjà soldée.');
      }
      if (!montantPaye.isFinite || montantPaye <= 0) {
        throw const PaiementInvalideException(
          'Le montant doit être strictement positif.',
        );
      }

      final montantMineur = versUnitesMineures(montantPaye, decimales);
      if (montantMineur <= 0) {
        throw const PaiementInvalideException(
          'Le montant doit être strictement positif.',
        );
      }
      if (montantMineur > restantMineur) {
        final symbole =
            devisesParCodeIso[actuelle.devise]?.symbole ?? actuelle.devise;
        final restant = formaterMontantMineur(
          restantMineur,
          decimales: decimales,
          symbole: symbole,
        );
        throw PaiementInvalideException(
          'Le montant dépasse le restant dû ($restant).',
        );
      }

      final nouveauRestantMineur = restantMineur - montantMineur;
      final maintenant = DateTime.now();
      final deviceId = DeviceIdService.obtenir();
      final misAJour = Dette.depuisJson(actuelle.versJson());
      misAJour.definirMontantDu(
        depuisUnitesMineures(nouveauRestantMineur, decimales),
      );
      misAJour.statut = nouveauRestantMineur <= 0
          ? StatutDette.payee
          : StatutDette.partiellementPayee;
      misAJour.deviceId = deviceId;
      misAJour.lastModified = maintenant;

      final paiement = PaiementDette(
        id: _uuid.v4(),
        detteId: misAJour.id,
        montant: depuisUnitesMineures(montantMineur, decimales),
        date: maintenant,
        devise: misAJour.devise,
        montantMineur: montantMineur,
        deviceId: deviceId,
        lastModified: maintenant,
      );

      var detteEcrit = false;
      var paiementTente = false;
      try {
        await HiveService.dettesBox.put(misAJour.id, misAJour);
        detteEcrit = true;
        paiementTente = true;
        await HiveService.paiementsDetteBox.put(paiement.id, paiement);
        echecApresEtape?.call('paiement_ecrit');
      } on Object catch (erreur) {
        final compensationsEchouees = <String>[];
        if (paiementTente) {
          try {
            await HiveService.paiementsDetteBox.delete(paiement.id);
          } on Object {
            compensationsEchouees.add('suppression du paiement');
          }
        }
        if (detteEcrit) {
          try {
            await HiveService.dettesBox.put(actuelle.id, actuelle);
          } on Object {
            compensationsEchouees.add('restauration de la dette');
          }
        }
        if (compensationsEchouees.isNotEmpty) {
          throw StateError(
            "Échec de l'enregistrement du paiement ($erreur) ; "
            'compensation incomplète : ${compensationsEchouees.join(', ')}. '
            'Vérifiez le carnet de dettes et les encaissements.',
          );
        }
        rethrow;
      }

      // Succès : l'appelant qui détenait l'ancienne instance (et l'attendait
      // mise à jour, comme avant) voit le nouvel état. Les autres références
      // seront remplacées par le rechargement du provider.
      if (!identical(dette, misAJour)) {
        _copierEtat(misAJour, dette);
      }
    });
  }

  /// Même règle que CaisseService._mineurOuRecalcule : les dettes
  /// enregistrées avant l'introduction des unités mineures ont un champ à 0.
  int _restantMineur(Dette dette, int decimales) {
    if (dette.montantDuMineur != 0 || dette.montantDu == 0) {
      return dette.montantDuMineur;
    }
    return versUnitesMineures(dette.montantDu, decimales);
  }

  void _copierEtat(Dette source, Dette cible) {
    cible
      ..id = source.id
      ..nomClient = source.nomClient
      ..telephone = source.telephone
      ..montantDu = source.montantDu
      ..dateDette = source.dateDette
      ..statut = source.statut
      ..devise = source.devise
      ..montantInitial = source.montantInitial
      ..note = source.note
      ..synchronise = source.synchronise
      ..montantDuMineur = source.montantDuMineur
      ..montantInitialMineur = source.montantInitialMineur
      ..transactionId = source.transactionId
      ..deviceId = source.deviceId
      ..lastModified = source.lastModified;
  }

  List<PaiementDette> paiementsPour(String detteId) {
    return HiveService.paiementsDetteBox.values
        .where((p) => p.detteId == detteId)
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  int totalDettesEnCoursMineur() {
    return listerEnCours().fold<int>(0, (s, d) => s + d.montantDuMineur);
  }

  Future<void> supprimer(String id) async {
    await HiveService.dettesBox.delete(id);
  }

  /// Génère un message de relance formaté et personnalisé pour une dette.
  String genererMessageRelance(
    Dette dette, {
    String nomCommerce = 'notre boutique',
  }) {
    final formateurDate = DateFormat('dd/MM/yyyy');
    final montant = formaterMontantMineur(
      dette.montantDuMineur,
      decimales: decimalesPourCodeIso(dette.devise),
    );
    final date = formateurDate.format(dette.dateDette);

    return 'Bonjour ${dette.nomClient}, '
        'ceci est un rappel amical de $nomCommerce. '
        'Vous avez une dette de $montant ${dette.devise} '
        'depuis le $date. '
        'Merci de bien vouloir régulariser dès que possible. '
        'Bonne journée !';
  }

  /// Ouvre WhatsApp avec le message de relance pré-rempli pour ce client
  /// (éventuellement modifié par le commerçant avant envoi, voir [message]).
  /// Le numéro est normalisé au moment de l'envoi, pour rester fiable même
  /// sur des dettes enregistrées avant la normalisation en E.164 (Phase 6).
  Future<bool> envoyerRelanceWhatsApp(
    Dette dette, {
    String? nomCommerce,
    String? message,
  }) async {
    final telephone = normaliserTelephone(
      dette.telephone,
      _indicatifPaysActuel(),
    ).replaceFirst('+', '');
    if (telephone.isEmpty) return false;
    final texte =
        message ??
        genererMessageRelance(
          dette,
          nomCommerce: nomCommerce ?? 'notre boutique',
        );
    final uri = Uri.parse(
      'https://wa.me/$telephone?text=${Uri.encodeComponent(texte)}',
    );
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Ouvre l'application SMS avec le message de relance pré-rempli.
  /// Sert aussi de repli automatique quand WhatsApp n'est pas installé
  /// (voir DetteDetailSheet._envoyerWhatsApp).
  Future<bool> envoyerRelanceSms(
    Dette dette, {
    String? nomCommerce,
    String? message,
  }) async {
    final telephone = normaliserTelephone(
      dette.telephone,
      _indicatifPaysActuel(),
    );
    if (telephone.isEmpty) return false;
    final texte =
        message ??
        genererMessageRelance(
          dette,
          nomCommerce: nomCommerce ?? 'notre boutique',
        );
    final uri = Uri(
      scheme: 'sms',
      path: telephone,
      queryParameters: {'body': texte},
    );
    return launchUrl(uri);
  }
}
