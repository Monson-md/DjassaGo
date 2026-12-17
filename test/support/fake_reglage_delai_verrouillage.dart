import 'package:caisse_de_poche/services/reglage_delai_verrouillage.dart';

/// Faux réglage du délai de redemande du PIN, en mémoire, avec injections
/// d'erreur de lecture et d'écriture.
class FakeReglageDelaiVerrouillage implements ReglageDelaiVerrouillage {
  FakeReglageDelaiVerrouillage({
    this.valeur = DelaiVerrouillage.immediat,
    this.erreurLecture,
    this.erreurEcriture,
  });

  DelaiVerrouillage valeur;
  Object? erreurLecture;
  Object? erreurEcriture;
  int lectures = 0;
  int ecritures = 0;

  @override
  DelaiVerrouillage lire() {
    lectures++;
    final erreur = erreurLecture;
    if (erreur != null) throw erreur;
    return valeur;
  }

  @override
  Future<void> ecrire(DelaiVerrouillage delai) async {
    ecritures++;
    final erreur = erreurEcriture;
    if (erreur != null) throw erreur;
    valeur = delai;
  }
}
