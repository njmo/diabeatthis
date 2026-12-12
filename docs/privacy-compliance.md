# Prywatność i RODO — zgodność i lista kroków

Opis dla użytkowników jest w [wiki: Prywatność i dane](wiki/Privacy.md), a formalna
polityka w [`hosting/public/privacy`](../hosting/public/privacy/index.html)
(https://diabeatthis.app/privacy/). Ten dokument opisuje, jak aplikacja realizuje
wymagania, i zawiera kroki, które trzeba wykonać poza kodem.

## Co jest w kodzie

| Wymaganie | Realizacja |
|---|---|
| Informacja o przetwarzaniu (art. 13) | Arkusz „Jak przechowujemy Twoje dane” w pierwszym kroku konfiguracji i w Ustawieniach (`lib/common/privacy/privacy_info_sheet.dart`), link do polityki na stronie |
| Wyraźna zgoda na dane o zdrowiu (art. 9 ust. 2 lit. a), osobna dla każdego celu | `lib/common/privacy/data_consent*.dart`, `DataConsentScope`: `family` (zatwierdzenie opiekuna, dołączenie, włączenie synchronizacji rodzinnej), `backup` (prywatna kopia), `ai` (analiza posiłku, dnia, zdjęcia), `icons` (dobór ikon). AI sprawdza zakres per cel w `ConsentGatedAiService` |
| Rozliczalność zgody (art. 7 ust. 1) | Każde konto potwierdza samo. Wersja tekstu, data i godzina udzielenia i cofnięcia: na telefonie (per konto) i w `users/{uid}/consentEvents/{kind-action-ms}`, tylko dopisywanie (`consent_events.dart`, `consent_record_sync.dart`, reguły w `firestore.rules`, test `test/rules/account_consents.test.cjs`). To samo dla informacji o wyrobie medycznym (`medicalNotice`). Zmiana treści: podnieś `currentDataConsentVersion` / `currentMedicalDisclaimerVersion` |
| Cofnięcie zgody (art. 7 ust. 3) | Ustawienia → Twoje dane (pod kontem Google): przełącznik dla każdego celu, jak w reszcie Ustawień; wyłączenie pyta o potwierdzenie |
| Prawo do usunięcia (art. 17) | Na prośbę na kontakt@diabeatthis.app; w aplikacji Ustawienia → Konto Google → Poproś o usunięcie konta otwiera gotowy e-mail z ID konta. Administrator wykonuje `backend/family/tools/delete_account.cjs` |
| Prawo do przenoszenia (art. 20) | Ustawienia → Baza danych → Eksportuj do pliku (JSON) |
| Minimalizacja | Glukoza i insulina nie trafiają do Firebase; token Nightscout zostaje na telefonie; eksport do AI bez identyfikatorów Nightscout i danych konta |

### Obsługa prośby o usunięcie konta

1. Sprawdź, czy prośba przyszła z adresu konta (albo zweryfikuj nadawcę). O dane
   dziecka prosi rodzic lub opiekun prawny.
2. W `backend/family`, z uprawnieniami administratora projektu
   (`gcloud auth application-default login`), uruchom podgląd:
   `node tools/delete_account.cjs PROJECT_ID EMAIL`.
3. Wykonaj: dodaj `--apply`. Dla konta dziecka z podłączonymi opiekunami dodaj też
   `--delete-family-with-caregivers` (usuwa całą rodzinę i członkostwa opiekunów).
   Skrypt blokuje zapisy do dokumentów konta i odbiera dostęp do danych rodziny
   przed ich czyszczeniem. Jeśli operacja się przerwie, ponów ją z tym samym UID.
   Po zakończeniu skrypt usuwa z blokady dane potrzebne do ponowienia, a samą
   blokadę Firestore usuwa automatycznie po upływie jej ważności.
4. Odpowiedz z potwierdzeniem. Termin: bez zbędnej zwłoki, najpóźniej miesiąc.

Co usuwa skrypt:

- **Opiekun:** odłącza się od rodziny (jak `disconnectFamilyMemberV2`), potem
  usuwane są jego dokumenty i konto Firebase Auth. Dane dziecka zostają.
- **Dziecko:** cała rodzina `families/{id}` z podkolekcjami, zaproszenia,
  członkostwa i sloty powiadomień pozostałych członków dla tej rodziny.
- Zawsze: `users/{uid}`, `soloMirrors/{uid}`, sygnały, preferencje, sloty
  powiadomień, zgłoszenia dołączenia z profilem Google, konto Auth.
- Nie są usuwane: dane lokalne, Nightscout, wiadomości opiekuna w czacie rodzinnym
  (wygasają według retencji), dane już wyświetlone na innych telefonach,
  zahaszowane liczniki limitów.

## Do zrobienia poza kodem

### Wdrożenie

1. W `backend/family` uruchom `firebase deploy --only firestore:rules,firestore:indexes` **przed** wydaniem aplikacji i przed użyciem skryptu usuwania kont. Reguły obsługują historię zgód oraz blokadę zapisów klienta podczas usuwania konta. Konfiguracja indeksów włącza automatyczne usuwanie wygasłych blokad.
2. Strona: publikuje ją workflow po merge do develop (`firebase-hosting.yml`), albo ręcznie w `hosting/` `firebase deploy --only hosting`.
3. Skrzynka kontakt@diabeatthis.app musi działać i być sprawdzana.

### Konsola Firebase / Google Cloud

- [ ] Sprawdź lokalizację Firestore (Project settings → General → Default GCP
  resource location). Jeśli jest poza UE, dopisz to w sekcji „Odbiorcy” polityki.
- [ ] Zaakceptuj warunki przetwarzania danych: Google Cloud console → IAM & Admin
  → Settings → Data processing terms (Cloud Data Processing Addendum).
- [ ] Firebase AI Logic używa Gemini Developer API (`FirebaseAI.googleAI()`). Na
  bezpłatnym poziomie Google może używać treści do ulepszania usług — przy danych
  o zdrowiu wymagany jest plan płatny (Blaze, paid tier). Alternatywa: Vertex AI
  Gemini API w regionie UE (`FirebaseAI.vertexAI(location: 'europe-west1')`).
- [ ] Firebase Analytics i Crashlytics nie są używane — nie włączaj ich bez
  aktualizacji polityki i formularza Data safety.

### Google Play Console

**Data safety**

- Zbieranie danych: tak. Udostępnianie stronom trzecim: nie (Google działa jako
  usługodawca; wysyłka do OpenAI następuje na żądanie użytkownika jego kluczem).
- Szyfrowanie w transmisji: tak. Możliwość usunięcia danych: tak.
- URL usuwania konta: `https://diabeatthis.app/privacy/#delete-account`
  (prośba e-mailem; w aplikacji przycisk „Poproś o usunięcie konta”).

| Typ danych | Zbierane | Cel | Opcjonalne |
|---|---|---|---|
| Imię i nazwisko, adres e-mail, identyfikator użytkownika | tak | Zarządzanie kontem, działanie aplikacji | tak (logowanie) |
| Informacje o zdrowiu (posiłki, notatki o stresie) | tak | Działanie aplikacji | tak (rodzina, kopia, AI) |
| Informacje o aktywności fizycznej | tak | Działanie aplikacji | tak |
| Wiadomości w aplikacji (czat rodzinny) | tak | Działanie aplikacji | tak |
| Zdjęcia (etykiety, jedzenie — do AI) | tak, przetwarzane efemerycznie | Działanie aplikacji | tak |
| Identyfikatory urządzenia (token FCM, App Check) | tak | Działanie aplikacji, ochrona przed nadużyciami | nie przy logowaniu |

Glukoza i insulina z Nightscout/AAPS zostają na telefonie, ale trafiają do AI przy
analizie dnia — to mieści się w „Informacjach o zdrowiu”.

**Deklaracja aplikacji zdrowotnych:** zaznacz zarządzanie chorobą/stanem zdrowia
(cukrzyca). Aplikacja nie jest wyrobem medycznym i nie podejmuje decyzji o
insulinie — to samo zastrzeżenie jest w README i opisie sklepu.

### App Store Connect

- Etykiety prywatności: te same kategorie co w Data safety (Health, Contact Info,
  User ID, Photos, Other User Content, Device ID), „nie służą do śledzenia”.
- Wytyczna 5.1.1(v) wymaga możliwości zainicjowania usunięcia konta w aplikacji.
  Przycisk „Poproś o usunięcie konta” to inicjuje, ale Apple woli pełne usunięcie
  bez kontaktu z obsługą — przy odrzuceniu w recenzji trzeba wrócić do usuwania
  w aplikacji (logika jest w `account_deletion.cjs`).

## Poza RODO: wyrób medyczny

Oprogramowanie wspierające decyzje terapeutyczne w cukrzycy może podlegać
rozporządzeniu MDR 2017/745 (reguła 11). Doradca posiłku z odpowiedziami typu
„insulina i czekaj” jest blisko tej granicy. Przed szerszą dystrybucją warto
skonsultować klasyfikację z prawnikiem.
