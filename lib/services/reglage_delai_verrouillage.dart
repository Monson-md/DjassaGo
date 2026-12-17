import 'package:hive/hive.dart';

import '../config/hive_boxes.dart';

/// Délai de grâce après lequel le code PIN est redemandé au retour dans
/// l'application. [secondes] est la valeur persistée dans Hive : toujours un
/// entier en secondes, jamais l'index de l'énumération.
enum DelaiVerrouillage {
  immediat(0),
  trenteSecondes(30),
  uneMinute(60),
  cinqMinutes(300);

  const DelaiVerrouillage(this.secondes);

  final int secondes;

  Duration get duree => Duration(seconds: secondes);

  String get libelle {
    switch (this) {
      case DelaiVerrouillage.immediat:
        return 'Immédiatement';
      case DelaiVerrouillage.trenteSecondes:
        return 'Après 30 secondes';
      case DelaiVerrouillage.uneMinute:
        return 'Après 1 minute';
      case DelaiVerrouillage.cinqMinutes:
        return 'Après 5 minutes';
    }
  }

  /// Conversion fail-closed d'une valeur stockée : toute valeur absente, de
  /// type inattendu (chaîne, décimal, booléen...) ou hors liste correspond à
  /// un verrouillage immédiat.
  static DelaiVerrouillage depuisSecondes(Object? brut) {
    if (brut is! int) return DelaiVerrouillage.immediat;
    for (final delai in DelaiVerrouillage.values) {
      if (delai.secondes == brut) return delai;
    }
    return DelaiVerrouillage.immediat;
  }
}

/// Abstraction du réglage du délai de redemande du PIN, pour tester
/// PinProvider sans Hive.
abstract class ReglageDelaiVerrouillage {
  /// Lecture synchrone : fail-closed, toute erreur renvoie [immediat].
  DelaiVerrouillage lire();

  /// Écriture asynchrone ; une erreur est propagée à l'appelant.
  Future<void> ecrire(DelaiVerrouillage delai);
}

/// Implémentation Hive sur la box des paramètres.
class ReglageDelaiVerrouillageHive implements ReglageDelaiVerrouillage {
  const ReglageDelaiVerrouillageHive();

  @override
  DelaiVerrouillage lire() {
    try {
      final box = Hive.box(HiveBoxes.parametres);
      return DelaiVerrouillage.depuisSecondes(
        box.get(ParametresKeys.delaiVerrouillageSecondes),
      );
    } catch (_) {
      // Box non ouverte (tests sans Hive, démarrage dégradé...) : on ne peut
      // pas lire le réglage, on verrouille donc immédiatement.
      return DelaiVerrouillage.immediat;
    }
  }

  @override
  Future<void> ecrire(DelaiVerrouillage delai) async {
    final box = Hive.box(HiveBoxes.parametres);
    await box.put(ParametresKeys.delaiVerrouillageSecondes, delai.secondes);
  }
}
