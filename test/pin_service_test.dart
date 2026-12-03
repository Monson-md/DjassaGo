// Tests du service PIN B3b : PBKDF2-HMAC-SHA256, format JSON v2,
// migration paresseuse des anciennes clés, anti-force brute persistant,
// concurrence, validation et normalisation de la réponse secrète.

import 'dart:convert';

import 'package:caisse_de_poche/services/pin_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_stockage_securise.dart';

String _legacyHash(String valeur, String sel) =>
    sha256.convert(utf8.encode('$sel:$valeur')).toString();

Map<String, dynamic> _json(Map<String, String> valeurs, String cle) {
  final brut = valeurs[cle];
  expect(brut, isNotNull, reason: 'Enregistrement $cle attendu');
  return jsonDecode(brut!) as Map<String, dynamic>;
}

void main() {
  group('hachage v2', () {
    test(
      'bon PIN accepté, mauvais refusé, enregistrement JSON versionné',
      () async {
        final stockage = FakeStockageSecurise();
        final service = PinService(stockage: stockage, iterations: 1);

        await service.definirPin(
          '4821',
          question: 'Nom de mon premier client ?',
          reponse: 'Aya',
        );

        expect(await service.verifierPin('4821'), isTrue);
        expect(await service.verifierPin('0000'), isFalse);

        final valeurs = stockage.valeurs;
        final enregistrement = _json(valeurs, 'pin_verrou_v2');
        expect(enregistrement['v'], PinService.versionEnregistrement);
        expect(enregistrement['algo'], PinService.algorithmePbkdf2);
        expect(enregistrement['iter'], 1);
        expect(enregistrement['sel'], isA<String>());
        expect(
          base64Url.decode(enregistrement['sel'] as String),
          hasLength(16),
        );
        expect(enregistrement['hash'], isA<String>());
        expect(enregistrement['echecs'], 1);
        expect(enregistrement['verrouJusqua'], isNull);
        // Aucune ancienne clé, et le PIN en clair n'apparaît jamais.
        expect(valeurs.containsKey('pin_hash'), isFalse);
        expect(valeurs.containsKey('pin_sel'), isFalse);
        expect(valeurs.values.any((v) => v == '4821'), isFalse);
        // La réponse secrète a son propre enregistrement.
        expect(
          _json(valeurs, 'pin_reponse_v2')['algo'],
          PinService.algorithmePbkdf2,
        );
        expect(valeurs['pin_question'], 'Nom de mon premier client ?');
      },
    );

    test('deux sels aléatoires donnent deux hashs différents', () async {
      final s1 = FakeStockageSecurise();
      final s2 = FakeStockageSecurise();
      await PinService(
        stockage: s1,
        iterations: 1,
      ).definirPin('1234', question: 'Q', reponse: 'R');
      await PinService(
        stockage: s2,
        iterations: 1,
      ).definirPin('1234', question: 'Q', reponse: 'R');

      final e1 = _json(s1.valeurs, 'pin_verrou_v2');
      final e2 = _json(s2.valeurs, 'pin_verrou_v2');
      expect(e1['sel'], isNot(e2['sel']));
      expect(e1['hash'], isNot(e2['hash']));
    });
  });

  group('migration paresseuse', () {
    test(
      'ancien PIN valide : réécrit en v2 puis anciennes clés supprimées',
      () async {
        const sel = 'ancien-sel-pin';
        final stockage = FakeStockageSecurise(
          valeurs: {
            'pin_hash': _legacyHash('1234', sel),
            'pin_sel': sel,
            'pin_question': 'Question ?',
          },
        );
        final service = PinService(stockage: stockage, iterations: 1);

        expect(await service.verifierPin('1234'), isTrue);

        final valeurs = stockage.valeurs;
        expect(valeurs.containsKey('pin_hash'), isFalse);
        expect(valeurs.containsKey('pin_sel'), isFalse);
        final enregistrement = _json(valeurs, 'pin_verrou_v2');
        expect(enregistrement['algo'], PinService.algorithmePbkdf2);
        expect(await service.verifierPin('1234'), isTrue);
        expect(await service.verifierPin('0000'), isFalse);
      },
    );

    test(
      'ancien PIN faux : rien n\'est migré, les anciennes clés restent',
      () async {
        const sel = 'ancien-sel-pin';
        final hash = _legacyHash('1234', sel);
        final stockage = FakeStockageSecurise(
          valeurs: {
            'pin_hash': hash,
            'pin_sel': sel,
            'pin_question': 'Question ?',
          },
        );
        final service = PinService(stockage: stockage, iterations: 1);

        expect(await service.verifierPin('0000'), isFalse);

        final valeurs = stockage.valeurs;
        expect(valeurs['pin_hash'], hash);
        expect(valeurs['pin_sel'], sel);
        // Le compteur persiste dans un état au format v2, mais le hash reste
        // l'ancien : aucune migration PBKDF2 n'a eu lieu.
        final enregistrement = _json(valeurs, 'pin_verrou_v2');
        expect(enregistrement['algo'], PinService.algorithmeLegacy);
        expect(enregistrement['hash'], hash);
      },
    );
  });

  group('anti-force brute', () {
    test('5 échecs puis paliers 30 s, 1 min, 5 min, 15 min, 30 min ; '
        'succès remet le compteur à zéro', () async {
      var maintenant = DateTime(2026, 1, 1, 12);
      final stockage = FakeStockageSecurise();
      final service = PinService(
        stockage: stockage,
        iterations: 1,
        horloge: () => maintenant,
      );
      await service.definirPin('1234', question: 'Q', reponse: 'R');

      for (var i = 1; i <= 4; i++) {
        final resultat = await service.verifierPinDetaille('0000');
        expect(resultat.succes, isFalse);
        expect(resultat.blocageRestant, isNull, reason: 'échec $i');
      }

      final cinquieme = await service.verifierPinDetaille('0000');
      expect(cinquieme.succes, isFalse);
      expect(cinquieme.blocageRestant, const Duration(seconds: 30));
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['echecs'], 5);

      // Pendant le blocage : refus sans incrément, même avec le bon PIN.
      final bloque = await service.verifierPinDetaille('1234');
      expect(bloque.succes, isFalse);
      expect(bloque.blocageRestant, const Duration(seconds: 30));
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['echecs'], 5);

      maintenant = maintenant.add(const Duration(seconds: 31));
      final sixieme = await service.verifierPinDetaille('0000');
      expect(sixieme.blocageRestant, const Duration(minutes: 1));

      maintenant = maintenant.add(const Duration(minutes: 1, seconds: 1));
      final septieme = await service.verifierPinDetaille('0000');
      expect(septieme.blocageRestant, const Duration(minutes: 5));

      maintenant = maintenant.add(const Duration(minutes: 5, seconds: 1));
      final huitieme = await service.verifierPinDetaille('0000');
      expect(huitieme.blocageRestant, const Duration(minutes: 15));

      maintenant = maintenant.add(const Duration(minutes: 15, seconds: 1));
      final neuvieme = await service.verifierPinDetaille('0000');
      expect(neuvieme.blocageRestant, const Duration(minutes: 30));

      // Au-delà, le plafond reste 30 min.
      maintenant = maintenant.add(const Duration(minutes: 30, seconds: 1));
      final dixieme = await service.verifierPinDetaille('0000');
      expect(dixieme.blocageRestant, const Duration(minutes: 30));

      // Un succès remet tout à zéro : l'échec suivant ne bloque pas.
      maintenant = maintenant.add(const Duration(minutes: 30, seconds: 1));
      expect(await service.verifierPin('1234'), isTrue);
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['echecs'], 0);
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['verrouJusqua'], isNull);

      final apresSucces = await service.verifierPinDetaille('0000');
      expect(apresSucces.blocageRestant, isNull);
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['echecs'], 1);
    });

    test('le compteur et le blocage survivent à un nouveau service', () async {
      final maintenant = DateTime(2026, 1, 1, 12);
      final stockage = FakeStockageSecurise();
      final premier = PinService(
        stockage: stockage,
        iterations: 1,
        horloge: () => maintenant,
      );
      await premier.definirPin('1234', question: 'Q', reponse: 'R');
      for (var i = 0; i < 5; i++) {
        await premier.verifierPinDetaille('0000');
      }

      // Redémarrage simulé : nouvelle instance sur le même stockage.
      final second = PinService(
        stockage: stockage,
        iterations: 1,
        horloge: () => maintenant,
      );
      expect(await second.blocageRestantPin(), const Duration(seconds: 30));
      expect(await second.verifierPin('1234'), isFalse);

      // L'horloge a avancé au-delà du blocage : le bon PIN est accepté.
      final apres = PinService(
        stockage: stockage,
        iterations: 1,
        horloge: () => maintenant.add(const Duration(seconds: 31)),
      );
      expect(await apres.verifierPin('1234'), isTrue);
    });

    test(
      'verrouJusqua absurde (année 2100) plafonné à maintenant + 30 min',
      () async {
        final maintenant = DateTime(2026, 1, 1, 12);
        final stockage = FakeStockageSecurise();
        final service = PinService(
          stockage: stockage,
          iterations: 1,
          horloge: () => maintenant,
        );
        await service.definirPin('1234', question: 'Q', reponse: 'R');

        final enregistrement = _json(stockage.valeurs, 'pin_verrou_v2');
        enregistrement['verrouJusqua'] = DateTime(2100).toIso8601String();
        await stockage.ecrire('pin_verrou_v2', jsonEncode(enregistrement));

        final restant = await service.blocageRestantPin();
        expect(restant, lessThanOrEqualTo(const Duration(minutes: 30)));
        expect(restant, greaterThan(const Duration(minutes: 29)));

        final corrige = _json(stockage.valeurs, 'pin_verrou_v2');
        final echeance = DateTime.parse(corrige['verrouJusqua'] as String);
        expect(
          echeance.isAfter(maintenant.add(const Duration(minutes: 30))),
          isFalse,
        );
      },
    );

    test('deux vérifications simultanées : compteur cohérent', () async {
      final stockage = FakeStockageSecurise();
      final service = PinService(stockage: stockage, iterations: 1);
      await service.definirPin('1234', question: 'Q', reponse: 'R');

      final resultats = await Future.wait([
        service.verifierPinDetaille('0000'),
        service.verifierPinDetaille('0001'),
        service.verifierPinDetaille('0002'),
        service.verifierPinDetaille('0003'),
        service.verifierPinDetaille('0004'),
      ]);

      expect(resultats.every((r) => !r.succes), isTrue);
      expect(resultats.last.blocageRestant, const Duration(seconds: 30));
      expect(_json(stockage.valeurs, 'pin_verrou_v2')['echecs'], 5);
      expect(await service.verifierPin('1234'), isFalse);
    });
  });

  group('validation', () {
    test('PIN de 3 chiffres, lettres ou 7 chiffres refusé', () async {
      final service = PinService(
        stockage: FakeStockageSecurise(),
        iterations: 1,
      );
      for (final invalide in ['123', 'abcd', '1234567', '12 34', '']) {
        await expectLater(
          service.definirPin(invalide, question: 'Q', reponse: 'R'),
          throwsArgumentError,
          reason: 'definirPin($invalide)',
        );
        expect(
          () => service.reinitialiserPin(invalide),
          throwsArgumentError,
          reason: 'reinitialiserPin($invalide)',
        );
        expect(
          () => service.reinitialiserPinApresReponse('R', invalide),
          throwsArgumentError,
          reason: 'reinitialiserPinApresReponse($invalide)',
        );
      }
      expect(PinService.pinValide('0000'), isTrue);
      expect(PinService.pinValide('123456'), isTrue);
    });
  });

  group('réponse secrète', () {
    test('accents, majuscules et espaces multiples acceptés', () async {
      final stockage = FakeStockageSecurise();
      final service = PinService(stockage: stockage, iterations: 1);
      await service.definirPin(
        '1234',
        question: 'Q',
        reponse: 'École  Sainte-Claire',
      );

      expect(await service.verifierReponse('  ecole sainte-claire '), isTrue);
      expect(await service.verifierReponse('ECOLE   SAINTE-CLAIRE'), isTrue);
      expect(await service.verifierReponse('école ste-claire'), isFalse);
    });

    test('mauvaise réponse comptée, succès remet le compteur à zéro', () async {
      final stockage = FakeStockageSecurise();
      final service = PinService(stockage: stockage, iterations: 1);
      await service.definirPin('1234', question: 'Q', reponse: 'Aya');

      final mauvaise = await service.verifierReponseDetaille('non');
      expect(mauvaise.succes, isFalse);
      expect(_json(stockage.valeurs, 'pin_reponse_v2')['echecs'], 1);

      expect(await service.verifierReponse('AYA'), isTrue);
      expect(_json(stockage.valeurs, 'pin_reponse_v2')['echecs'], 0);
    });

    test('ancien format accepté puis migré', () async {
      const sel = 'ancien-sel-reponse';
      final stockage = FakeStockageSecurise(
        valeurs: {
          // Ancienne normalisation : minuscules mais accents conservés.
          'pin_reponse_hash': _legacyHash('école', sel),
          'pin_reponse_sel': sel,
        },
      );
      final service = PinService(stockage: stockage, iterations: 1);

      expect(await service.verifierReponse('ÉCOLE'), isTrue);
      final valeurs = stockage.valeurs;
      expect(valeurs.containsKey('pin_reponse_hash'), isFalse);
      expect(valeurs.containsKey('pin_reponse_sel'), isFalse);
      expect(
        _json(valeurs, 'pin_reponse_v2')['algo'],
        PinService.algorithmePbkdf2,
      );
      expect(await service.verifierReponse('ecole'), isTrue);
    });

    test(
      'reinitialiserPinApresReponse vérifie dans le service et compte les échecs',
      () async {
        final stockage = FakeStockageSecurise();
        final service = PinService(stockage: stockage, iterations: 1);
        await service.definirPin('1234', question: 'Q', reponse: 'Aya');

        final echec = await service.reinitialiserPinApresReponse(
          'mauvaise',
          '9999',
        );
        expect(echec.succes, isFalse);
        expect(await service.verifierPin('1234'), isTrue);
        expect(await service.verifierPin('9999'), isFalse);
        expect(_json(stockage.valeurs, 'pin_reponse_v2')['echecs'], 1);

        final succes = await service.reinitialiserPinApresReponse(
          'AYA',
          '9999',
        );
        expect(succes.succes, isTrue);
        expect(await service.verifierPin('1234'), isFalse);
        expect(await service.verifierPin('9999'), isTrue);
      },
    );
  });
}
