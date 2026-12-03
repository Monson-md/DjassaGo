import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../utils/verrou_asynchrone.dart';

/// Abstraction du stockage clé-valeur sécurisé, pour pouvoir tester la
/// logique de hachage du PIN sans dépendre du canal natif de
/// flutter_secure_storage (voir _FakePathProviderPlatform pour le même
/// principe appliqué à path_provider).
abstract class StockageSecurise {
  Future<String?> lire(String cle);
  Future<void> ecrire(String cle, String valeur);
  Future<void> supprimer(String cle);
}

class _FlutterSecureStorageAdapter implements StockageSecurise {
  // `resetOnError: false` est indispensable : par défaut, le plugin supprime
  // la valeur stockée dès qu'une erreur de déchiffrement survient (Keystore
  // invalidé, restauration système...). On préfère une lecture qui échoue,
  // traitée en « stockage illisible » par PinProvider, à une disparition
  // silencieuse du PIN qui ouvrirait l'application en grand.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  @override
  Future<String?> lire(String cle) => _storage.read(key: cle);

  @override
  Future<void> ecrire(String cle, String valeur) =>
      _storage.write(key: cle, value: valeur);

  @override
  Future<void> supprimer(String cle) => _storage.delete(key: cle);
}

/// Résultat d'une vérification de PIN ou de réponse secrète.
///
/// [succes] dit si la valeur est correcte. [blocageRestant] est non nul
/// quand un blocage anti-force brute est actif : l'appelant doit alors
/// refuser la saisie et afficher le délai restant.
class ResultatVerification {
  final bool succes;
  final Duration? blocageRestant;

  const ResultatVerification({required this.succes, this.blocageRestant});

  bool get bloque => blocageRestant != null && blocageRestant! > Duration.zero;
}

/// Normalise une réponse secrète : espaces superflus retirés, minuscules,
/// accents supprimés, espaces multiples réduits à un seul.
String normaliserReponse(String reponse) {
  var resultat = reponse.trim().toLowerCase();
  for (final entree in _remplacementsAccents.entries) {
    resultat = resultat.replaceAll(entree.key, entree.value);
  }
  return resultat.replaceAll(RegExp(r'\s+'), ' ').trim();
}

const Map<String, String> _remplacementsAccents = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'œ': 'oe',
  'æ': 'ae',
};

/// Enregistrement JSON versionné d'un secret (PIN ou réponse secrète).
class _Enregistrement {
  final int v;
  final String algo;
  final int iter;
  final String sel;
  final String hash;
  final int echecs;
  final DateTime? verrouJusqua;

  const _Enregistrement({
    required this.v,
    required this.algo,
    required this.iter,
    required this.sel,
    required this.hash,
    required this.echecs,
    required this.verrouJusqua,
  });

  _Enregistrement copyWith({int? echecs, DateTime? verrouJusqua}) {
    return _Enregistrement(
      v: v,
      algo: algo,
      iter: iter,
      sel: sel,
      hash: hash,
      echecs: echecs ?? this.echecs,
      // `null` explicite doit pouvoir effacer le verrou.
      verrouJusqua: verrouJusqua,
    );
  }

  Map<String, dynamic> versJson() => {
    'v': v,
    'algo': algo,
    'iter': iter,
    'sel': sel,
    'hash': hash,
    'echecs': echecs,
    'verrouJusqua': verrouJusqua?.toIso8601String(),
  };

  factory _Enregistrement.depuisJson(Map<String, dynamic> json) {
    final v = json['v'];
    final algo = json['algo'];
    final iter = json['iter'];
    final sel = json['sel'];
    final hash = json['hash'];
    if (v is! int ||
        algo is! String ||
        iter is! int ||
        sel is! String ||
        hash is! String) {
      throw const FormatException('Enregistrement de verrouillage invalide.');
    }
    final verrouBrut = json['verrouJusqua'];
    return _Enregistrement(
      v: v,
      algo: algo,
      iter: iter,
      sel: sel,
      hash: hash,
      echecs: (json['echecs'] as num?)?.toInt() ?? 0,
      verrouJusqua: verrouBrut is String ? DateTime.tryParse(verrouBrut) : null,
    );
  }
}

/// Paramètres envoyés à l'isolate : uniquement des valeurs simples,
/// pour ne jamais transférer le service (et son stockage) entre isolates.
class _ParametresDerivation {
  final String valeur;
  final String selBase64;
  final int iterations;

  const _ParametresDerivation(this.valeur, this.selBase64, this.iterations);
}

/// PBKDF2-HMAC-SHA256, longueur de sortie 32 octets (un seul bloc).
String _deriverPbkdf2(_ParametresDerivation parametres) {
  final sel = base64Decode(parametres.selBase64);
  final hmac = Hmac(sha256, utf8.encode(parametres.valeur));
  var u = hmac.convert([...sel, 0, 0, 0, 1]).bytes;
  final resultat = List<int>.from(u);
  for (var i = 1; i < parametres.iterations; i++) {
    u = hmac.convert(u).bytes;
    for (var j = 0; j < resultat.length; j++) {
      resultat[j] ^= u[j];
    }
  }
  return base64Encode(resultat);
}

/// Gère le code PIN de verrouillage de l'application : jamais stocké en
/// clair, seul un dérivé PBKDF2-HMAC-SHA256 (sel aléatoire de 16 octets)
/// l'est, dans le stockage sécurisé natif (Keystore Android / Keychain
/// iOS). Une question secrète permet de réinitialiser le PIN en cas
/// d'oubli, sans jamais exposer l'ancien.
///
/// Le compteur d'échecs et l'échéance de blocage sont persistés dans le
/// même enregistrement JSON : ils survivent à un redémarrage. Toute la
/// séquence lecture → comparaison → écriture est sérialisée par un
/// [VerrouAsynchrone], y compris entre deux instances du service.
class PinService {
  PinService({
    StockageSecurise? stockage,
    this.iterations = iterationsParDefaut,
    DateTime Function()? horloge,
    this.executerEnIsolate = true,
  }) : _stockage = stockage ?? _FlutterSecureStorageAdapter(),
       _horloge = horloge ?? DateTime.now {
    if (iterations < 1) {
      throw ArgumentError.value(
        iterations,
        'iterations',
        'Le nombre d\'itérations PBKDF2 doit être positif.',
      );
    }
  }

  /// Nombre d'itérations PBKDF2 par défaut.
  static const int iterationsParDefaut = 50000;

  /// Algorithme courant, écrit dans le champ `algo` de l'enregistrement.
  static const String algorithmePbkdf2 = 'pbkdf2-hmac-sha256';

  /// Algorithme des anciennes clés (SHA-256 salé), conservé pour la
  /// migration paresseuse et le comptage des échecs avant migration.
  static const String algorithmeLegacy = 'sha256-sel';

  /// Version du format d'enregistrement JSON.
  static const int versionEnregistrement = 2;

  static const String _clePinV2 = 'pin_verrou_v2';
  static const String _cleReponseV2 = 'pin_reponse_v2';

  // Anciennes clés, toujours lisibles pour la compatibilité.
  static const String _clePinHash = 'pin_hash';
  static const String _clePinSel = 'pin_sel';
  static const String _cleQuestion = 'pin_question';
  static const String _cleReponseHash = 'pin_reponse_hash';
  static const String _cleReponseSel = 'pin_reponse_sel';

  static const int _maxEchecsAvantBlocage = 5;
  static const Duration _dureeBlocageMax = Duration(minutes: 30);

  static final RegExp _regexPin = RegExp(r'^[0-9]{4,6}$');

  /// Mutex de ce service : lecture, comparaison et écriture d'un secret ne
  /// peuvent pas s'entrelacer.
  final VerrouAsynchrone _verrou = VerrouAsynchrone();

  final StockageSecurise _stockage;
  final int iterations;
  final DateTime Function() _horloge;

  /// Vrai (défaut) : la dérivation PBKDF2 s'exécute dans un isolate. Les
  /// tests de widgets passent `false` pour calculer dans le zone de test :
  /// le faux temps de `testWidgets` ne peut pas attendre un isolate.
  final bool executerEnIsolate;

  /// Vrai si un PIN est configuré, au format v2 ou à l'ancien format.
  Future<bool> pinConfigure() async {
    final v2 = await _stockage.lire(_clePinV2);
    if (v2 != null) return true;
    return await _stockage.lire(_clePinHash) != null;
  }

  /// Vrai si le PIN fourni respecte exactement 4 à 6 chiffres.
  static bool pinValide(String pin) => _regexPin.hasMatch(pin);

  Future<void> definirPin(
    String pin, {
    required String question,
    required String reponse,
  }) async {
    _exigerPinValide(pin);
    final pinSel = _genererSel();
    final reponseSel = _genererSel();
    final pinHash = await _deriver(pin, pinSel);
    final reponseHash = await _deriver(normaliserReponse(reponse), reponseSel);
    await _verrou.executer(() async {
      await _ecrireEnregistrement(
        _clePinV2,
        _Enregistrement(
          v: versionEnregistrement,
          algo: algorithmePbkdf2,
          iter: iterations,
          sel: pinSel,
          hash: pinHash,
          echecs: 0,
          verrouJusqua: null,
        ),
      );
      await _ecrireEnregistrement(
        _cleReponseV2,
        _Enregistrement(
          v: versionEnregistrement,
          algo: algorithmePbkdf2,
          iter: iterations,
          sel: reponseSel,
          hash: reponseHash,
          echecs: 0,
          verrouJusqua: null,
        ),
      );
      await _stockage.ecrire(_cleQuestion, question);
      await _supprimerAnciennesClesPin();
      await _supprimerAnciennesClesReponse();
    });
  }

  /// Vérifie le PIN en appliquant l'anti-force brute et la migration
  /// paresseuse de l'ancien format.
  Future<ResultatVerification> verifierPinDetaille(String pin) {
    return _verrou.executer(
      () => _verifierAvecCompteur(
        cleV2: _clePinV2,
        cleHashAncien: _clePinHash,
        cleSelAncien: _clePinSel,
        valeur: pin,
        normaliser: (valeur) => valeur,
        migrerVersV2: (valeurNormalisee) => _migrerPinVersV2(valeurNormalisee),
      ),
    );
  }

  Future<bool> verifierPin(String pin) async =>
      (await verifierPinDetaille(pin)).succes;

  /// Délai de blocage restant pour le PIN, ou [Duration.zero].
  Future<Duration> blocageRestantPin() =>
      _verrou.executer(() => _blocageRestant(_clePinV2));

  /// Délai de blocage restant pour la réponse secrète, ou [Duration.zero].
  Future<Duration> blocageRestantReponse() =>
      _verrou.executer(() => _blocageRestant(_cleReponseV2));

  Future<String?> question() => _stockage.lire(_cleQuestion);

  /// Vérifie la réponse secrète avec la normalisation actuelle puis
  /// l'ancienne (compatibilité), et applique son propre compteur d'échecs.
  Future<ResultatVerification> verifierReponseDetaille(String reponse) {
    return _verrou.executer(
      () => _verifierAvecCompteur(
        cleV2: _cleReponseV2,
        cleHashAncien: _cleReponseHash,
        cleSelAncien: _cleReponseSel,
        valeur: reponse,
        normaliser: normaliserReponse,
        migrerVersV2: (valeurNormalisee) =>
            _migrerReponseVersV2(valeurNormalisee),
      ),
    );
  }

  Future<bool> verifierReponse(String reponse) async =>
      (await verifierReponseDetaille(reponse)).succes;

  /// Remplace le PIN sans exiger l'ancien — n'appeler qu'après vérification
  /// de la réponse secrète ou de l'ancien PIN.
  Future<void> reinitialiserPin(String nouveauPin) {
    _exigerPinValide(nouveauPin);
    return _verrou.executer(() => _ecrireNouveauPin(nouveauPin));
  }

  /// Vérifie la réponse secrète PUIS remplace le PIN, dans la même section
  /// critique. La vérification compte dans le compteur d'échecs de la
  /// réponse ; le provider ne reçoit jamais une réponse « déjà vérifiée ».
  Future<ResultatVerification> reinitialiserPinApresReponse(
    String reponse,
    String nouveauPin,
  ) {
    _exigerPinValide(nouveauPin);
    return _verrou.executer(() async {
      final resultat = await _verifierAvecCompteur(
        cleV2: _cleReponseV2,
        cleHashAncien: _cleReponseHash,
        cleSelAncien: _cleReponseSel,
        valeur: reponse,
        normaliser: normaliserReponse,
        migrerVersV2: (valeurNormalisee) =>
            _migrerReponseVersV2(valeurNormalisee),
      );
      if (!resultat.succes) return resultat;
      await _ecrireNouveauPin(nouveauPin);
      return resultat;
    });
  }

  Future<void> supprimerVerrouillage() => _verrou.executer(() async {
    await _stockage.supprimer(_clePinV2);
    await _stockage.supprimer(_cleReponseV2);
    await _stockage.supprimer(_clePinHash);
    await _stockage.supprimer(_clePinSel);
    await _stockage.supprimer(_cleQuestion);
    await _stockage.supprimer(_cleReponseHash);
    await _stockage.supprimer(_cleReponseSel);
  });

  // ---------------------------------------------------------------------
  // Interne
  // ---------------------------------------------------------------------

  Future<void> _ecrireNouveauPin(String pin) async {
    final sel = _genererSel();
    final hash = await _deriver(pin, sel);
    await _ecrireEnregistrement(
      _clePinV2,
      _Enregistrement(
        v: versionEnregistrement,
        algo: algorithmePbkdf2,
        iter: iterations,
        sel: sel,
        hash: hash,
        echecs: 0,
        verrouJusqua: null,
      ),
    );
    await _supprimerAnciennesClesPin();
  }

  Future<void> _migrerPinVersV2(String pinNormalise) async {
    final sel = _genererSel();
    final hash = await _deriver(pinNormalise, sel);
    await _ecrireEnregistrement(
      _clePinV2,
      _Enregistrement(
        v: versionEnregistrement,
        algo: algorithmePbkdf2,
        iter: iterations,
        sel: sel,
        hash: hash,
        echecs: 0,
        verrouJusqua: null,
      ),
    );
    await _supprimerAnciennesClesPin();
  }

  Future<void> _migrerReponseVersV2(String reponseNormalisee) async {
    final sel = _genererSel();
    final hash = await _deriver(reponseNormalisee, sel);
    await _ecrireEnregistrement(
      _cleReponseV2,
      _Enregistrement(
        v: versionEnregistrement,
        algo: algorithmePbkdf2,
        iter: iterations,
        sel: sel,
        hash: hash,
        echecs: 0,
        verrouJusqua: null,
      ),
    );
    await _supprimerAnciennesClesReponse();
  }

  Future<ResultatVerification> _verifierAvecCompteur({
    required String cleV2,
    required String cleHashAncien,
    required String cleSelAncien,
    required String valeur,
    required String Function(String) normaliser,
    required Future<void> Function(String) migrerVersV2,
  }) async {
    var enregistrement = await _lireEnregistrement(cleV2);

    if (enregistrement == null) {
      final ancienHash = await _stockage.lire(cleHashAncien);
      final ancienSel = await _stockage.lire(cleSelAncien);
      if (ancienHash == null || ancienSel == null) {
        return const ResultatVerification(succes: false);
      }
      // Aucun dérivé v2 possible sans le PIN en clair : on conserve le
      // hash historique dans un enregistrement au même format, le temps de
      // vérifier. Un succès le remplacera par du PBKDF2.
      enregistrement = _Enregistrement(
        v: versionEnregistrement,
        algo: algorithmeLegacy,
        iter: 0,
        sel: ancienSel,
        hash: ancienHash,
        echecs: 0,
        verrouJusqua: null,
      );
    }

    final maintenant = _horloge();
    final verrou = enregistrement.verrouJusqua;
    if (verrou != null && verrou.isAfter(maintenant)) {
      var restant = verrou.difference(maintenant);
      if (restant > _dureeBlocageMax) restant = _dureeBlocageMax;
      return ResultatVerification(succes: false, blocageRestant: restant);
    }

    // Compteur incrémenté ET persisté AVANT la comparaison : un arrêt
    // brutal entre les deux ne remet pas les essais à zéro.
    enregistrement = enregistrement.copyWith(echecs: enregistrement.echecs + 1);
    await _ecrireEnregistrement(cleV2, enregistrement);

    final valeurNormalisee = normaliser(valeur);
    final ancienneNormalisation = _ancienneNormalisation(valeur);
    bool correct;
    if (enregistrement.algo == algorithmeLegacy) {
      // Compatibilité stricte : ancienne normalisation d'abord, puis la
      // nouvelle.
      correct =
          _hacherLegacy(ancienneNormalisation, enregistrement.sel) ==
          enregistrement.hash;
      if (!correct && ancienneNormalisation != valeurNormalisee) {
        correct =
            _hacherLegacy(valeurNormalisee, enregistrement.sel) ==
            enregistrement.hash;
      }
    } else {
      // Compatibilité : ancienne normalisation d'abord, puis la nouvelle.
      correct =
          await _deriver(ancienneNormalisation, enregistrement.sel) ==
          enregistrement.hash;
      if (!correct && ancienneNormalisation != valeurNormalisee) {
        correct =
            await _deriver(valeurNormalisee, enregistrement.sel) ==
            enregistrement.hash;
      }
    }

    if (correct) {
      if (enregistrement.algo == algorithmeLegacy) {
        await migrerVersV2(valeurNormalisee);
      } else {
        await _ecrireEnregistrement(
          cleV2,
          enregistrement.copyWith(echecs: 0, verrouJusqua: null),
        );
      }
      return const ResultatVerification(succes: true);
    }

    final delai = _delaiApresEchecs(enregistrement.echecs);
    final fin = delai == null ? null : _horloge().add(delai);
    await _ecrireEnregistrement(
      cleV2,
      enregistrement.copyWith(verrouJusqua: fin),
    );
    return ResultatVerification(succes: false, blocageRestant: delai);
  }

  Future<Duration> _blocageRestant(String cle) async {
    final enregistrement = await _lireEnregistrement(cle);
    final verrou = enregistrement?.verrouJusqua;
    if (verrou == null) return Duration.zero;
    final restant = verrou.difference(_horloge());
    if (restant <= Duration.zero) return Duration.zero;
    return restant > _dureeBlocageMax ? _dureeBlocageMax : restant;
  }

  /// Paliers : 5 échecs → 30 s, puis 1 min, 5 min, 15 min, 30 min
  /// (plafonné). En dessous de 5 échecs, aucun blocage.
  Duration? _delaiApresEchecs(int echecs) {
    if (echecs < _maxEchecsAvantBlocage) return null;
    switch (echecs) {
      case 5:
        return const Duration(seconds: 30);
      case 6:
        return const Duration(minutes: 1);
      case 7:
        return const Duration(minutes: 5);
      case 8:
        return const Duration(minutes: 15);
      default:
        return _dureeBlocageMax;
    }
  }

  Future<_Enregistrement?> _lireEnregistrement(String cle) async {
    final brut = await _stockage.lire(cle);
    if (brut == null) return null;
    final decode = jsonDecode(brut);
    if (decode is! Map<String, dynamic>) {
      throw const FormatException('Enregistrement de verrouillage invalide.');
    }
    final enregistrement = _Enregistrement.depuisJson(decode);

    // Une horloge déréglée ne doit pas bloquer des années : on plafonne
    // l'échéance lue à maintenant + 30 min, et on corrige le stockage.
    final maximum = _horloge().add(_dureeBlocageMax);
    final verrou = enregistrement.verrouJusqua;
    if (verrou != null && verrou.isAfter(maximum)) {
      final corrige = enregistrement.copyWith(verrouJusqua: maximum);
      await _ecrireEnregistrement(cle, corrige);
      return corrige;
    }
    return enregistrement;
  }

  Future<void> _ecrireEnregistrement(
    String cle,
    _Enregistrement enregistrement,
  ) => _stockage.ecrire(cle, jsonEncode(enregistrement.versJson()));

  Future<void> _supprimerAnciennesClesPin() async {
    await _stockage.supprimer(_clePinHash);
    await _stockage.supprimer(_clePinSel);
  }

  Future<void> _supprimerAnciennesClesReponse() async {
    await _stockage.supprimer(_cleReponseHash);
    await _stockage.supprimer(_cleReponseSel);
  }

  String _genererSel() {
    final aleatoire = Random.secure();
    final octets = List<int>.generate(16, (_) => aleatoire.nextInt(256));
    return base64Url.encode(octets);
  }

  Future<String> _deriver(String valeur, String sel) {
    final parametres = _ParametresDerivation(valeur, sel, iterations);
    if (!executerEnIsolate) {
      return Future<String>.value(_deriverPbkdf2(parametres));
    }
    return Isolate.run(() => _deriverPbkdf2(parametres));
  }

  /// Ancien hachage SHA-256 salé (clés historiques).
  String _hacherLegacy(String valeur, String sel) {
    return sha256.convert(utf8.encode('$sel:$valeur')).toString();
  }

  String _ancienneNormalisation(String valeur) => valeur.trim().toLowerCase();

  void _exigerPinValide(String pin) {
    if (!pinValide(pin)) {
      throw ArgumentError.value(
        pin,
        'pin',
        'Le PIN doit contenir 4 à 6 chiffres.',
      );
    }
  }
}
