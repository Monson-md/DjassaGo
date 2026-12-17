// Tests unitaires B3c : délai de redemande du PIN dans PinProvider
// (faux réglage + fausse horloge injectés).

import 'package:caisse_de_poche/providers/pin_provider.dart';
import 'package:caisse_de_poche/services/pin_service.dart';
import 'package:caisse_de_poche/services/reglage_delai_verrouillage.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_reglage_delai_verrouillage.dart';
import 'support/fake_stockage_securise.dart';

Future<void> _attendrePret(PinProvider pin) async {
  for (var i = 0; i < 200 && !pin.pret; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(
    pin.pret,
    isTrue,
    reason: 'PinProvider devrait avoir fini son chargement',
  );
}

Future<PinService> _serviceAvecPin() async {
  final service = PinService(
    stockage: FakeStockageSecurise(),
    iterations: 1,
    executerEnIsolate: false,
  );
  await service.definirPin(
    '1234',
    question: 'Question secrète ?',
    reponse: 'reponse',
  );
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('défaut immédiat : paused verrouille', () async {
    final service = await _serviceAvecPin();
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(),
      horloge: () => DateTime(2026, 1, 1, 12),
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);

    expect(pin.delaiVerrouillage, DelaiVerrouillage.immediat);
    expect(await pin.deverrouiller('1234'), isTrue);
    expect(pin.verrouille, isFalse);

    pin.gererCycleDeVie(AppLifecycleState.paused);
    expect(pin.verrouille, isTrue);
  });

  test(
    'délai 30 s : 29 s => pas de verrou ; 30 s => verrou ; 31 s => verrou',
    () async {
      var maintenant = DateTime(2026, 1, 1, 12);
      final service = await _serviceAvecPin();
      final pin = PinProvider(
        service: service,
        reglageDelai: FakeReglageDelaiVerrouillage(
          valeur: DelaiVerrouillage.trenteSecondes,
        ),
        horloge: () => maintenant,
        delaiReessai: Duration.zero,
      );
      addTearDown(pin.dispose);
      await _attendrePret(pin);

      for (final secondes in [29, 30, 31]) {
        expect(await pin.deverrouiller('1234'), isTrue);
        expect(pin.verrouille, isFalse, reason: 'avant cycle $secondes s');
        pin.gererCycleDeVie(AppLifecycleState.paused);
        maintenant = maintenant.add(Duration(seconds: secondes));
        pin.gererCycleDeVie(AppLifecycleState.resumed);
        expect(
          pin.verrouille,
          secondes >= 30,
          reason: 'écoulé $secondes s avec un délai de 30 s',
        );
      }
    },
  );

  test('horloge qui recule (écart négatif) => verrou', () async {
    var maintenant = DateTime(2026, 1, 1, 12);
    final service = await _serviceAvecPin();
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(
        valeur: DelaiVerrouillage.cinqMinutes,
      ),
      horloge: () => maintenant,
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    pin.gererCycleDeVie(AppLifecycleState.paused);
    maintenant = maintenant.subtract(const Duration(seconds: 5));
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isTrue);
  });

  test('erreur de lecture du réglage => immédiat', () async {
    final service = await _serviceAvecPin();
    final reglage = FakeReglageDelaiVerrouillage(
      valeur: DelaiVerrouillage.cinqMinutes,
      erreurLecture: StateError('réglage illisible'),
    );
    final pin = PinProvider(
      service: service,
      reglageDelai: reglage,
      horloge: () => DateTime(2026, 1, 1, 12),
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);

    // Lecture synchrone dans le constructeur, avant même la fin du chargement.
    expect(pin.delaiVerrouillage, DelaiVerrouillage.immediat);
    expect(reglage.lectures, 1);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    pin.gererCycleDeVie(AppLifecycleState.paused);
    expect(pin.verrouille, isTrue);
  });

  test('erreur de lecture de l\'horloge => verrou', () async {
    var maintenant = DateTime(2026, 1, 1, 12);
    var horlogeEnErreur = false;
    final service = await _serviceAvecPin();
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(
        valeur: DelaiVerrouillage.trenteSecondes,
      ),
      horloge: () {
        if (horlogeEnErreur) throw StateError('horloge illisible');
        return maintenant;
      },
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    // Erreur au moment du passage en arrière-plan : verrouillage immédiat.
    horlogeEnErreur = true;
    pin.gererCycleDeVie(AppLifecycleState.paused);
    expect(pin.verrouille, isTrue);

    // Erreur au moment du retour au premier plan : verrouillage aussi.
    horlogeEnErreur = false;
    expect(await pin.deverrouiller('1234'), isTrue);
    pin.gererCycleDeVie(AppLifecycleState.paused);
    maintenant = maintenant.add(const Duration(seconds: 5));
    horlogeEnErreur = true;
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isTrue);
  });

  test(
    'démarrage à froid avec délai 5 min => verrouille == true après chargement',
    () async {
      final service = await _serviceAvecPin();
      final pin = PinProvider(
        service: service,
        reglageDelai: FakeReglageDelaiVerrouillage(
          valeur: DelaiVerrouillage.cinqMinutes,
        ),
        horloge: () => DateTime(2026, 1, 1, 12),
        delaiReessai: Duration.zero,
      );
      addTearDown(pin.dispose);

      await _attendrePret(pin);
      expect(pin.delaiVerrouillage, DelaiVerrouillage.cinqMinutes);
      expect(pin.verrouille, isTrue);
    },
  );

  test(
    'premier horodatage conservé : paused T0, hidden T0+20 s, resumed T0+35 s => verrou 30 s',
    () async {
      var maintenant = DateTime(2026, 1, 1, 12);
      final service = await _serviceAvecPin();
      final pin = PinProvider(
        service: service,
        reglageDelai: FakeReglageDelaiVerrouillage(
          valeur: DelaiVerrouillage.trenteSecondes,
        ),
        horloge: () => maintenant,
        delaiReessai: Duration.zero,
      );
      addTearDown(pin.dispose);
      await _attendrePret(pin);
      expect(await pin.deverrouiller('1234'), isTrue);

      final t0 = maintenant;
      pin.gererCycleDeVie(AppLifecycleState.paused);
      maintenant = t0.add(const Duration(seconds: 20));
      pin.gererCycleDeVie(AppLifecycleState.hidden);
      maintenant = t0.add(const Duration(seconds: 35));
      pin.gererCycleDeVie(AppLifecycleState.resumed);

      expect(pin.verrouille, isTrue);
    },
  );

  test('changement dynamique du délai', () async {
    var maintenant = DateTime(2026, 1, 1, 12);
    final service = await _serviceAvecPin();
    final reglage = FakeReglageDelaiVerrouillage(
      valeur: DelaiVerrouillage.trenteSecondes,
    );
    final pin = PinProvider(
      service: service,
      reglageDelai: reglage,
      horloge: () => maintenant,
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    pin.gererCycleDeVie(AppLifecycleState.paused);
    maintenant = maintenant.add(const Duration(seconds: 10));
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isFalse);

    // Passage à 5 minutes : 60 s ne verrouille plus.
    expect(
      await pin.definirDelaiVerrouillage(DelaiVerrouillage.cinqMinutes),
      isTrue,
    );
    expect(pin.delaiVerrouillage, DelaiVerrouillage.cinqMinutes);
    pin.gererCycleDeVie(AppLifecycleState.paused);
    maintenant = maintenant.add(const Duration(seconds: 60));
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isFalse);

    // Passage à 1 minute : 60 s pile verrouille.
    expect(
      await pin.definirDelaiVerrouillage(DelaiVerrouillage.uneMinute),
      isTrue,
    );
    pin.gererCycleDeVie(AppLifecycleState.paused);
    maintenant = maintenant.add(const Duration(seconds: 60));
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isTrue);
  });

  test('échec d\'écriture => ancienne valeur conservée', () async {
    final service = await _serviceAvecPin();
    final reglage = FakeReglageDelaiVerrouillage(
      valeur: DelaiVerrouillage.trenteSecondes,
    );
    final pin = PinProvider(
      service: service,
      reglageDelai: reglage,
      horloge: () => DateTime(2026, 1, 1, 12),
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);

    reglage.erreurEcriture = StateError('disque plein');
    final resultat = await pin.definirDelaiVerrouillage(
      DelaiVerrouillage.cinqMinutes,
    );

    expect(resultat, isFalse);
    expect(pin.delaiVerrouillage, DelaiVerrouillage.trenteSecondes);
    expect(reglage.valeur, DelaiVerrouillage.trenteSecondes);
    expect(reglage.ecritures, 1);
  });

  test('inactive seul puis resumed => pas de verrou', () async {
    var maintenant = DateTime(2026, 1, 1, 12);
    final service = await _serviceAvecPin();
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(),
      horloge: () => maintenant,
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    pin.gererCycleDeVie(AppLifecycleState.inactive);
    maintenant = maintenant.add(const Duration(seconds: 1));
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isFalse);
  });

  test('detached ignoré, resumed sans départ ne verrouille pas', () async {
    final service = await _serviceAvecPin();
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(),
      horloge: () => DateTime(2026, 1, 1, 12),
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(await pin.deverrouiller('1234'), isTrue);

    pin.gererCycleDeVie(AppLifecycleState.detached);
    pin.gererCycleDeVie(AppLifecycleState.resumed);
    expect(pin.verrouille, isFalse);
  });

  test('sans PIN configuré, paused ne verrouille rien', () async {
    final service = PinService(
      stockage: FakeStockageSecurise(),
      iterations: 1,
      executerEnIsolate: false,
    );
    final pin = PinProvider(
      service: service,
      reglageDelai: FakeReglageDelaiVerrouillage(),
      horloge: () => DateTime(2026, 1, 1, 12),
      delaiReessai: Duration.zero,
    );
    addTearDown(pin.dispose);
    await _attendrePret(pin);
    expect(pin.pinConfigure, isFalse);

    pin.gererCycleDeVie(AppLifecycleState.paused);
    expect(pin.verrouille, isFalse);
  });
}
