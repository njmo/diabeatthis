# Zadanie: inwentaryzacja i migracja flag synchronizacji Drift

Powiązany [plan mirrora](typed-mirror-migration-plan.md). Zakres obejmuje schemat, automatyczne skutki zapisu, oznaczanie zmian do wysłania i potwierdzanie ich. Spis pochodzi ze źródeł schematu, DAO i instalatorów SQL. Wykaz tabel na działającej bazie ma zostać zweryfikowany testem świeżej instalacji i aktualizacji.

## Gdzie i kiedy powstają zmiany

| Obszar | Obecna ścieżka | Skutek do zachowania |
|---|---|---|
| Historia posiłku | `MealDao.writeMeal` i ścieżka zmiany statusu porównują stan i dopisują `meal_status_history`. Osobna ścieżka koryguje czas. | Nowy status i historia w jednej transakcji. No-op bez duplikatu, korekta historycznego czasu, zachowanie oryginalnych wpisów w restore. |
| Historia składnika | `IngredientDao` przy zmianie wartości odżywczych dopisuje poprzednie wartości do `ingredient_status_history`. | Historia z wartościami sprzed zmiany, bez wpisu przy zwykłej edycji niezwiązanej z odżywianiem. |
| Pochodzenie składnika | `IngredientDao.add` dopisuje lokalne `ingredient_origin`. Import katalogowy ma osobny zapis pochodzenia. | Pochodzenie razem ze składnikiem, z kluczem istniejącego składnika i zachowaniem pochodzenia katalogowego. |
| Składniki i porcje posiłku | `MealIngredientsDao.add` może zapisać bieżący przelicznik porcji. `PortionDao` aktualizuje dane porcji i powiązania. | Zmiana przelicznika, skasowanie powiązania składowego oraz `SET NULL` przy skasowaniu porcji. |
| Snapshot posiłku | `MealSnapshotController` zapisuje snapshot postępu przez `MealDao.saveSnapshot`. DAO ma też aktualizację danych odżywczych snapshotu. | Automatyczny lub jawny zapis snapshotu ustawia `is_synced = 0` i własny token przez wspólne przechwytywanie na tabeli. Kaskada rejestruje usunięcie. ACK nie uruchamia tworzenia ani ponownej wysyłki snapshotu. |
| Aktywność i harmonogram | `ActivityDao` zapisuje i zamyka wpisy. `ActivityScheduleService` generuje wystąpienia, zapisuje wyjątki, zmienia wystąpienia przy przesunięciu i wiąże log. | Rozróżnić eksportowane wystąpienia, harmonogramy, przesunięcia i logi od lokalnych wyjątków. Rozliczyć kaskady oraz `SET NULL` po usunięciu logu. |
| Dosłodzenia | Tworzenie posiłku typu `lowTreatment`, zapis kontekstu, handoff i aktualizacja szybkich pozycji mają osobne wejścia. | Oddzielić wystawiane dane domenowe od prywatnego stanu handoff i walidować referencje do posiłku, logu i porcji po zmianie relacji. |
| Foreground, plany i restore | Foreground i zastosowanie planów używają lokalnego Drift, w tym DAO i własnych transakcji. Restore odtwarza istniejące wiersze i identyfikatory. | Jeden mechanizm oznaczania niezależny od tego, czy mutacja przyszła z UI, foreground, SQL, triggera domenowego czy transakcji planu. Restore nie produkuje drugiego kompletu historii. |
| Aktualny mirror | `install_family_mirror_schema.dart` instaluje `AFTER INSERT/UPDATE/DELETE` dla listy eksportu. Triggery tworzą outbox, uwzględniają kaskady, aktualizacje eksportowanych pól i pierwszy eksport. | Nowe przechwytywanie porównać z obecnymi triggerami przez cały okres migracji. |

`DatabaseImpl.beforeOpen` usuwa stare triggery domenowe, m.in. `meal_status_changed`, `ingredient_nutrition_changed`, `meal_ingredients_capture_portion` i triggery `*_marks_unsynced`. Historia i inne wymienione efekty z DAO są obecnie wykonywane w Dart. Jeśli wybrany efekt wróci do triggera, zmiana musi przenieść jego odpowiedzialność z DAO, tak aby w każdej wersji istniał jeden autor danego efektu.

## Co dziś ustawia i odczytuje `is_synced`

- Schemat definiuje zapytania `markMealsAsSynced`, `markPortionsAsSynced` i `markMealAdvisorResultAsSynced`, które ustawiają flagę na 1. Wyszukiwanie kodu źródłowego poza generacją nie znalazło ich wywołań. To istniejące zapytania Drift, a nie callbacki widoku ani potwierdzenia Firestore.
- Wiele metod DAO przypisuje `isSynced: false` przy aktualizacji, a tabele z flagą zwykle startują od zera. Brakuje wspólnego przepływu, który obejmuje też zapis automatyczny i kaskadę.
- Aktywny mirror przy ACK ustawia `family_sync_outbox.acknowledged_revision` w `FamilyMirrorOutbox.acknowledge`. Nie ustawia `is_synced = 1` w tabelach domenowych. Test outboxa celowo sprawdza tę niezależność.
- Lokalne szczegóły posiłku i aktywności pokazują wartość `isSynced` z modelu. Zdalne szczegóły aktywności tworzą model z `isSynced: true`, a panel synchronizacji opiekuna korzysta ze stanu odczytu. To prezentacja. Ustawienie flagi na 1 ma należeć do warunkowego rozliczenia ACK w warstwie danych. Kontrolery i widoki mają odczytywać wynik.

## Macierz schematu deklaratywnego

Kolumna „Mirror” oznacza obecną listę `familyMirrorIntegrations`. Dla każdej tabeli wymagamy obu flag po migracji, a publikację włączamy tylko według tej listy.

| Tabela | Dziś `is_synced` | Dziś `is_deleted` | Mirror |
|---|---|---|---|
| `accepted_day_ai` | nie | nie | nie |
| `accepted_day_summary` | nie | nie | nie |
| `accepted_meal_ai` | nie | nie | nie |
| `activity` | tak | nie | tak |
| `activity_log` | tak | nie | tak |
| `activity_occurrence` | nie | nie | tak |
| `activity_occurrence_reschedule` | nie | nie | tak |
| `activity_schedule` | nie | nie | tak |
| `activity_schedule_exception` | nie | nie | nie |
| `bolus_wizard` | nie | nie | nie |
| `correction_bolus` | nie | nie | nie |
| `device_status` | nie | nie | nie |
| `extended_carb` | nie | nie | nie |
| `family_meal_decision_receipts` | nie | nie | nie |
| `glucose_reading` | nie | nie | nie |
| `ingredient` | tak | nie | tak |
| `ingredient_origin` | nie | nie | tak |
| `ingredient_portions` | tak | nie | tak |
| `ingredient_status_history` | nie | nie | tak |
| `low_treatment_context` | tak | nie | nie |
| `low_treatment_handoff` | nie | nie | nie |
| `low_treatment_review` | nie | nie | nie |
| `low_treatment_upload` | nie | nie | nie |
| `manual_bolus` | nie | nie | nie |
| `meal` | tak | nie | tak |
| `meal_advisor_result` | tak | nie | nie |
| `meal_ingredients` | tak | nie | tak |
| `meal_snapshot` | tak | nie | tak |
| `meal_status_history` | nie | nie | tak |
| `meal_template` | tak | nie | tak |
| `meal_template_ingredients` | tak | nie | tak |
| `meal_wizard_link` | nie | nie | nie |
| `portion` | tak | nie | tak |
| `quick_low_treatment_item` | tak | nie | tak |
| `stress_event` | nie | nie | nie |
| `temp_target_operation` | nie | nie | nie |
| `temporary_target` | nie | nie | nie |
| `treat` | nie | nie | nie |

Osobno zweryfikować tabele instalowane przez SQL poza deklaracjami: `family_sync_identity`, `family_sync_outbox`, `family_sync_runtime`, `family_sync_header_completion`, `family_plan_journal`, `family_cloud_connection`, `family_plan_submissions`, `family_workflow_lock`, `family_plan_notification_cancellations`, `family_treatment_journal` oraz `scheduled_meal_decision`. Jeśli nadal należą do bazy po migracji, wymóg schematu dotyczy także ich. `queued_remote_writes` należy do opcjonalnej kolejki SQLite adaptera, poza aktualnym schematem Drift aplikacji. `sqlite_sequence` to tabela systemowa SQLite.

### Osobne bazy i tabele poza macierzą

Wymóg flag dotyczy również oddzielnych baz Drift. `FamilyChatDatabase` tworzy `chat_metadata`, `chat_messages`, `chat_tickets`, `chat_outbox`, `chat_actions`, `chat_drafts`, `chat_notifications` i `chat_local_reads`. `SqliteChatGuardFence` tworzy `chat_guard`, `chat_settings_revocations` i `chat_registration`. Te bazy startują od zera przy przełączeniu. Nie testujemy aktualizacji ich starych plików. Dodanie flag nie włącza eksportu czatu ani jego metadanych przez mirror encji.

Z tabel instalowanych przez SQL `family_workflow_lock` jest obecnie eksportowana jako `workflowLocks`. Zapisy z `FamilyWorkflowGuard.record` trzeba objąć przechwytywaniem i sprawdzić w teście działania blokad, także przy zapisie bezpośrednio przez SQL.

### Dodatkowe kryteria dla snapshotów i odtwarzania

- `MealDao.saveSnapshot` używa upsertu po `(meal_id, snapshot_type)`. Ponowny zapis snapshotu `planned` lub `consumed` zachowuje istniejące ID, przy zmianie treści nadaje nowy token i nie tworzy drugiego wiersza. Test obejmuje zatwierdzenie i rollback transakcji oraz brak ponownego oznaczenia przy samym ACK.
- Zachować obecne granice transakcji. Niektóre ścieżki zapisują snapshot i status razem, inne zapisują je w oddzielnych transakcjach. Jeśli snapshot powstaje osobno, jego własny commit wystarcza, by mirror go wykrył.
- Testujemy odtwarzanie kopii utworzonej przez nową wersję. Stare formaty kopii są poza zakresem. Aktualizacja lokalnego pliku Drift nadal zachowuje dane dziecka, które posłużą do pierwszego eksportu do pustego Firestore. Stan potwierdzeń starego mirrora nie jest importowany do nowego zakresu.

## Zakres implementacji i odbiór

1. Dodać brakujące fizyczne kolumny w migracji istniejącej bazy i w schemacie świeżej instalacji. Przejrzeć starsze wartości, domyślne stany dla tabel lokalnych i ścieżki restore. Stara wartość flagi nie dowodzi wcześniejszego ACK Firestore.
2. Dla typów eksportowanych rejestrować w tej samej transakcji każde utworzenie, zmianę eksportowanej treści i usunięcie, również wynik innego triggera lub FK. Ustawiać `is_synced = 0` i nowy lokalny token. Sam zapis potwierdzenia ani zaimportowanie potwierdzonej repliki nie rejestruje kolejnej zmiany do wysyłki.
3. Fizyczny `DELETE` zachowuje działanie FK. Przechwycić klucze rekordów usuniętych w kaskadzie w trwałym śladzie z `is_deleted = 1` i `is_synced = 0`, a wiersze zmienione przez `SET NULL` oznaczyć jako zwykłe zmiany. Przy `RESTRICT` lub rollbacku trwałe skutki muszą się cofnąć razem z zapisem. Samo ustawienie flagi w wierszu wymaga osobnej obsługi FK, jeśli wybrano soft delete.
4. Po potwierdzeniu serwera ustawić `is_synced = 1` w żywym wierszu lub śladzie usunięcia tylko dla bieżącego tokenu i tego samego zakresu oraz generacji. Pokazać właściwy stan w szczegółach posiłku i aktywności. UI nie zapisuje potwierdzenia.
5. Test na prawdziwym SQLite sprawdza obie kolumny po otwarciu świeżych baz aplikacji oraz po aktualizacji zachowywanego Drift dziecka, historię i snapshoty, kaskady, `SET NULL`, `RESTRICT`, obcy zapis z foreground, trigger zmieniający eksportowaną tabelę, starą odpowiedź w trakcie edycji, odtworzenie po restarcie oraz brak pętli ACK. Osobno porównać klucze i treści wszystkich skutków obecnego i nowego przechwytywania przed usunięciem starego outboxa.
