import 'verrou_asynchrone.dart';

/// Verrou unique et global des opérations financières et structurelles :
/// ventes comptant et crédit, annulations, paiements de dette et suppression
/// de produit.
///
/// Partagé par toutes les instances de service et tous les écrans : deux
/// opérations lancées « simultanément » (double appui, deux instances,
/// tests) sont exécutées l'une après l'autre.
///
/// **Non réentrant** : une action exécutée sous ce verrou ne doit jamais
/// rappeler une méthode qui le reprend, sous peine de blocage définitif.
///
/// Points d'entrée qui prennent le verrou :
/// - `CaisseService.finaliserVente`, `finaliserVenteACredit`,
///   `annulerTransaction` ;
/// - `DetteService.enregistrerPaiement` ;
/// - `ProduitService.supprimer` ;
/// - `ConditionnementService.reparerOrphelins`.
///
/// Méthodes appelées depuis une action déjà verrouillée et qui ne le
/// reprennent donc pas : `CaisseService._finaliserVenteSousVerrou`,
/// `DetteService.ajouter`/`supprimer` et les lectures de paiements,
/// `ProduitService.decrementerStock`/`reapprovisionner`, ainsi que les
/// opérations directes sur les boxes. `BackupService.restaurer` ne prend
/// pas le verrou mais appelle `reparerOrphelins()` : il ne doit jamais être
/// appelé depuis une action verrouillée.
class VerrouOperations {
  VerrouOperations._();

  static final VerrouAsynchrone _verrou = VerrouAsynchrone();

  static Future<T> executer<T>(Future<T> Function() action) =>
      _verrou.executer(action);
}
