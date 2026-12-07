# Synchronizacja rodzinna w serwisie foreground: collector i task

Plan refaktoru po usunięciu pollingu Firestore (#9). Kontekst przepływu danych: [typed-mirror-migration-plan.md](typed-mirror-migration-plan.md).

## Problem

Serwis foreground ma dwa mechanizmy:

- **collectory** (`lib/foreground/collector/`) przyjmują dane z zewnątrz i emitują zdarzenia (np. `GlucoseCollector` → `DataAvailableEvent`);
- **taski** (`lib/foreground/task/tasks/`) to workflowy, które reagują na zdarzenia i czekają przez `RuntimeContext` (np. `LowTreatmentHandoffTask`).

Synchronizacja rodzinna nie korzysta z żadnego z nich. `TypedFamilyMirrorUiRuntime` to provider Riverpod, który `MyTaskHandler._startTypedFamilyMirror()` uruchamia obok collectorów i tasków. Runtime ma własny cykl życia, własne timery (ponawianie, polling UI) i własne listenery Firestore. Dlatego potrzebny był osobny `FamilyMirrorWakeTask`, który przekazuje do niego rytm AAPS. Z tego samego powodu wcześniej powstał 15-sekundowy timer, który rozładowywał baterię.

## Cel

- Wejście z Firestore jest **collectorem**: listenery operacji opiekuna i członkostwa w rodzinie, odtwarzanie po błędzie, emitowanie zdarzeń.
- Odbiór, zapis i wysyłka są **taskiem**, który reaguje na zdarzenia collectora, rytm AAPS, otwarcie aplikacji i zmiany w SQLite, a ponawia przez `wallClockWaitUntilHandle`.
- Serwis nie ma żadnych timerów poza mechanizmem runtime'u. `FamilyMirrorWakeTask` i timery w `TypedFamilyMirrorUiRuntime` znikają z Androida.
- Zachowanie z #9 pozostaje bez zmian. Brak pollingu, backoff 30 s → 30 min, natychmiastowa obsługa zdarzeń z serwera i otwarcia aplikacji, limity aktywacji i reconcile.

## Gdzie co działa dzisiaj

| platforma | kto uruchamia synchronizację | uwagi |
|---|---|---|
| Android | tylko serwis foreground (`typedMirrorForegroundEnabled`) | kontener UI dostaje `null` z `typedFamilyMirrorUiPublisherProvider` |
| iOS | runtime w kontenerze UI, tylko przy otwartej aplikacji | brak serwisu foreground |

Refaktor dotyczy Androida. iOS dalej potrzebuje wariantu w UI, więc logika decyzji musi trafić do zwykłych klas, z których skorzystają oba warianty: task na Androidzie i obecny runtime na iOS.

## Docelowy podział

```text
Firestore ──► FamilyOperationsCollector ──► CaregiverOperationsChanged ──┐
  (operacje opiekuna, członkostwo)          FamilyMembershipChanged ─────┤
                                                                         ▼
AAPS ──────► collectory glukozy/stanu ─────► DataAvailableEvent ───► FamilyMirrorTask
UI ────────► app_event_handler ────────────► FamilyMirrorAppOpened ─┤   ├─ reconcile / aktywacja
SQLite ────► (watch tabel mirrora) ────────► sygnał family_mirror ──┘   ├─ odbiór operacji
                                                                        ├─ wysyłka z kolejki
                                                                        └─ backoff (wallClockWait)
```

### `FamilyOperationsCollector` (nowy, `lib/foreground/collector/`)
- Gdy scope rodziny jest dostępny, subskrybuje `watchPendingOperations` dla 6 rodzajów operacji i dokument członkostwa (`familyMembershipPath`).
- Trzyma ostatnią stronę operacji ze snapshotu. To dzisiejszy `WatchedCaregiverOperationInbox`, który trafia tutaj albo do wspólnego rdzenia.
- Emituje:
  - `CaregiverOperationsChanged(scope)` po każdym snapshocie z serwera;
  - `FamilyMembershipChanged(familyId)` przy zmianie członkostwa.
- Po `onError` / `onDone` odtwarza subskrypcję z backoffem. Czeka przez `CollectorContext.durationWait`, nie przez `Timer`.
- Scope dostaje od taska, np. przez provider w kontenerze serwisu albo sygnał. Collector nie decyduje o zgodzie ani o wykonawcy.

### `FamilyMirrorTask` (nowy, `lib/foreground/task/tasks/`)
- Pętla na `withWaitScope`: czeka na najbliższe z:
  - zdarzeń z collectora,
  - `DataAvailableEvent` (rytm AAPS, najwyżej co 4 min),
  - `FamilyMirrorAppOpened`,
  - sygnału zmian w tabelach mirrora,
  - terminu ponowienia (`wallClockWaitUntilHandle`).
- Jeden przebieg robi to, co dziś `TypedFamilyMirrorUiRuntime._flush`: reconcile zgody i aktywację, odczyt scope, odbiór, gdy jest należny, i wysyłkę.
- Stan `receiveDue`, backoff, limit aktywacji i zapamiętany brak grantu żyje w tasku albo we wspólnym rdzeniu, a nie w domknięciach providera.
- Serializację przebiegów zapewnia sama pętla taska, więc znikają `_running` i `_wakePending`.

### Wspólny rdzeń (wydzielony z `typed_family_mirror_ui_provider.dart` / `_runtime.dart`)
- Logika reconcile zgody i aktywacji (dziś domknięcie `reconcileConsent` w providerze), `readScope` z kontrolą wykonawcy i `permitted()`.
- Polityka ponawiania: backoff, `receiveDue`, limity i reset przy otwarciu aplikacji, jako czyste funkcje albo klasa bez timerów, testowane z kontrolowanym zegarem.
- Korzysta z niego `FamilyMirrorTask` (Android) i `TypedFamilyMirrorUiRuntime` (iOS, timery zostają tylko tam).

## Czego nie wolno zgubić

- **Wykonawca (executor fencing).** Przydział w `typed_family_mirror_executor` i `permitted()` przed każdym zapisem. Na Androidzie wykonawcą jest tylko serwis, ale kontrola zostaje: przejęcie po restarcie serwisu i stara instancja kończąca zapis.
- **Zgoda i konto.** Każda operacja i każdy zapis sprawdza `consentRevision`, `sourceId`, `familyId` i bieżące konto. Zmiana konta albo zgody w trakcie przebiegu przerywa go, tak jak dziś generation / `stillVisible()`.
- **Serwerowa autoryzacja każdej operacji opiekuna** (`authorize`) przed zapisem w Drift, a potem `bind`.
- **Zachowanie z #9:**
  - lista operacji ze snapshotu bez limitu;
  - odbiór przerwany odmową uprawnienia zostaje należny;
  - lokalne wybudzenia czekają na backoff, a zdarzenia z serwera nie;
  - aktywacja najwyżej co 15 min;
  - brak grantu zapamiętany do zmiany członkostwa, konta albo otwarcia aplikacji.
- **Zmiany z innego połączenia SQLite** (UI zapisuje, serwis wysyła). Dziś łapią je sygnał `family-mirror-sync` z UI i rytm AAPS. Task musi obsłużyć oba.

## Kolejność wdrożenia

1. **Wydzielić rdzeń** bez zmiany zachowania. Przenieść reconcile, aktywację i politykę ponawiania do klas testowanych osobno. `TypedFamilyMirrorUiRuntime` z nich korzysta. Istniejące testy runtime'u muszą przejść bez zmian.
2. **Dodać `FamilyOperationsCollector`** z testami: snapshot → zdarzenie, odtworzenie po błędzie i po `onDone`, zmiana scope, brak `Timer`.
3. **Dodać `FamilyMirrorTask`** na Androidzie i w `MyTaskHandler` zastąpić `_startTypedFamilyMirror()`, `FamilyMirrorWakeTask` oraz obsługę `family-mirror-*` w `onReceiveData` zdarzeniami do taska. Testy w stylu `test/foreground/tasks/*` (fake clock, `WorkflowScheduler`).
4. **Usunąć z Androida** ścieżkę providera `typedFamilyMirrorUiRuntimeProvider` w kontenerze serwisu. iOS zostaje na runtime w UI.
5. **Weryfikacja na urządzeniu:**
   - para emulatorów opiekun + dziecko (`device-ctl start all`): operacja opiekuna dociera bez otwierania aplikacji dziecka, wysyłka po zmianie u dziecka, powrót po trybie samolotowym;
   - `dumpsys batterystats` porównany z #9.

## Ryzyka i decyzje otwarte

- **Jak przekazać scope collectorowi.** Do wyboru provider w kontenerze serwisu (task ustawia, collector obserwuje) albo zdarzenie od taska. Prościej provider, ale collector staje się wtedy zależny od decyzji taska.
- **Gdzie trzymać stronę operacji ze snapshotu.** Może być w collectorze (zdarzenie niesie dane) albo we wspólnym inboxie (zdarzenie tylko budzi). Niesienie danych w zdarzeniu upraszcza testy, ale `EventInbox` trzyma zdarzenia w pamięci do odczytu, więc przy dużych stronach lepiej budzić.
- **Restart serwisu w trakcie odbioru.** Dziś chroni to idempotentny `bind` i przydział wykonawcy. Trzeba utrzymać test „przerwanie między zapisem w Drift a `bind`”.
- **Rozjazd z iOS.** Dwa hosty tej samej logiki. Rdzeń musi być jedynym miejscem decyzji, żeby poprawki nie trzeba było robić dwa razy.
- Refaktor wymaga osobnego review (Terra High) przed merge'em, bo dotyka zgody, wykonawcy i zmiany konta.
