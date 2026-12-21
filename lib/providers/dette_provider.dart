import 'package:flutter/foundation.dart';

import '../models/dette.dart';
import '../services/dette_service.dart';

class DetteProvider extends ChangeNotifier {
  final DetteService _service = DetteService();

  List<Dette> _dettes = [];
  List<Dette> get dettes => List.unmodifiable(_dettes);

  List<Dette> get dettesEnCours =>
      _dettes.where((d) => d.statut != StatutDette.payee).toList();

  double get totalEnCours => _service.totalDettesEnCours();

  int get totalEnCoursMineur => _service.totalDettesEnCoursMineur();

  DetteProvider() {
    charger();
  }

  void charger() {
    _dettes = _service.listerToutes();
    notifyListeners();
  }

  Future<void> ajouter({
    required String nomClient,
    required String telephone,
    required double montantDu,
    required String devise,
    DateTime? dateDette,
    String? note,
  }) async {
    await _service.ajouter(
      nomClient: nomClient,
      telephone: telephone,
      montantDu: montantDu,
      devise: devise,
      dateDette: dateDette,
      note: note,
    );
    charger();
  }

  Future<void> enregistrerPaiement(Dette dette, double montantPaye) async {
    try {
      await _service.enregistrerPaiement(dette, montantPaye);
    } finally {
      // Même en cas de refus (dette modifiée par un autre paiement), les
      // écrans doivent voir le solde réellement enregistré.
      charger();
    }
  }

  Future<void> supprimer(String id) async {
    await _service.supprimer(id);
    charger();
  }

  Dette? trouverParTransactionId(String transactionId) =>
      _service.trouverParTransactionId(transactionId);

  String genererMessageRelance(Dette dette) =>
      _service.genererMessageRelance(dette);

  Future<bool> envoyerRelanceWhatsApp(Dette dette, {String? message}) =>
      _service.envoyerRelanceWhatsApp(dette, message: message);

  Future<bool> envoyerRelanceSms(Dette dette, {String? message}) =>
      _service.envoyerRelanceSms(dette, message: message);
}
