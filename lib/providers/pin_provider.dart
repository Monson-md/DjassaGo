import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../services/pin_service.dart';
import '../services/reglage_delai_verrouillage.dart';

/// Formate le message de blocage anti-force brute affiché par les écrans.
String messageBlocage(Duration restant) {
  final secondes = restant.inSeconds;
  if (secondes <= 0) return '';
  if (secondes < 60) {
    return "Trop d'essais. Réessayez dans $secondes s.";
  }
  final minutes = (secondes / 60).ceil();
  return "Trop d'essais. Réessayez dans $minutes min.";
}

/// Pilote le verrouillage par code PIN de l'application. `verrouille` est
/// vrai au premier chargement si un PIN est configuré (verrouillage au
/// lancement), et remis à vrai lorsque l'app repasse en arrière-plan (voir
/// [GardienRetour] dans main.dart).
class PinProvider extends ChangeNotifier {
  PinProvider({
    PinService? service,
    ReglageDelaiVerrouillage? reglageDelai,
    DateTime Function()? horloge,
    this.delaiReessai = const Duration(milliseconds: 500),
  }) : _service = service ?? PinService(),
       _reglageDelai = reglageDelai ?? const ReglageDelaiVerrouillageHive(),
       _horloge = horloge ?? DateTime.now {
    _delaiVerrouillage = _lireReglageDelai();
    _charger();
  }

  final PinService _service;
  final ReglageDelaiVerrouillage _reglageDelai;
  final DateTime Function() _horloge;

  /// Délai entre deux tentatives de lecture du stockage sécurisé.
  final Duration delaiReessai;

  bool _pinConfigure = false;
  bool _verrouille = false;
  bool _pret = false;
  bool _erreurStockage = false;
  Duration _blocagePin = Duration.zero;
  Duration _blocageReponse = Duration.zero;
  DelaiVerrouillage _delaiVerrouillage = DelaiVerrouillage.immediat;
  DateTime? _departArrierePlan;

  bool get pinConfigure => _pinConfigure;
  bool get verrouille => _verrouille;
  bool get pret => _pret;

  /// Délai choisi avant de redemander le PIN après un retour d'arrière-plan.
  DelaiVerrouillage get delaiVerrouillage => _delaiVerrouillage;

  DelaiVerrouillage _lireReglageDelai() {
    try {
      return _reglageDelai.lire();
    } catch (_) {
      // Fail-closed : si le réglage est illisible, on verrouille immédiatement.
      return DelaiVerrouillage.immediat;
    }
  }

  /// Enregistre le délai de redemande du PIN. En cas d'échec d'écriture,
  /// l'ancienne valeur est conservée et `false` est renvoyé.
  Future<bool> definirDelaiVerrouillage(DelaiVerrouillage delai) async {
    try {
      await _reglageDelai.ecrire(delai);
    } catch (_) {
      return false;
    }
    _delaiVerrouillage = delai;
    notifyListeners();
    return true;
  }

  /// Vrai quand le stockage sécurisé existe mais est illisible. L'écran de
  /// verrouillage affiche alors un message, un bouton « Réessayer » et la
  /// récupération — jamais de contournement du verrou.
  bool get erreurStockage => _erreurStockage;

  /// Blocage anti-force brute restant pour le PIN (zéro si aucun).
  Duration get blocagePin => _blocagePin;

  /// Blocage anti-force brute restant pour la réponse secrète.
  Duration get blocageReponse => _blocageReponse;

  /// Vrai si l'application est au premier plan (ou si l'état n'est pas encore
  /// connu, cas des tests unitaires sans cycle de vie simulé).
  bool get _auPremierPlan {
    final etat = WidgetsBinding.instance.lifecycleState;
    return etat == null || etat == AppLifecycleState.resumed;
  }

  Future<void> _charger() async {
    Object? derniereErreur;
    for (var tentative = 0; tentative < 3; tentative++) {
      try {
        _pinConfigure = await _service.pinConfigure();
        _blocagePin = await _service.blocageRestantPin();
        _blocageReponse = await _service.blocageRestantReponse();
        _erreurStockage = false;
        derniereErreur = null;
        break;
      } on MissingPluginException {
        // Tests, desktop ou plateforme sans plugin : aucun PIN ne peut
        // exister. On ne verrouille pas, sinon l'app serait inutilisable.
        _pinConfigure = false;
        _erreurStockage = false;
        derniereErreur = null;
        break;
      } catch (e) {
        derniereErreur = e;
        if (tentative < 2) {
          await Future<void>.delayed(delaiReessai);
        }
      }
    }

    if (derniereErreur != null) {
      // Fail-closed : on ne peut pas prouver l'absence de PIN. On verrouille
      // et on laisse l'utilisateur réessayer ou passer par la récupération.
      _pinConfigure = true;
      _erreurStockage = true;
    }

    _verrouille = _pinConfigure;
    _pret = true;
    notifyListeners();
  }

  /// Relance la lecture du stockage sécurisé après une erreur
  /// (« Réessayer » sur l'écran de verrouillage).
  Future<void> recharger() => _charger();

  Future<void> definirPin(
    String pin, {
    required String question,
    required String reponse,
  }) async {
    try {
      await _service.definirPin(pin, question: question, reponse: reponse);
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      rethrow;
    }
    _pinConfigure = true;
    _erreurStockage = false;
    _blocagePin = Duration.zero;
    _blocageReponse = Duration.zero;
    // Si l'app a été mise en arrière-plan pendant l'écriture, on reste
    // verrouillé au retour : le PIN vient seulement d'être défini.
    _verrouille = !_auPremierPlan;
    notifyListeners();
  }

  Future<bool> deverrouiller(String pin) async {
    try {
      final resultat = await _service.verifierPinDetaille(pin);
      _blocagePin = resultat.blocageRestant ?? Duration.zero;
      if (resultat.succes) {
        _verrouille = false;
        _erreurStockage = false;
      }
      notifyListeners();
      return resultat.succes;
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      return false;
    }
  }

  /// Reverrouille l'app : appelé au retour d'arrière-plan si un PIN est
  /// configuré. Sans effet si aucun PIN n'a été activé.
  void verrouiller() {
    if (_pinConfigure && !_verrouille) {
      _verrouille = true;
      notifyListeners();
    }
  }

  /// Délègue les changements de cycle de vie de l'application (voir
  /// [GardienRetour]).
  ///
  /// - `hidden`/`paused` : enregistre le PREMIER horodatage de départ et, si
  ///   le délai est immédiat, verrouille tout de suite.
  /// - `resumed` : compare le temps écoulé au délai choisi et verrouille si
  ///   nécessaire (ou en cas d'horloge déréglée/illisible). L'horodatage de
  ///   départ est toujours effacé.
  /// - `inactive`/`detached` : ignorés.
  void gererCycleDeVie(AppLifecycleState etat) {
    switch (etat) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _surPassageEnArrierePlan();
        break;
      case AppLifecycleState.resumed:
        _surRetourAuPremierPlan();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  void _surPassageEnArrierePlan() {
    if (!_pinConfigure) return;
    final DateTime maintenant;
    try {
      maintenant = _horloge();
    } catch (_) {
      // Fail-closed : sans horloge fiable, on ne peut garantir aucun délai.
      verrouiller();
      return;
    }
    _departArrierePlan ??= maintenant;
    if (_delaiVerrouillage == DelaiVerrouillage.immediat) {
      verrouiller();
    }
  }

  void _surRetourAuPremierPlan() {
    final depart = _departArrierePlan;
    if (depart == null) return;
    _departArrierePlan = null;
    if (_verrouille) return;
    if (!_pinConfigure) return;
    try {
      final maintenant = _horloge();
      final ecoule = maintenant.difference(depart);
      if (ecoule.isNegative || ecoule >= _delaiVerrouillage.duree) {
        verrouiller();
      }
    } catch (_) {
      // Fail-closed : erreur de lecture de l'horloge => verrouillage.
      verrouiller();
    }
  }

  Future<String?> question() => _service.question();

  Future<bool> verifierReponse(String reponse) async {
    try {
      final resultat = await _service.verifierReponseDetaille(reponse);
      _blocageReponse = resultat.blocageRestant ?? Duration.zero;
      notifyListeners();
      return resultat.succes;
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      return false;
    }
  }

  /// Vérifie la réponse secrète et remplace le PIN dans la même opération
  /// côté service : la réponse n'est jamais considérée comme « déjà
  /// vérifiée » par le provider, et un échec compte dans son compteur.
  Future<ResultatVerification> reinitialiserPinApresReponse(
    String reponse,
    String nouveauPin,
  ) async {
    try {
      final resultat = await _service.reinitialiserPinApresReponse(
        reponse,
        nouveauPin,
      );
      _blocageReponse = resultat.blocageRestant ?? Duration.zero;
      if (resultat.succes) {
        _erreurStockage = false;
        // Même garde que definirPin : une réinitialisation qui se termine
        // alors que l'app est en arrière-plan ne doit pas la laisser
        // déverrouillée.
        _verrouille = !_auPremierPlan;
      }
      notifyListeners();
      return resultat;
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      rethrow;
    }
  }

  /// Change le PIN en confirmant d'abord l'ancien. Renvoie `false` sans
  /// rien modifier si l'ancien PIN est incorrect ou si un blocage est actif.
  Future<bool> changerPin(String ancienPin, String nouveauPin) async {
    try {
      final resultat = await _service.verifierPinDetaille(ancienPin);
      _blocagePin = resultat.blocageRestant ?? Duration.zero;
      if (!resultat.succes) {
        notifyListeners();
        return false;
      }
      await _service.reinitialiserPin(nouveauPin);
      _blocagePin = Duration.zero;
      _erreurStockage = false;
      notifyListeners();
      return true;
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      return false;
    }
  }

  /// Désactive complètement le verrouillage, après confirmation du PIN
  /// actuel.
  Future<bool> desactiverVerrouillage(String pinActuel) async {
    try {
      final resultat = await _service.verifierPinDetaille(pinActuel);
      _blocagePin = resultat.blocageRestant ?? Duration.zero;
      if (!resultat.succes) {
        notifyListeners();
        return false;
      }
      await _service.supprimerVerrouillage();
      _pinConfigure = false;
      _blocagePin = Duration.zero;
      _blocageReponse = Duration.zero;
      // Il n'existe plus aucun PIN : conserver le voile affiché ici
      // bloquerait définitivement l'application, puisqu'aucun code ni
      // aucune question secrète ne pourrait le lever. La garde de cycle de
      // vie n'a donc de sens que pour les opérations qui laissent un PIN.
      _verrouille = false;
      _erreurStockage = false;
      notifyListeners();
      return true;
    } catch (_) {
      _erreurStockage = true;
      notifyListeners();
      return false;
    }
  }
}
