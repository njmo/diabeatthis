# Plan wspólnego interfejsu dziecka i opiekuna

## Kontrakt

Obie role korzystają z tych samych ekranów i tych samych typów danych. Riverpod wybiera implementację przy składaniu zależności aplikacji. Dziecko czyta z Drift, a jego zmiany trafiają do mirrora. Opiekun obserwuje dane przez Firestore SDK w zakresie wybranego dziecka. Stan wczytywania, dostępność akcji dla konkretnego wpisu oraz uprawnienia statyczne mają osobne źródła. Firestore Rules i walidacja operacji chronią zapis niezależnie od widoczności przycisków.

| Operacja | Dziecko | Opiekun |
|---|---|---|
| Odczyt dnia, historii, biblioteki i szczegółów | Dane lokalne | Dane wybranego dziecka |
| Utworzenie posiłku lub planu | Tak | Tak, z datą i opcjonalną godziną |
| Edycja, usunięcie lub wsteczny zapis posiłku | Tak | Brak w aktualnej roli |
| Rozpoczęcie, „Jem”, „Zjadłem”, przerwanie przez X, dodanie porcji w trakcie | Tak, `canControlMeal` | Brak |
| Otwarcie kalkulatora i wykonanie lokalnej akcji bolusowej | Na telefonie dziecka | Odczyt i odpowiedź w ramach prośby o decyzję |
| Dodanie składnika do katalogu | Tak | Tak, z ID nadanym przez telefon dziecka |
| Edycja i usuwanie składnika w katalogu | Tak | Odczyt |
| Dosłodzenie | Rejestracja lub obsługa prośby | Wysłanie prośby |
| Tworzenie i edycja definicji aktywności | Tak | Tak w aktualnej ścieżce rodzinnej |
| Zaplanowanie aktywności, utworzenie harmonogramu, dodanie historycznego wpisu | Tak | Tak według aktualnych operacji rodzinnych |
| Start i zakończenie trwającej sesji | Kontrola lokalna | Tworzenie planu. Start i zakończenie pozostają po stronie telefonu dziecka |
| Decyzja posiłkowa | Wysłanie prośby i przyjęcie odpowiedzi | Przejęcie, odpowiedź i przekazanie w ramach dostępu i stanu prośby |

Opiekun zapisuje plan, np. WF o 15:00. Gdy nadejdzie 15:00, telefon dziecka realizuje plan i aktualizuje stan, który opiekun zobaczy przez Firestore. Zapis planu przez opiekuna nie rozpoczyna sesji. Obecny rejestr obsługuje też zdalne polecenie `startActivity`, które telefon dziecka może wykonać po odbiorze i sprawdzeniu ważności. Trzeba przełączyć nowe klienty opiekuna na zapis planu. Obsługę poleceń już zakolejkowanych i starszych wersji klienta należy objąć testem zgodności przed usunięciem starej ścieżki.

## Kolejność prac

1. **Kontrakty i akcje.** Użyć wspólnego modelu stanu kolekcji i szczegółów. Zacząć od istniejących kontraktów historii posiłku, katalogu i planowania. Sprawdzić rejestr operacji rodzinnych względem statycznych uprawnień. Wydzielić odczyt, zapis nowego rekordu, edycję i bieżące sterowanie. Obecność callbacku opisuje dostępność akcji w danym stanie, a rola określa prawo do jej wykonania.
2. **Historia i biblioteka.** Scalić cztery ścieżki `CollectionContent` i `FamilyCollectionsBody` we wspólne ekrany i przenieść adaptery danych pod providery. Zachować paginację, filtry, wejścia w szczegóły, retry, stany oczekujących zapisów i zakres rodziny. Rozdzielić wybór składnika w formularzu od zapisu nowego składnika w katalogu. Udostępnić ten sam widok nadchodzących aktywności.
3. **Home.** Przenieść model danych `FamilyPlanningPage` i lokalne providery do wspólnego modelu pulpitu. Złożyć w jednym miejscu karty stanu, plan i posiłek w toku. Zachować lokalne integracje oraz akcje dotyczące zdalnej decyzji. Usunąć zbiorcze `allowLocalActions` po pokryciu każdej z używających go akcji sprawdzeniem odpowiedniego uprawnienia.
4. **Dzień i szczegóły.** Zastąpić `TodayPage` i `CaregiverDayView` wspólnym ekranem, korzystając z istniejącego selektora daty. Przenieść do wspólnych tras szczegóły posiłku, aktywności, wpisu i składnika. Rozdzielić prawa do podglądu i zapisu. Zachować zmianę daty, stany błędu, przełączenie dziecka i ochronę przed akcją na rekordzie z nieaktualnego zakresu.
5. **Usunięcie pozostałości.** Usunąć stare kontenery i zbędne adaptery po przełączeniu wszystkich wejść, także z powiadomień, czatu i głębokich linków. Przeszukać ustawienia, karty statusu i FAB po `ApplicationDeviceMode.caregiver`, `allowLocalActions` i `readOnly`. Wybór bazy, mirror, FCM i lokalne integracje nadal należą do konfiguracji urządzenia.

## Ustalenia z dwóch przeglądów Claude Code i przeglądu Terra High

- `FamilyPlanningPage` łączy nasłuch danych, obsługę formularzy i renderowanie kilku ekranów. Przenieść sesje pod providery oraz odpiąć FAB od `GlobalKey`. Istniejący `mealHistoryReaderProvider` daje wzorzec dla bibliotek i historii aktywności.
- Model pulpitu ma dwa podziały posiłków. Lokalny grupuje plany po datach, a rodzinny ogranicza część widoku do dziś. Użyć wspólnego podziału i przetestować plan na przyszłą datę bez godziny. Warunki edytowalności posiłku zebrać w jednym miejscu.
- Ten sam wpis aktywności ma inne obliczenie czasu trwania w Home, historii i szczegółach. Ujednolicić mapowanie w adapterze danych, w tym brakujące pola definicji.
- Oś czasu dnia opiekuna ma teksty i kolory zaszyte w widoku. Wspólny ekran powinien użyć lokalizacji, motywu, wspólnego odstępu nad FAB oraz jednej ścieżki odświeżania i ponawiania.
- Akcja dosłodzenia może być widoczna według trybu urządzenia, a wykonanie wymaga aktualnego członkostwa rodzinnego. Wyliczyć gotowość w providerze akcji i zachować ponowną kontrolę zakresu przed zapisem. Podobnie retry w menu aktywności powinno używać tego samego warunku co wykonanie.
- Przejrzeć martwy przycisk logów foreground w ustawieniach opiekuna oraz stary lokalny `ParentDashboardFAB`. Przed usunięciem potwierdzić wszystkie wejścia i zachować potrzebne akcje lokalne w uprawnieniach.

## Kryteria odbioru

- Obie role renderują te same ekrany z testowymi adapterami Drift i Firestore. Test widoku sprawdza widoczność przycisków, a test warstwy zapisu sprawdza odrzucenie niedozwolonej operacji.
- Karta posiłku w trakcie sprawdza obecność X tylko dla `canControlMeal`, nawigację do szczegółów dla obu ról i działanie odpowiedzi na zdalną prośbę zgodnie z przejęciem.
- Na dwóch emulatorach przejść posiłek z godziną i bez godziny, wybór składnika, plan i historię aktywności, przejęcie i przekazanie decyzji, prośbę o dosłodzenie oraz scenariusz offline i ponownego połączenia. Testy bolusa używają testowej integracji, bez wysyłania do rzeczywistego urządzenia.

- Plan WF na 15:00 zapisuje się bez aktywnej sesji. Zegar telefonu dziecka uruchamia sesję o 15:00, a Firestore przekazuje jej stan opiekunowi. Test sprawdza też ponowne dostarczenie planu i brak podwójnego startu.

## Historia i Biblioteka według wzorca Dashboardu

Wspólne listy Biblioteki obsługują składniki i definicje aktywności dla obu ról. Odczyty lokalne zasilają modele kolekcji, a opiekun przekazuje kontrolery oparte na rekordach z mirrora. Kontrolery Historii przygotowują sekcje dni dla list posiłków i aktywności.

- Kontroler udostępnia akcję usunięcia wyłącznie rolom z uprawnieniem do danego typu wpisu. W Historii posiłków obowiązuje `canDeleteMeal`, a w Historii aktywności `canDeleteActivityLog`. Widok podpina przesunięcie do usunięcia tylko wtedy, gdy kontroler udostępnia tę akcję.
- Jeden kontroler na ekran obsługuje obie role. Kontroler składa wyniki use case’ów i uprawnienia w małe modele widoku. Widgety wyświetlają stan i przekazują akcje do kontrolera.
- Historia używa osobnych use case’ów do obserwowania posiłków i aktywności oraz pobierania kolejnych stron. Kontroler składa nagłówki dni i modele kart z akcjami dostępnymi dla rodzaju wpisu i roli.
- Biblioteka używa istniejących use case’ów wyszukiwania i wyboru składnika. Kontroler ekranu składa zakładki, wyniki i stan wyszukiwania. Zapis odbywa się przez use case korzystający ze wspólnego providera bazy.
- Child i caregiver używają wspólnego kontraktu odczytu i zapisu. Konfiguracja aplikacji podstawia Drift z mirrorem dla dziecka i Firestore dla opiekuna. Kontrolery i modele widoku nie zależą od formatu dokumentów Firestore.


## Przegląd Claude Opus 5.5

- Stan rodziny korzysta z Firestore SDK. Repozytorium odświeża stan po zdarzeniach dokumentów powiązania, rodziny, profili i bieżącego zaproszenia. Test cyklu życia sprawdza, że bez zmian w Firestore odczyt się nie powtarza, a nasłuch zatrzymuje się w tle.
- Sesja czatu wywołuje metody Firestore SDK z kontrolą konta, zakresu i wersji historii. Ustawienia czatu używają kontraktu `FamilyChatSettingsAccess`, a rejestracja FCM bezpośrednio uwierzytelnionego transportu. Usunięto produkcyjny `FamilyChatRemote` ze ścieżek sesji, powiadomień i potwierdzania dosłodzenia. Do przeniesienia zostały starsze testy operacji symulujących wycofane wywołania HTTP.
- Sprawdzić zgodność wdrożonych klientów przed usunięciem starych reguł `familyStatusViews` oraz narzędzia backfillu. Backfill profili czatu nadal może być potrzebny istniejącym rodzinom.
- Usunięto nieużywane `FamilyPlanningEntry`. Obie role używają `TodayPage` oraz wspólnego kontrolera widoczności wystąpień w Najbliższych aktywnościach.
- Dashboard obu ról odczytuje posiłki przez jeden use case korzystający z `primaryDatabaseProvider`. Karty statusu korzystają z uprawnień do konkretnych akcji. Opiekun zapisuje „Odbędzie się” bez dodatkowego dialogu, a synchronizacja dostarcza tę zmianę na telefon dziecka.
- Panel glikemii i statusu urządzeń ma wspólny widok, zasilany danymi lokalnymi lub snapshotem dziecka. Katalog składników, katalog aktywności i Historia posiłków używają tych samych kontrolerów dla obu ról. Mapowanie wierszy rodzinnych znajduje się w adapterach odczytu.
- W lokalnym buildzie 117 oba telefony pokazały plan posiłku o 01:21 po przesunięciu. Szczegóły tego posiłku otworzyły się z Historii opiekuna. Na sparowanych telefonach potwierdzenie wystąpienia aktywności przeszło od kliknięcia „Odbędzie się” do stanu `planned` u opiekuna i `applied` w Firestore po zawężeniu ścieżek walidacji reguł dla publikacji i potwierdzeń.
- W tym samym buildzie wiadomość dziecka pojawiła się u opiekuna, a wskaźnik nieprzeczytanej wiadomości zaktualizował się na Dashboardzie przed otwarciem czatu. Dostawa systemowa FCM pozostaje do zweryfikowania poza testem nasłuchu.
- Opiekun w lokalnym buildzie 120 dodał składnik ze wspólnego formularza. Telefon dziecka nadał ID podczas odświeżania Katalogu. Po potwierdzeniu formularz zamknął się z komunikatem „Ingredient saved”. Dodawanie posiłku ręcznie i ze zdjęcia korzysta ze wspólnego providera bazy i wymaga gotowości tego samego kanału zapisu.
- W lokalnym buildzie 121 opiekun otworzył z FAB w Historii formularz dodawania posiłku, wybrał składnik i zapisał plan bez godziny. Zapisał też drugi plan na konkretną godzinę przez ponowne użycie składników. Firestore potwierdził ID z Drift dziecka, a oba Dashboardy pokazały obydwa plany.
- W buildzie 122 edycja cyklu opiekuna aktualizuje dokument istniejącego harmonogramu w Firestore. Dziecko wykonuje zapis przez `ActivityScheduleService.update`, zachowuje ID i przeplanowuje przyszłe sesje. Próba na sparowanych emulatorach potwierdziła zmianę dni oraz status `applied`.
- Karta historii aktywności w planowaniu dostaje typowany model `ActivityLogSummaryData` z tego samego mapowania co dashboard i historia. Powiązane wystąpienie dostarcza czas trwania, a zakończony wpis zachowuje datę i notatkę.
- Planowanie i Najbliższe aktywności przekazują typowane wartości do wspólnej karty wystąpienia. Karta zachowuje ograniczenia akcji przy blokadzie synchronizacji i monitorowaniu.
- Karta trwającego posiłku opiekuna używa nazwy, statusu i czasu z modelu posiłku dashboardu. Stan dodatkowej porcji i flaga nadwyżki po dosłodzeniu są odczytywane przed wywołaniem karty.
- Karta planowanego posiłku przyjmuje model `Meal`. Szczegóły i dostępne akcje edycji są w otwieranym ekranie posiłku. Lista kart przestała zbierać składniki, snapshoty i historię przed otwarciem szczegółów.
- Lista planowanych posiłków filtruje i sortuje typowane modele w adapterze odczytu. Uwzględnia plany z godziną oraz bez godziny na dany dzień.
- Usunięto nieużywany widok snapshotów planu i jego formatowanie ilości. Etykiety stanów aktywności zachowano w osobnym pliku.
- W lokalnym teście offline wpis wysłany przez dziecko pojawił się po przywróceniu sieci dokładnie raz w rozmowie „Rodzina” u opiekuna. Próba potwierdza dostawę bez widocznego duplikatu. Liczba dokumentów w Firestore, odznaka poza czatem i powiadomienie systemowe pozostają do sprawdzenia.

## Pozostała weryfikacja i prace

- Akcje FAB korzystają z pełnego zakresu rodziny bez zależności od stanu ekranu pod nawigacją. Do wydzielenia zostało mapowanie pozostałych kart z `FamilyPlanningPage` oraz podpięcie katalogów i szczegółów do typowanych adapterów odczytu tam, gdzie nadal używają wierszy projekcji.
- Przejść na dwóch emulatorach automatyczny start o zaplanowanej porze, przejęcie i przekazanie decyzji oraz dosłodzenie.
- Zaktualizować testy starszej sesji i powiadomień czatu, które nadal oczekują wywołań wycofanego transportu. Zweryfikować systemową dostawę FCM w konfiguracji z działającą rejestracją urządzeń. Lokalny projekt demonstracyjny odrzuca rejestrację FCM.
