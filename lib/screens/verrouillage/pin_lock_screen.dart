import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/pin_provider.dart';
import 'recuperation_pin_sheet.dart';

/// Écran de verrouillage plein écran, affiché dans le voile au-dessus du
/// Navigator. Volontairement sans AppBar ni bouton retour : la seule sortie
/// possible est un PIN correct (ou le parcours de récupération).
class PinLockScreen extends StatefulWidget {
  const PinLockScreen({super.key});

  @override
  State<PinLockScreen> createState() => _PinLockScreenState();
}

class _PinLockScreenState extends State<PinLockScreen> {
  final _pinController = TextEditingController();
  String? _erreur;
  bool _enCours = false;
  bool _modeRecuperation = false;
  Timer? _minuteur;
  int _secondesBlocage = 0;
  bool _blocageInitialise = false;

  bool get _bloque => _secondesBlocage > 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_blocageInitialise) return;
    _blocageInitialise = true;
    final blocage = context.read<PinProvider>().blocagePin;
    if (blocage > Duration.zero) {
      _demarrerCompteARebours(blocage);
    }
  }

  @override
  void dispose() {
    _minuteur?.cancel();
    _pinController.dispose();
    super.dispose();
  }

  void _demarrerCompteARebours(Duration duree) {
    _minuteur?.cancel();
    final secondes = duree.inMilliseconds <= 0
        ? 0
        : (duree.inMilliseconds / 1000).ceil();
    setState(() => _secondesBlocage = secondes);
    if (secondes <= 0) return;
    _minuteur = Timer.periodic(const Duration(seconds: 1), (minuteur) {
      if (!mounted) {
        minuteur.cancel();
        return;
      }
      setState(() {
        _secondesBlocage--;
        if (_secondesBlocage <= 0) {
          _secondesBlocage = 0;
          minuteur.cancel();
        }
      });
    });
  }

  Future<void> _valider() async {
    if (_bloque) return;
    final pin = _pinController.text.trim();
    if (pin.isEmpty) return;
    setState(() {
      _enCours = true;
      _erreur = null;
    });
    final provider = context.read<PinProvider>();
    final ok = await provider.deverrouiller(pin);
    if (!mounted) return;
    if (!ok) {
      final blocage = provider.blocagePin;
      setState(() {
        _enCours = false;
        _pinController.clear();
        _erreur = blocage > Duration.zero || provider.erreurStockage
            ? null
            : 'Code incorrect.';
      });
      if (blocage > Duration.zero) {
        _demarrerCompteARebours(blocage);
      }
    }
  }

  Future<void> _reessayer() async {
    setState(() => _enCours = true);
    await context.read<PinProvider>().recharger();
    if (!mounted) return;
    setState(() => _enCours = false);
  }

  void _codeOublie() {
    setState(() => _modeRecuperation = true);
  }

  void _retourSaisiePin() {
    setState(() => _modeRecuperation = false);
  }

  @override
  Widget build(BuildContext context) {
    final pin = context.watch<PinProvider>();

    if (_modeRecuperation) {
      return Scaffold(
        body: SafeArea(
          child: RecuperationPinPanel(onAnnuler: _retourSaisiePin),
        ),
      );
    }

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.sizeOf(context).height - 48,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.lock_outline, size: 48, color: Colors.teal),
                  const SizedBox(height: 16),
                  Text(
                    'Application verrouillée',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _pinController,
                    autofocus: true,
                    enabled: !_bloque,
                    obscureText: true,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textInputAction: TextInputAction.done,
                    maxLength: 6,
                    style: const TextStyle(fontSize: 24, letterSpacing: 8),
                    decoration: const InputDecoration(
                      counterText: '',
                      labelText: 'Code PIN',
                    ),
                    onSubmitted: (_) => _valider(),
                  ),
                  if (_bloque) ...[
                    const SizedBox(height: 4),
                    Text(
                      messageBlocage(Duration(seconds: _secondesBlocage)),
                      style: const TextStyle(color: Colors.red),
                      textAlign: TextAlign.center,
                    ),
                  ] else if (_erreur != null) ...[
                    const SizedBox(height: 4),
                    Text(_erreur!, style: const TextStyle(color: Colors.red)),
                  ],
                  if (pin.erreurStockage) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Stockage sécurisé indisponible.',
                      style: TextStyle(color: Colors.red),
                      textAlign: TextAlign.center,
                    ),
                    TextButton(
                      onPressed: _enCours ? null : _reessayer,
                      child: const Text('Réessayer'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _enCours || _bloque ? null : _valider,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 48),
                    ),
                    child: _enCours
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Déverrouiller'),
                  ),
                  TextButton(
                    onPressed: _enCours ? null : _codeOublie,
                    child: const Text('Code PIN oublié ?'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
