# Cloud Functions i migracja odczytów

Zakres obejmuje eksporty backendów `family` i `ingredient_catalog`. Klasyfikacja pokazuje efekt biznesowy. Limiter może zapisywać licznik także przy operacji odczytu.

## Aktualny stan kodu aplikacji i backendu

- **Rodzina, 4 eksporty.** `createFamilyInviteV2`, `requestFamilyJoinV2`, `decideFamilyJoinV2`, `disconnectFamilyMemberV2`. Generator zaproszeń i krótki kod korzystają z prywatnego indeksu HMAC. QR i krótki kod korzystają z jednego endpointu `requestFamilyJoinV2`. Decyzja i odłączenie nadal przechodzą przez backend.
- **FCM, 2 eksporty.** `dispatchFamilyNotification` i `dispatchGlucoseSignal` (opcjonalny podgląd glikemii; cichy fallback iOS ma osobną bramę).
- **WidgetKit, 3 dodatkowe eksporty (domyślnie wyłączone).** `registerAppleGlucoseWidgetV1` (autoryzowana rejestracja i revoke), `checkAppleGlucoseWidgetV1` (admission bool), `dispatchAppleGlucoseWidget` (neutralny APNs push). Konfiguracja i sekrety wyłącznie na backendzie, nie w produkcyjnym kliencie.
- Aplikacja rejestruje czat i decyzje przez Firestore SDK w `familyPushDevices/{uid}/slots/{slot}`. Jeden dokument instalacji ma osobne ustawienia kanałów czatu, decyzji i podglądu glikemii. Wylogowanie próbuje usunąć dokument instalacji przed zakończeniem sesji. Odłączenie członka usuwa sloty kończonego członkostwa. Dispatcher wybiera odbiorców wyłącznie z aktualnych slotów SDK.
- **Retencja po zmianie ustawień.** Lokalny eksport `applyFamilyChatRetention` usunięto. Przebieg przejęła aplikacja głównego opiekuna.

Docelowy zakres podstawowych funkcji rodzinnych to parowanie, członkostwo i wspólny dispatcher FCM; WidgetKit jest osobną opcjonalną ścieżką. Zapis retencji przez Firestore SDK uruchamia zadanie głównego opiekuna. Zadanie fizycznie usuwa wygasłe wiadomości z rozmowy rodzinnej i rozmów prywatnych, następnie przelicza daty TTL pozostałych wiadomości stronami. Każda strona zapisuje postęp wraz ze zmianami. Ponowny odczyt ustawień wznawia pracę od ostatniego zapisanego kursora. Produkcyjny trigger można wycofać przy przełączeniu telefonów po weryfikacji pełnego przebiegu lokalnego.

Przy przenoszeniu retencji uprawnienie do zmiany ustawienia powinno pozostać niezależne od dostępu do treści. Główny opiekun może ustawiać okres całej rodzinie, a rozmowę prywatną odczytują jej uczestnicy. Przebieg SDK powinien operować na technicznych odwołaniach do wiadomości i kopii. Reguły muszą weryfikować operacje dotyczące TTL oraz usunięcia względem aktywnej rewizji, z zachowaniem blokady odczytu prywatnej treści przez osoby spoza rozmowy. Odbiór obejmuje skrócenie i wydłużenie okresu, restart między stronami oraz równoległą zmianę konfiguracji.

Przy skróceniu okresu najpierw usuwa się wiadomości starsze od nowej granicy wraz z kopiami, a potem przelicza TTL pozostałych dokumentów w paczkach SDK. Nowe odwołania prywatne zapisują czas utworzenia z serwera w tej samej paczce co wiadomość. Termin dla pozostałej historii trzeba uzgodnić z polityką cykli. Przy wydłużeniu okresu aktualizacja dokumentów, którym wygasa stare TTL, ma pierwszeństwo. Test reguł obejmuje zgodny czas i odmowę zapisu innej daty.

Ścieżka SDK wyznacza początkowy TTL po potwierdzeniu zapisu wiadomości lub karty prośby. Wylicza termin z serwerowego `createdAt` i zapisuje go razem z referencją retencji. Zapis wiadomości obejmuje trwały znacznik w `chatRetentionQueue/{uid}/pending/{messageId}`. Po ponownym uruchomieniu aplikacja nadawcy wznawia pracę z kolejki. Lokalny dispatcher odczytuje regułę, aby pominąć powiadomienia o wygasłych wiadomościach. Fizyczne sprzątanie wpisu, który wygasł przed nadaniem TTL, nastąpi po wznowieniu kolejki lub przy przeliczeniu retencji przez opiekuna.

Izolowany Firestore potwierdził zgodność daty nowego odwołania prywatnego z wiadomością i odrzucenie rozbieżnej daty (`chat_transactions`, 6/6). Regresja usuwania prywatnych wpisów też przeszła (1/1). Starsze odwołania bez pola `createdAt` nadal podlegają dotychczasowym regułom.

Zapytanie zwykłej historii odcina wpisy wcześniejsze od `directHistoryFloor`, także w rozmowie rodzinnej. Operacja retencji potrzebuje więc metadanych również dla czatu rodzinnego, aby po zapisaniu krótszego okresu nadal znaleźć dokumenty do fizycznego usunięcia. Indeks sprzątania powinien zawierać czas, identyfikator wiadomości i odwołania potrzebne do operacji, bez treści i odpowiedzi. Samo uprawnienie do zmiany retencji nie powinno pozwalać na listowanie wygasłej historii ani prywatnych wiadomości.

W kodzie przygotowano listowanie metadanych przez głównego opiekuna oraz weryfikację aktualizacji TTL i usunięcia według zapisanej polityki. `setFamilyRetention` nadal kończy się na transakcji ustawienia. Przed przełączeniem trzeba podpiąć wykonanie paczek do tej ścieżki, zsynchronizować kopie techniczne, obsłużyć wznowienie oraz sprawdzić wydłużenie okresu przed upływem poprzedniego TTL. Reguła oparta wyłącznie na bieżącej polityce nie uprawnia do wcześniejszego przeliczenia według jeszcze niezatwierdzonego okresu.
- **Usunięte lokalnie.** `getFamilyStatus`, `finalizeFamilySetup`, `projectFamilyMembershipStatus` i `projectFamilyInvitationStatus`. Klient składa widok z `users/{uid}/family/current`, rodziny, bezpiecznych profili i dokumentów zaproszeń. Kandydat widzi tylko własne zgłoszenie. Dane kandydata do akceptacji odczytuje wyłącznie uprawniona osoba. Status zaproszenia i zgłoszenia powstaje atomowo razem z zapisem parowania.
- Bieżące ścieżki danych mirrora, historii, biblioteki, planów, wiadomości czatu oraz próśb o dosłodzenie i decyzję używają Firestore SDK. Zegarek przekazuje akcje telefonowi przez Wear Data Layer. Status eksportów wdrożonych na produkcji wymaga osobnej weryfikacji.
- Wyszukiwarka składników dziecka otwierana z czatu korzysta z typowanych publikacji Firestore. Usunięto nieużywane wstrzyknięcie transportu callable z tego repozytorium i ekranu czatu.

Lokalne `npm test` w `backend/family` zakończyło się wynikiem 17 zaliczonych plików i 0 błędów. Testy reguł i stan faktycznie wdrożonych eksportów wymagają osobnej weryfikacji.

## Eksporty usunięte lokalnie

- Wycofano `fetchFamilyMirror`, `fetchFamilyMirrorView`, `fetchFamilyMealHeaders`, `fetchFamilyMealProgress`, `searchFamilyMirrorIngredients` i `fetchFamilyPlans`. Aplikacja czyta te dane przez Firestore SDK.
- Wycofano `submitFamilyPlan`, `claimFamilyPlan` i `acknowledgeFamilyPlan` wraz z kolejką komend. Opiekun zapisuje dokument bez ID w kolekcji docelowego typu. Telefon dziecka nadaje ID w Drift i publikuje je w tym samym dokumencie Firestore.
- Wycofano lokalne eksporty `ingestFamilyMirrorBatch` i `maintainFamilyMirror` oraz projekcję nagłówków. Historia pojawia się wraz z publikacją dokumentów posiłków.
- Lista szybkich produktów do dosłodzenia korzysta z `families/{familyId}/treatmentSettings/quickItems`. Opiekun zapisuje dokument przez SDK, a telefon dziecka najpierw sprawdza lokalne włączenie udostępniania. Przy włączonej opcji sprawdza członkostwo i obserwuje listę przez bazę secondary. Gdy udostępnianie jest wyłączone albo brak powiązania, używa własnej listy w Drift. Nowe edycje tej listy omijają kolejkę planów. Konkretne prośby o dosłodzenie nadal trafiają do `requests`.

## Odczyt

| Funkcja | Obszar i obecny widok |
|---|---|
| `fetchFamilyMirror` | Kontroler mirrora opiekuna, używany m.in. w Historii i Katalogu. Dziecko czyta odpowiedniki z Drift. |
| `fetchFamilyMirrorView` | Home i szczegóły opiekuna. Wspólne karty i części szczegółów, osobne kontenery i podpięcie danych. |
| `fetchFamilyMealProgress` | Podgląd postępu opiekuna. Karta postępu jest wspólna, sterowanie wymaga `canControlMeal`. |
| `fetchFamilyMealHeaders` | Wspólna lista historii posiłków, osobny dostawca danych. Odczyt callable także uzupełnia starszą projekcję nagłówków. |
| `fetchFamilyPlans` | Status operacji w rodzinnych kontenerach i kolejka do przetworzenia w runtime dziecka. Callable opiekuna również uzupełnia starszą projekcję statusów. |
| `searchFamilyMirrorIngredients` | Wybór, podgląd, porcje oraz szybkie produkty dla wybranego dziecka. Dziecko ma lokalną implementację odczytu. |
| `getFamilyStatus` | Wspólna konfiguracja rodziny i informacja o statusie powiązania, także w nagłówku opiekuna. |
| `getFamilyChatConfig` | Konfiguracja sesji, powiadomień, ustawień i potwierdzania dosłodzenia w aplikacji z Firebase używa Firestore SDK. Eksport usunięty z lokalnego kodu. Status produkcji pozostaje do zweryfikowania przy wdrożeniu. |
| `fetchFamilyChatMessages` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. |
| `fetchFamilyChatConversations` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. |
| `fetchFamilyChatMessageStates` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. |
| `fetchFamilyChatShortcuts` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. |
| `mealDecision` → `fetch` | Wycofane z aplikacji. Skrzynka obu ról czyta dokumenty próśb przez Firestore SDK. |

## Modyfikacja i operacje serwerowe

| Obszar | Funkcje |
|---|---|
| Powiązanie rodziny | `createFamilyInviteV2`, `requestFamilyJoinV2`, `decideFamilyJoinV2`, `disconnectFamilyMemberV2` |
| Mirror | Rejestracja i publikacja przez Firestore SDK. |
| Plany | Zapis komend, przejęcie, powiązanie ID i potwierdzenie przez Firestore SDK. |
| Czat | Lokalne eksporty operacji czatu, starego dosłodzenia oraz `applyFamilyChatRetention` usunięto. |
| Decyzje | Prośby i odpowiedzi przez Firestore SDK. Lokalny build typowany rejestruje urządzenia przez SDK. Serwer wysyła FCM. |
| Powiadomienia | `dispatchFamilyNotification` (czat/decyzje), `dispatchGlucoseSignal` (neutralny sygnał odczytu) |
| WidgetKit (opt-in) | `registerAppleGlucoseWidgetV1`, `checkAppleGlucoseWidgetV1`, `dispatchAppleGlucoseWidget` |

Docelowy przepływ w widoku to widget → controller lub use case → wspólny kontrakt danych → adapter Drift albo Firestore. Dla danych wspólnych całej rodzinie, takich jak czat i stan powiązania, obie role używają tego samego kontraktu z tym samym serwerowym źródłem prawdy. Uprawnienia w UI określają dostępność akcji, a reguły Firestore i stan rekordu rozstrzygają dostęp do danych i wykonanie operacji.

## Stan migracji lokalnej

- Test `push checks the Firestore conversation before presenting and acknowledging` korzysta z atrap bieżących adapterów odczytu i potwierdzeń Firestore. Sprawdza, że błędny identyfikator rozmowy nie prowadzi do pokazania powiadomienia ani zapisania potwierdzenia. Pozostałe testy oparte na wycofanych wywołaniach callable wymagają osobnego przeglądu.

- Odczyty mirrora, historii i postępu posiłków, wpisów opiekuna, składników, statusu rodziny oraz skrzynki decyzji korzystają z Firestore SDK. Dokumenty na nowych ścieżkach powstają przy parowaniu i publikacji z Drift. Dawne eksporty wycofano z kodu lokalnego. Stan produkcji podlega osobnej weryfikacji.
- Historia posiłków i aktywności używają wspólnych widoków oraz kontraktów odczytu Riverpod. Uprawnienia blokują akcje usuwania wpisów i retrospektywnego zapisu także wtedy, gdy adapter przekaże callback. Historia aktywności używa wspólnego przycisku najbliższych aktywności. Sesja Firestore pobiera po kursorze wyłącznie bieżący przekrój rodzajów rekordów aktywności. Ładowanie kolejnych stron na żądanie widoku jest osobnym krokiem.
- Wiadomości, konfiguracja, rozmowy i potwierdzenia korzystają z Firestore SDK. Z lokalnego kodu usunięto fallbacki czatu, obsługę starszego formatu dosłodzenia oraz eksporty `cleanupFamilyChatMessages` i `applyFamilyChatRetention`. Wdrożone funkcje wymagają wycofania po przełączeniu telefonów. Starsze dokumenty są do osobnego ręcznego usunięcia.
- Publiczny katalog produktów czyta przez SDK także przed logowaniem. Wyszukiwanie przechowuje aktywne wydanie w pamięci procesu i weryfikuje sumę kontrolną shardów. Wydanie, ranking, aliasy i kursory odpowiadają staremu protokołowi.
- Prośby o decyzję na telefonie i ścieżka dla zegarka odwołują się do potwierdzonego dokumentu posiłku w `families/{familyId}/entries/data/meals`. Kontroler i skrzynka używają tego samego providera rodzinnego Firestore. Reguły wymagają powiązania z aktualnym tokenem zmiany i generacją zgody.
- Home, Dzień i szczegóły mają wspólne komponenty i nadal różne kontenery podpinające dane Drift oraz Firestore. Nie wszystkie ekrany korzystają z jednego providera bazy. Sterowanie trwającym posiłkiem lub aktywnością wymaga uprawnień dziecka. Backend odrzuca nowe polecenia natychmiastowego startu aktywności od opiekuna, a zachowuje obsługę wcześniej zaakceptowanych poleceń.

Przy przejściu na nowe ścieżki zakładamy pustą bazę Firestore. Po utworzeniu rodziny i włączeniu udostępniania telefon dziecka rejestruje mirror. Nowa rejestracja zeruje lokalne potwierdzenia mirrora, więc Drift wysyła także wcześniej zsynchronizowane rekordy. Opiekun widzi je w miarę zapisu. Nie odtwarzamy starych nagłówków ani statusów planów z dokumentów Firestore.

## Lista wycofania według eksportu i miejsca użycia

Zestawienie eksportów i pozycji do wycofania rodzinnego backendu Firebase. Lista opisuje kod i nie potwierdza stanu wdrożeń. Linki w ostatniej kolumnie wskazują wywołania, implementacje triggerów lub aktualne odpowiedniki SDK dla funkcji historycznych. Wspólny widok może korzystać z innego źródła zależnie od roli.

Lokalny `dispatchFamilyNotification` zastępuje oba stare triggery FCM. Czat i decyzje posiłkowe korzystają wyłącznie z rejestracji SDK. Dawne callable rejestracji oraz odwołania rejestracji zostały usunięte z lokalnych eksportów, a klient zarządza slotami przez SDK. Przeliczenie TTL po zmianie ustawienia wykonuje aplikacja głównego opiekuna. Parowanie zachowuje transakcje członkostwa, jednorazowość kodu i prywatny indeks HMAC.

Przed wycofaniem eksportów na produkcji trzeba potwierdzić, że zaktualizowane telefony korzystają z nowych kolekcji, rejestrują tokeny FCM i otrzymują powiadomienia. Zestaw eksportów w repozytorium opisuje docelowy lokalny backend. Stan wdrożenia i zależności starszych klientów wymagają osobnego sprawdzenia przed przełączeniem.

### Powiązanie rodziny

| Eksport | Rola i powierzchnia | Kontekst | Kod |
|---|---|---|---|
| `createFamilyInviteV2` | Wspólny ekran rodziny, dziecko lub opiekun z prawem zapraszania | Tworzenie zaproszenia i kodu | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `requestFamilyJoinV2` | Wspólny ekran konfiguracji, kandydat przyjmujący zaproszenie | Dołączenie przez QR lub krótki kod | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `requestFamilyJoinByCode` | Wspólny ekran konfiguracji, kandydat | Eksport usunięty lokalnie. Krótki kod obsługuje `requestFamilyJoinV2`. | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `decideFamilyJoinV2` | Ekran rodziny, osoba uprawniona do zatwierdzenia | Zatwierdzenie lub odrzucenie kandydata | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `disconnectFamilyMemberV2` | Wspólny ekran rodziny, akcja według roli | Odłączenie siebie lub uprawnionego członka | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `finalizeFamilySetup` | Wspólny kreator konfiguracji | Zakończenie parowania | [firebase_family_repository.dart](../lib/common/family/firebase_family_repository.dart) |
| `getFamilyStatus` | Wspólna konfiguracja i nagłówek opiekuna | Eksport usunięty lokalnie. Odczyt przez Firestore SDK również w próbie parowania. | [family_pairing_android_probe.dart](../lib/debug/family_pairing_android_probe.dart), [firestore_family_status_reader.dart](../lib/common/family/firestore_family_status_reader.dart) |
| `projectFamilyMembershipStatus` | Serwer, wspólne widoki rodziny i skrzynka decyzji | Trigger zmian `families/{familyId}`; przelicza status członkostwa i widok decyzji dziecka | [index.cjs](../backend/family/index.cjs) |
| `projectFamilyInvitationStatus` | Serwer, wspólne widoki rodziny | Trigger zmian `pairingInvites/{inviteId}`; odświeża status członków i kandydata | [index.cjs](../backend/family/index.cjs) |

### Mirror i operacje opiekuna

| Eksport | Rola i powierzchnia | Kontekst | Kod |
|---|---|---|---|
| `registerFamilyMirror` | Dziecko, inicjalizacja udostępniania | Eksport i osobna rejestracja usunięte lokalnie. Parowanie zakłada źródło publikacji. | [family_service.cjs](../backend/family/common/family_service.cjs) |
| `publishFamilyMirror` | Dziecko, publisher i ścieżki w tle | Eksport usunięty lokalnie. Publisher zapisuje dokumenty przez Firestore SDK. | [firestore_typed_family_mirror_transport.dart](../lib/core/data_sources/firestore/firestore_typed_family_mirror_transport.dart) |
| `completeFamilyMealHeaderExport` | Dziecko, publisher | Eksport i projekcja usunięte. Historia obserwuje posiłki. | [firestore_family_meal_headers.dart](../lib/core/data_sources/firestore/firestore_family_meal_headers.dart) |
| `fetchFamilyMirror` | Opiekun, Historia i Katalog | Historyczny callable, aktualny czytnik odczytuje mirror przez SDK | [family_planning_session_provider.dart](../lib/common/family_sync/family_planning_session_provider.dart) |
| `fetchFamilyMirrorView` | Opiekun, Home i szczegóły ze wspólnymi komponentami | Historyczny odczyt widoku mirrora | [family_planning_session_provider.dart](../lib/common/family_sync/family_planning_session_provider.dart) |
| `fetchFamilyMealProgress` | Opiekun, wspólna karta posiłku | Historyczny odczyt postępu; dziecko czyta lokalny przebieg | [family_meal_history_reader.dart](../lib/common/family_sync/family_meal_history_reader.dart) |
| `fetchFamilyMealHeaders` | Opiekun, wspólna lista historii posiłków | Historyczna paginacja i uzupełnianie nagłówków | [family_meal_history_reader.dart](../lib/common/family_sync/family_meal_history_reader.dart) |
| `searchFamilyMirrorIngredients` | Opiekun, formularz ręczny, składniki do zdjęcia, porcje i dosłodzenie | Historyczna wyszukiwarka składników dziecka; aktualny czytnik używa SDK | [child_ingredient_search_repository.dart](../lib/common/family_sync/child_ingredient_search_repository.dart) |
| `submitFamilyPlan` | Opiekun, posiłki i aktywności | Eksport wycofany. Opiekun zapisuje dokument w kolekcji danego typu przez SDK. | [firestore_caregiver_domain_writes.dart](../lib/common/family_sync/firestore_caregiver_domain_writes.dart) |
| `claimFamilyPlan` | Dziecko, odbiór zapisu opiekuna | Eksport i osobna kolejka wycofane. Odbiornik sprawdza dokument i stosuje go w Drift. | [typed_caregiver_operation_receiver.dart](../lib/common/family_sync/typed_caregiver_operation_receiver.dart) |
| `fetchFamilyPlans` | Opiekun i dziecko | Eksport wycofany. Obie role odczytują rekordy właściwych typów przez SDK. | [family_planning_session_provider.dart](../lib/common/family_sync/family_planning_session_provider.dart) |
| `acknowledgeFamilyPlan` | Dziecko, synchronizacja | Eksport wycofany. ID nadane w Drift wraca do tego samego dokumentu. | [typed_caregiver_operation_receiver.dart](../lib/common/family_sync/typed_caregiver_operation_receiver.dart) |

### Czat i dosłodzenie

| Eksport | Rola i powierzchnia | Kontekst | Kod |
|---|---|---|---|
| `getFamilyChatConfig` | **Usunięty lokalnie** | Wycofanie wdrożonej funkcji po uzupełnieniu profili i odbiorze nowych klientów | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [family_chat_background.dart](../lib/features/family_chat/application/family_chat_background.dart) |
| `configureFamilyChat` | Wspólne ustawienia czatu | Preferencje konta i zasady rodziny według roli | [family_chat_settings_controller.dart](../lib/features/family_chat/application/controllers/family_chat_settings_controller.dart) |
| `clearFamilyChatHistory` | Wspólny czat | Czyszczenie widoku historii użytkownika | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `reserveFamilyChatOperations` | Wspólna sesja i tło czatu | Rezerwacja ID do ponowień wysyłki | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [family_chat_background.dart](../lib/features/family_chat/application/family_chat_background.dart) |
| `sendFamilyChatMessage` | Wspólna sesja i tło czatu | Starsze operacje i prośby o dosłodzenie w starym formacie. Nowe używają SDK. | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [family_chat_background.dart](../lib/features/family_chat/application/family_chat_background.dart) |
| `fetchFamilyChatMessages` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Indeks stron i metadane; treść może być pobierana osobno przez SDK | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `fetchFamilyChatConversations` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Rozmowy, uczestnicy i liczniki | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `fetchFamilyChatMessageStates` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Statusy wiadomości, odczyt i stan prośby | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [family_chat_background.dart](../lib/features/family_chat/application/family_chat_background.dart), [family_chat_notifications_runtime.dart](../lib/features/family_chat/notifications/family_chat_notifications_runtime.dart) |
| `acknowledgeFamilyChatMessage` | Historyczny wariant wspólnego czatu | Pojedyncze potwierdzenie; tylko wpis w klienckiej liście transportu | [authenticated_callable_transport.dart](../lib/common/backend/authenticated_callable_transport.dart) |
| `acknowledgeFamilyChatMessages` | Wspólna sesja i tło; ścieżka dosłodzenia | Potwierdzenia dostarczenia i odczytu paczką | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [family_chat_background.dart](../lib/features/family_chat/application/family_chat_background.dart), [family_chat_consumption_action.dart](../lib/features/family_chat/application/use_cases/family_chat_consumption_action.dart) |
| `fetchFamilyChatShortcuts` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Odczyt skrótów; SDK obsługuje gotowy zakres | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `saveFamilyChatShortcuts` | Wspólny edytor skrótów | Zapis pytań lub odpowiedzi według uprawnień | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `orderFamilyChatShortcuts` | Wspólny edytor skrótów | Kolejność skrótów użytkownika | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart) |
| `claimFamilyChatTreatment` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Przejęcie prośby w starym formacie. Nowe używają rezerwacji SDK. | [confirm_family_treatment.dart](../lib/features/family_chat/application/use_cases/confirm_family_treatment.dart) |
| `completeFamilyChatTreatment` | Eksport usunięty lokalnie. Obecna ścieżka korzysta z Firestore SDK. | Potwierdzenie starej prośby po lokalnym zapisie. Nowe rozlicza SDK. | [family_chat_session.dart](../lib/features/family_chat/application/controllers/family_chat_session.dart), [confirm_family_treatment.dart](../lib/features/family_chat/application/use_cases/confirm_family_treatment.dart) |
| `cleanupFamilyChatMessages` | Usunięty lokalnie | Zastąpiony przez TTL i jednorazowe sprzątanie po zmianie ustawienia. Wycofanie funkcji i harmonogramu produkcyjnego jest osobnym krokiem. | [chat_retention.cjs](../backend/family/common/chat_retention.cjs), [firestore.indexes.json](../backend/family/firestore.indexes.json) |

### Decyzje i FCM

| Eksport | Rola i powierzchnia | Kontekst | Kod |
|---|---|---|---|
| `mealDecision` | Wspólny przepływ decyzji, role poniżej | Eksport usunięty lokalnie, funkcja nadal wdrożona | [scheduled_caregiver_meal_decision.dart](../lib/foreground/task/tasks/meal_monitor_task/helpers/scheduled_caregiver_meal_decision.dart), [meal_decision_remote_controller.dart](../lib/common/meal_advisor/remote/meal_decision_remote_controller.dart) |
| `registerFamilyChatNotifications`, `revokeFamilyChatNotifications`, `registerMealDecisionNotifications` | Usunięte z lokalnych eksportów | Klient zarządza rejestracją przez Firestore SDK. Dispatcher wybiera odbiorców z aktualnych slotów SDK. |
| `dispatchFamilyChatNotification`, `dispatchMealDecisionNotification` | **Usunięte lokalnie** | Stare triggery. Produkcja wymaga osobnego przełączenia po aktualizacji klientów i rozliczeniu oczekujących zdarzeń. |
| `dispatchFamilyNotification` | Serwer, czat, dosłodzenie, decyzje i prośby o dołączenie | Wspólny trigger `familyNotificationEvents/{eventId}`. Odbiorcy są weryfikowani na podstawie dokumentu źródłowego. Prośba o dołączenie korzysta z aktualnej rejestracji SDK zarządzającego opiekuna. | [family_notification_events.cjs](../backend/family/common/family_notification_events.cjs) |

### Katalog produktów

`searchIngredients` i `getCatalogIngredient` usunięto z kodu i konfiguracji wdrożeniowej. Wspólny widok katalogu czyta dane przez [repozytorium Firestore SDK](../lib/common/ingredient_catalog/firebase_ingredient_catalog_repository.dart).

### Akcje w callable `mealDecision`

Ręczne i zaplanowane prośby tworzą przez SDK jeden dokument `families/{familyId}/requests/{requestId}` dla wszystkich włączonych opiekunów przy aktywnym czacie i potwierdzonej rewizji posiłku. Przejęcie, przekazanie i konfiguracja opiekuna również korzystają z SDK. Aplikacja czyta i obsługuje wyłącznie dokumenty SDK. Eksport został usunięty z lokalnego backendu. Starsze dokumenty pozostają w Firestore poza skrzynką aplikacji. Wdrożoną funkcję usuniemy osobno po aktualizacji aplikacji.

| Akcja | Rola i kontekst |
|---|---|
| `configure` | Dziecko, ustawienia przekazywania decyzji |
| `create` | Dziecko, formularz posiłku lub monitor zaplanowanego posiłku w foreground |
| `fetch` | Obie role, skrzynka decyzji; dziecko również sprawdza ją z monitora |
| `claim`, `heartbeat`, `decline`, `delegate`, `respond` | Opiekun, przejęcie, obecność w edytorze, odrzucenie, przekazanie i odpowiedź |
| `prepareAcceptance`, `abortAcceptance`, `acknowledge`, `expire` | Dziecko, przyjęcie i rozliczenie odpowiedzi, przerwanie albo wygaśnięcie |

### Wspólne providery

Firestore pełni różne role zależnie od modułu. U opiekuna jest głównym źródłem danych rodzinnych i miejscem zapisu dozwolonych operacji. U dziecka jest celem mirrora danych domenowych, a Drift jest główną bazą tych danych. W czacie Firestore jest głównym źródłem dla obu telefonów. Cache SDK może być lokalny fizycznie i nadal należy do adaptera Firestore.

Proponowane nazwy to `firestoreProvider` dla klienta SDK oraz `driftDatabaseProvider` dla lokalnej bazy. Provider domenowy wybiera adapter dla roli i modułu. W `MirroredDatabase` nazwy `primary` i `replica` opisują kierunek synchronizacji. Sama nazwa `local` użyta w kontrolerze opiekuna mogłaby sugerować bazę na telefonie i nie powinna znaczyć „domyślne źródło”.

## Mapa ścieżek Firestore

### Rodzina i parowanie

| Ścieżka | Zawartość |
|---|---|
| `users/{uid}/family/current` | Powiązanie konta Firebase Auth z rodziną i rolą. Odczyt aplikacji, reguł i dispatchera. |
| `familyAccounts/{uid}` | Indeks przejściowy dla dotychczasowych funkcji. V2 zapisuje i usuwa oba wpisy razem. |
| `families/{familyId}` | `childUid`, `memberUids` i `managerUids`. Tutaj jest relacja dziecka z opiekunami. |
| `families/{familyId}/members/{uid}` | Rola i członkostwo w danej rodzinie, w tym dane potrzebne do wyznaczenia epoki członkostwa. |
| `pairingInvites/{inviteId}` | Zaproszenie, role, termin ważności, kandydat i stan zatwierdzenia. |
| `pairingCodeIndex/{digest}` | Serwerowy indeks skrótu kodu parowania wskazujący zaproszenie. |
| `familyJoinRequests/{uid}` | Bieżąca prośba o dołączenie wskazująca zaproszenie kandydata. |
| `familyStatusViews/{uid}` | Dawna projekcja. Bieżąca aplikacja składa stan rodziny z dokumentów członkostwa i zaproszeń. |

### Czat, dosładzanie i decyzje

| Ścieżka | Zawartość |
|---|---|
| `families/{familyId}/chat/{conversationId}/messages/{messageId}` | Wiadomości, potwierdzenia i odnośniki do próśb. `conversationId` to `family` albo UID opiekuna. |
| `families/{familyId}/chatInboxes/{inboxKey}` | Sygnał potwierdzenia. `inboxKey` uwzględnia konto oraz epokę członkostwa. |
| `families/{familyId}/privateChatCleanup/{inboxKey}` i `…/privateChatMessageRefs/{messageId}` | Zlecenie sprzątania zakończonej epoki i odnośniki do prywatnych wiadomości. |
| `familyChatTreatmentClaims/{claimId}` | Przejęcie prośby o dosłodzenie i rozliczenie zapisu dziecka. |
| `familyChatNotificationJobs/{jobId}` | Kolejka FCM czatu i próśb o dosłodzenie. |
| `families/{familyId}/requests/{requestId}` | Bieżąca skrzynka decyzji i próśb o dosłodzenie. Zastąpiła projekcję `decisionViews` i znacznik `sdkViews/decisionInbox`. |
| `familyMealDecisionSignals/{uid}`, `familyMealDecisionNotifications/{jobId}` | Sygnał aktualizacji skrzynki i kolejka wysyłki FCM. |

### Dane dziecka

| Ścieżka | Zawartość |
|---|---|
| `families/{familyId}/mirror/source` | Bieżące źródło publikacji dziecka. |
| `families/{familyId}/entries/data/{kind}/{mirrorId}` | Rekordy i operacje w podkolekcjach poszczególnych typów. |
| `families/{familyId}/typedMirrorControls/{sourceId}`, `…/typedMirrorDeleteProofs/{sourceId}` | Zgoda na publikację, przydział wykonawcy i potwierdzenie fizycznego usuwania. |
| `families/{familyId}/childMealRestores/{childUid}/generations/{generationId}` | Oddzielna ścieżka eksportu i odtwarzania danych posiłkowych. |
