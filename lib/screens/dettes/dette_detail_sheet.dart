import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/dette.dart';
import '../../providers/currency_provider.dart';
import '../../providers/dette_provider.dart';
import '../../services/dette_service.dart';
import '../../utils/devises_disponibles.dart';
import '../../utils/money.dart';

/// Détail d'une dette : aperçu du message de relance et actions rapides
/// (WhatsApp, SMS, enregistrement d'un paiement).
class DetteDetailSheet extends StatefulWidget {
  final Dette dette;
  const DetteDetailSheet({super.key, required this.dette});

  @override
  State<DetteDetailSheet> createState() => _DetteDetailSheetState();
}

class _DetteDetailSheetState extends State<DetteDetailSheet> {
  final _montantPaiementController = TextEditingController();
  late final TextEditingController _messageController;
  late Dette _dette;
  bool _paiementEnCours = false;
  String? _erreurPaiement;

  @override
  void initState() {
    super.initState();
    _dette = widget.dette;
    _messageController = TextEditingController(
      text: context.read<DetteProvider>().genererMessageRelance(_dette),
    );
  }

  @override
  void dispose() {
    _montantPaiementController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _envoyerWhatsApp() async {
    final provider = context.read<DetteProvider>();
    final message = _messageController.text;
    final ok = await provider.envoyerRelanceWhatsApp(_dette, message: message);
    if (ok || !mounted) return;

    // Repli automatique : WhatsApp n'est pas installé (ou n'a pas pu être
    // ouvert), on tente le SMS avec le même message avant d'abandonner.
    final okSms = await provider.envoyerRelanceSms(_dette, message: message);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          okSms
              ? "WhatsApp indisponible, SMS ouvert à la place"
              : "Impossible d'ouvrir WhatsApp ou l'application SMS",
        ),
      ),
    );
  }

  Future<void> _envoyerSms() async {
    final provider = context.read<DetteProvider>();
    final ok = await provider.envoyerRelanceSms(
      _dette,
      message: _messageController.text,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Impossible d'ouvrir l'application SMS")),
      );
    }
  }

  int _restantMineur() {
    final decimales = decimalesPourCodeIso(_dette.devise);
    if (_dette.montantDuMineur != 0 || _dette.montantDu == 0) {
      return _dette.montantDuMineur;
    }
    return versUnitesMineures(_dette.montantDu, decimales);
  }

  Future<void> _enregistrerPaiement() async {
    if (_paiementEnCours) return;
    final montant = double.tryParse(
      _montantPaiementController.text.trim().replaceAll(',', '.'),
    );
    if (montant == null || !montant.isFinite || montant <= 0) {
      setState(() {
        _erreurPaiement = 'Saisissez un montant valide.';
      });
      return;
    }

    final provider = context.read<DetteProvider>();
    setState(() {
      _paiementEnCours = true;
      _erreurPaiement = null;
    });
    try {
      await provider.enregistrerPaiement(_dette, montant);
      if (!mounted) return;
      Navigator.of(context).pop();
    } on Object catch (e) {
      if (!mounted) return;
      Dette? actuelle;
      for (final d in provider.dettes) {
        if (d.id == _dette.id) {
          actuelle = d;
          break;
        }
      }
      setState(() {
        _paiementEnCours = false;
        if (actuelle != null) _dette = actuelle;
        _erreurPaiement = e is PaiementInvalideException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _solder() {
    if (_paiementEnCours) return;
    final decimales = decimalesPourCodeIso(_dette.devise);
    final restant = _restantMineur();
    if (restant <= 0) return;
    _montantPaiementController.text = depuisUnitesMineures(
      restant,
      decimales,
    ).toStringAsFixed(decimales);
    setState(() {
      _erreurPaiement = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final devise = context.watch<CurrencyProvider>().devise;
    final aUnTelephone = _dette.telephone.trim().isNotEmpty;
    final restantMineur = _restantMineur();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _dette.nomClient,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              'Restant dû : ${formaterMontantMineur(restantMineur, decimales: devise.decimales, symbole: devise.symbole)}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 16),
            Text(
              'Message de relance (modifiable)',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _messageController,
              maxLines: 4,
              minLines: 2,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                filled: true,
                fillColor: Theme.of(
                  context,
                ).colorScheme.surfaceContainerHighest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: aUnTelephone ? _envoyerWhatsApp : null,
                    icon: const Icon(Icons.chat, color: Colors.green),
                    label: const Text('WhatsApp'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: aUnTelephone ? _envoyerSms : null,
                    icon: const Icon(Icons.sms),
                    label: const Text('SMS'),
                  ),
                ),
              ],
            ),
            if (!aUnTelephone) ...[
              const SizedBox(height: 6),
              Text(
                'Aucun numéro enregistré pour ce client.',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ],
            const Divider(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Enregistrer un paiement',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                TextButton(
                  onPressed: _paiementEnCours || restantMineur <= 0
                      ? null
                      : _solder,
                  child: const Text('Solder'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _montantPaiementController,
                    enabled: !_paiementEnCours,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Montant reçu',
                      suffixText: devise.symbole,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: _paiementEnCours ? null : _enregistrerPaiement,
                  child: _paiementEnCours
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Valider'),
                ),
              ],
            ),
            if (_erreurPaiement != null) ...[
              const SizedBox(height: 8),
              Text(
                _erreurPaiement!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
