# Podgląd glikemii opiekuna (Android, Wear OS, eksperyment Apple)

## Stan na 8 grudnia 2026

| Etap | Wynik |
|---|---|
| Android + Wear OS | build aplikacji debug ponownie przeszedł po wszystkich zmianach Flutter; wcześniejsze buildy/instrumentation telefonu i Wear przeszły. |
| iOS, watchOS | finalny build Runner + Watch i oba rozszerzenia przeszedł z dwiema flagami staging. W czterech Info.plist identyfikator projektu zgodny. |
| Testy Flutter/Swift | 61/61 Flutter (caregiver + wskazany zakres family chat), 15/15 Swift. |
| Backend | 17/17 plików testów; 2/2 testy ukierunkowane Firebase; pełny emulator reguł 24/27, te same 3 niepowodzenia potwierdzone na niezmienionym HEAD. |
| Lab | 4/4 testy Python; build syntetycznego neutralnego ActivityKit na symulatorze przeszedł. |
| Review | Terra High — etapy Android, iOS, grant/Watch handshake, Live Activity fallback, izolacja staging; poprawki zablokowanych etapów wprowadzone i skompilowane. |
| Urządzenia | iPhone w momencie ostatniej kontroli niedostępny; APNs/FCM/Keychain/watch face na podpisanych urządzeniach pozostają do sprawdzenia. |
| Podpisywanie | Kontrola czterech profili przed buildem i faktycznego podpisanego IPA; 7/7 syntetycznych testów bramki. Rzeczywisty podpisany IPA nadal nie istnieje w tym tasku. |
| Wdrożenie | Nie zmieniono produkcyjnego Firebase, sekretów GitHub, kluczy ani profili App Store. |

Następny etap jest związany z rzeczywistymi urządzeniami i Apple Developer:
`docs/ios-glucose-glance-signing-plan.md`. Nie traktować kompilacji
symulatora jako dowodu dostarczenia push w tle. Osobne rozwiązanie
długotrwałego grantu Watch (np. sliding 24 h z absolutnym limitem) wymaga
decyzji dotyczącej prywatności, nie zostało automatycznie włączone.

## Zakres

To dodatkowy, pasywny podgląd ostatniego odczytu, nie alarm CGM ani funkcja
leczenia. Nightscout jest jedynym źródłem wartości. Żadna wartość glikemii,
trend, czas pomiaru ani token Nightscout nie trafiają do dokumentów sygnału,
FCM lub APNs. Czas nadania sygnału jest jednak metadaną częstotliwości odczytów.

### Android

- Dziecko włącza sygnały rodzinne w ustawieniach; opiekun niezależnie włącza
  widget i zegarek. Wymagane aktywne powiązanie oraz adres HTTPS Nightscout.
- Dziecko zapisuje neutralny sygnał po nowym, świeżym odczycie CGM. Serwer
  ogranicza częstotliwość i sprawdza zgodę, epokę członkostwa oraz opt-in
  instalacji opiekuna. Nie przechowujemy historii sygnałów.
- FCM normal priority, krótki TTL i collapse. Handler tła pobiera dane z
  Nightscout, ponownie sprawdza zgodę i publikuje lokalnie tylko do aktualnej
  generacji. Nie uruchamia foreground service pacjenta ani zadań leczenia.
- Dwa warianty widgetu: natywny z chronometrem oraz kompaktowy Jetpack Glance
  przygotowany dla nowej powierzchni widgetów Android Auto. Nie deklarujemy
  kategorii aplikacji multimedialnej ani pełnego launchera samochodowego.
- Czas pomiaru jest podstawą świeżości. Odczyt po 7 minutach powinien znikać;
  na Androidzie alarm wygaszenia jest niedokładny, dlatego widget wskazuje
  wiek, czas pomiaru lub termin ważności. Nie ma gwarancji aktualizacji co 5 minut.
- Wear OS ma niezależny kafelek i komplikację SHORT_TEXT, z zakresem ważności
  i zapasowym pustym wpisem timeline. Dane z telefonu są krótkotrwałe,
  przesyłane tylko przez połączony Data Layer, bez dodatkowej chmury.
  Po rozłączeniu lub ubiciu procesu zegarka kafelek/komplikacja mogą
  pobrać ostatni ważny lokalny snapshot ze sparowanego telefonu; nie
  uruchamia to Fluttera ani zapytania Nightscout. Gdy nie ma połączenia
  lub świeżego cache, dane pozostają niedostępne do następnego odczytu.
- Cache telefonu jest prywatny i wyłączony z backupu; zmiana połączenia i
  wylogowanie czyszczą go. Cofnięcie zgody serwerowej jest weryfikowane
  przed pobraniem i przed publikacją. Już wysłanego sygnału nie da się
  odwołać. Nie wolno używać rzeczywistych danych w testach.

### Apple — osobne laboratorium

`ios/GlucoseGlanceLab` jest odizolowanym projektem iOS/watchOS 26. Zawiera
WidgetKit push z neutralnym sygnałem, opcjonalny syntetyczny HTTPS fixture,
Live Activity z częstymi aktualizacjami oraz widoki CarPlay i Watch. APNs
sender generuje wyłącznie dane syntetyczne. Nie jest to jeszcze produkcyjna
integracja Runnera. Warunkiem wyboru architektury Apple są rzeczywiste
pomiary czasu wyświetlenia i analiza prywatności; zwykłe background push,
WidgetKit i ActivityKit nie zapewniają pięciominutowej gwarancji.

## Weryfikacja lokalna

- Pełny zestaw testów Flutter opiekuna: 50 zaliczonych. Obejmuje model, bezpieczny GET Nightscout, routing FCM, generacja
  scope podczas cofnięcia zgody, throttle i istniejące ustawienia NS.
- Backend: 154 zaliczone testy jednostkowe; dispatch w izolacji oraz 2 skupione testy Firestore rules
  na emulatorze, razem z istniejącym testem slotów decyzji.
- Build debug telefonu i zegarka z Jetpack Glance oraz komplikacją.
- Testy instrumentalne na emulatorach: cache/ordering/clear telefonu i
  kolejność, wygasanie timeline oraz clear Wear OS, a także świeży,
  wygasły i wyczyszczony snapshot telefonu dla reconnectu. Istniejący test
  posiłków na tym systemie zegarka zatrzymał się wcześniej na
  `Stream.toList()` (niezwiązany błąd w starszym teście), dlatego
  podgląd glikemii ma osobny wariant `glucoseOnly`.
- Python: 3 zaliczone testy syntetycznego formatu APNs i podpisu JWT na tymczasowym kluczu testowym.
- Apple: Xcode 27.2, build dla iOS/watchOS Simulator zakończony sukcesem
  (aplikacje i oba rozszerzenia WidgetKit); instalacja i uruchomienie
  na sparowanych symulatorach iPhone 18 Pro Max / Watch Series 12.
  XCUITest potwierdził lokalne rozpoczęcie i zakończenie syntetycznej
  Live Activity bez push. Nie jest to pomiar dostarczenia APNs.
- Kolejne review Terra High obejmowały model, odczyt, backend, zgody,
  routing i scope, widgety, Wear oraz laboratorium Apple.

## Bramy przed publikacją

1. Test syntetycznej rodziny staging: rzeczywisty FCM po zablokowaniu
   telefonu, Doze, spóźniony upload NS, utrata sieci i zmiana uprawnień.
2. Sprawdzenie dostępności i renderowania widgetu w rzeczywistym Android
   Auto z obsługą nowego hosta widgetów. Sam build Glance tego nie dowodzi.
3. Build symulatora i lokalny XCUITest są zaliczone. Podpisać projekt
   laboratoryjny na fizyczne iOS/watchOS 26+, wykonać eksperymenty
   z README laboratorium. Podpisany build został zainstalowany na fizycznym iPhonie.
4. Test na fizycznym iPhonie i Apple Watch, bez debuggera, oraz CarPlay:
   mierzyć źródło, APNs, timeline i faktyczne wyświetlenie osobno.
5. Nie wdrażać produkcyjnie Apple Live Activity z danymi zdrowotnymi
   bez rozstrzygnięcia warunków APNs i prywatności. Nie obiecywać
   dostępności danych w określonym czasie.

Żadnego wdrożenia Firebase ani publikacji w sklepie nie wykonano.

### Post-review reliability and privacy limits

- A neutral signal may precede Nightscout ingestion. The signal handler performs at
  most one delayed read retry if the native generation did not accept a new fresh
  sample; it checks membership/consent and local scope again before the retry and
  publication. FCM background execution is best effort and can still be curtailed.
- A bounded clock tolerance of 30 seconds accepts minor source/device skew without
  allowing arbitrary future timestamps. Android expiry is also bounded by elapsed
  realtime and an old numeric cache is cleared on reboot/manual time change.
- Local disable clears the display immediately and retries unregistration when
  online. Remote revocation is checked before and after each read; without a
  fresh callback it cannot guarantee instantaneous removal from widgets or
  disconnected watches. Host rendering and inexact alarms can lag, so this remains
  an informational glance, not a continuous monitor, alert or treatment surface.
- The Apple lab starts no ActivityKit session by default. A separate manual
  temporary Live Activity opt-in is required; the duration timer is best effort
  and manual stop is always available. Physical device cadence and CarPlay remain
  unverified; no production Apple integration is implied.

### Weryfikacja po Neon High

Ponowne review uznało pierwotne P0 za zamknięte; kolejne poprawki
dotyczyły resetu timestampu po zmianie zegara, rozbieżnego zakresu
subskrypcji, ponawiania wyrejestrowania oraz jawnego opt-in lokalnego
urządzenia dziecka. Testy lokalne obejmują też zachowanie pozostałych
kanałów push przy wyłączeniu glikemii. Pełny zestaw Firestore rules miał
trzy niepowodzenia poza zakresem glikemii, odtworzone niezależnie na
niezmodyfikowanym HEAD (SDK receipts i dwa typed mirror cutover).
Wymagany pozostaje staging syntetyczny i test fizycznych hostów samochodowych.

Po powrocie MacBooka online: Xcode 27.2 przebudował wszystkie targety
laboratorium iOS/watchOS, a `LabUITests.testLocalSyntheticActivityStartsAndEnds`
przeszedł (13,931 s), w tym sprawdzenie startu domyślnie OFF i jawnego
włączenia. Po podłączeniu fizycznego iPhone’a Mac wykrył sparowane urządzenie.
Build dla `generic/platform=iOS` z `CODE_SIGNING_ALLOWED=NO` przeszedł,
także dla osadzonych targetów watchOS. Konto builder nie ma certyfikatów
developerskich ani profili provisioning, dlatego instalacja podpisanego
laboratorium, rzeczywiste testy CarPlay, APNs i kadencji nadal oczekują na
konfigurację podpisywania.

### Uruchomienie fizycznego CarPlay – 7 grudnia 2026

- Podpisany testowy GlucoseGlanceLab zainstalowano na fizycznym iPhonie
  (iOS 27.2) i otwarto w samodzielnym CarPlay Simulator. Potwierdzono
  ręczny reload i render małego widgetu oraz przejście z wartości do
  pustego stanu w siódmej minucie. Bez wymuszonego reloadu zwykły
  timeline nie zapewnił nowego odczytu przed przeterminowaniem.
- Dedykowany sandbox APNs zaakceptował neutralny WidgetKit push i
  opiekun zaobserwował odświeżenie bez otwierania aplikacji.
  Nie używano prawdziwych danych ani produkcyjnego endpointu.
- W serii pięciominutowych sygnałów opiekun potwierdził render
  slotów 21:10, 21:15, 21:20; slot 21:25 pojawił się z opóźnieniem
  prawdopodobnie po odblokowaniu. Slot 21:30 został wyświetlony około
  21:31, gdy telefon pozostał zablokowany. Wszystkie sześć sygnałów
  21:10–21:35 w próbie zakończyło się HTTP 200; nie ma niezależnej obserwacji
  renderu ostatniego slotu.
  To smoke test, nie gwarancja długotrwałej kadencji.
- Wybrano layout B: glikemia w kolorze zakresu, strzałka obok liczby,
  delta po prawej i wykres 30 minut na dole. Tryby kolorystyczne DEMO są
  odrębne od niezmienionej deterministycznej serii pomiarowej.
  W rzeczywistej integracji trend i historia pochodzą z autoryzowanego
  źródła, kolor z ustawień użytkownika. W kolejnym wariancie Apple stary odczyt jest
  przekreślony i szary z jawnym STALE oraz znacznikiem czasu; stara strzałka,
  delta i wykres nie są prezentowane. Android nadal czyści wygasłą wartość.
- Konsultacja Terra High: przycisk Control Center / App Shortcut może
  uruchamiać jawną sesję Live Activity bez otwierania aplikacji. Planowany
  start lub zdalny push-to-start są osobnymi, ograniczonymi mechanizmami;
  nie ustanawiać bezterminowej automatycznej rotacji aktywności ani
  nie wykorzystywać sesji audio jako substytutu ActivityKit.

## Integracja Apple w Runnerze — etap lokalny (7 grudnia 2026)

Zaakceptowany wygląd z laboratorium został przełożony na natywne widoki
`ios/GlucoseGlance`, `ios/CaregiverGlucoseWidget` i
`ios/CaregiverWatchGlucoseWidget`. Laboratorium pozostaje osobne, nie
przetwarza pomiarów produkcyjnych; wersja szeroka i ekran blokady nie
powinny już przycinać nagłówka/stopki. Ostateczny wygląd produkcyjnych
widoków nadal wymaga sprawdzenia na podpisanym urządzeniu.

- Flutter przekazuje zweryfikowany ostatni odczyt, źródłowy kierunek i
  maksymalnie 12 rzeczywistych punktów z ostatnich 30 min. Delta istnieje
  tylko przy rzeczywistej próbce w oknie 4–6 minut; sprzeczne najnowsze
  pomiary nie zastępują poprzedniego stanu. Wykres nie interpoluje luk
  większych niż 6 min. Kolor to standardowy zakres wyświetlania
  70 ≤ x < 180 mg/dL, nie indywidualny cel leczenia.
- `GlanceStore` zapisuje atomowo minimalny lokalny snapshot z losową
  generacją, bez UID, rodziny, adresu NS i tokenu. Odrzuca przestarzałą
  generację i odczyty w złej kolejności. Plik jest wyłączony z backupu
  i na iOS/watchOS chroniony do pierwszego odblokowania urządzenia;
  po odblokowaniu dostęp na ekranie blokady stanowi świadomy kompromis
  funkcji. Stan stary jest szary i przekreślony, bez delty, strzałki
  i wykresu; po 30 min stan pusty. WidgetKit może opóźnić render.
- Lokalny widget i CarPlay korzystają z App Group. Na iOS 17+ funkcja
  wymaga rzeczywiście osadzonego rozszerzenia i dostępu do grupy;
  CarPlay wymaga wspierającego widgety hosta i odpowiedniej wersji iOS.
  Na iOS odczyt jest obecnie wykonywany po opt-in, przy powrocie do
  aplikacji i co 5 min w aktywnym foreground. To jeszcze **nie** jest
  pięciominutowy background update.
- Live Activity na iOS 18+ ma osobny, ręczny przycisk start/stop, start
  po świeżym autoryzowanym odczycie, bez tokenu push (`pushType:nil`).
  Aktualizuje się z tego samego lokalnego snapshotu, bez automatycznej
  bezterminowej rotacji. Limit systemowy pozostaje do 8 h. Wyłączenie
  kończy odpowiednią aktywność; system może jeszcze wyświetlić wcześniej
  zarchiwizowany stan, a cofnięcie zdalne wymaga ponownego wykonania kodu.
- Apple Watch ma komplikacje okrągłą, prostokątną i inline. Istniejący
  `WCSession` przenosi osobny, latest-state-only kontekst z wartościami
  zdrowotnymi wyłącznie do sparowanego urządzenia. Aplikacja zegarka
  zapisuje własny plik App Group. Rewizja i epoka instalacji chronią
  przed spóźnionymi pakietami; warunkiem jest bieżący kontekst WCSession
  aktualnie sparowanego telefonu. Retry jest ograniczone do aktywnej
  aplikacji; dostarczenie czyszczenia po rozłączeniu jest best effort.
- Brak aktualizacji na odległość oznacza, że zegarek nie jest niezależnym
  monitorem. Nie zastępuje alarmów CGM. Brak wartości glikemii w Firebase
  i APNs pozostaje wymaganiem; rzeczywiste dane na zegarku podlegają
  jawnemu opt-in opiekuna tak samo jak widget telefonu.

### Wymagane podpisywanie nowych targetów (przed urządzeniem i TestFlight)

| App ID | App Group |
| --- | --- |
| `pl.diabeatthis.app` | `group.pl.diabeatthis.app.glucose-glance` |
| `pl.diabeatthis.app.glucosewidget` | `group.pl.diabeatthis.app.glucose-glance` |
| `pl.diabeatthis.app.watchkitapp` | `group.pl.diabeatthis.app.watch.glucose-glance` |
| `pl.diabeatthis.app.watchkitapp.glucosewidget` | `group.pl.diabeatthis.app.watch.glucose-glance` |

Dwa nowe App ID i dwie grupy muszą istnieć w Apple Developer i mieć
przypisane właściwe profile. Istniejące profile Runnera i Watch należy
wygenerować ponownie. W Xcode na urządzeniu należy ustawić ten sam Team
na wszystkich czterech targetach. Release workflow wymaga zaktualizowania
`IOS_APP_STORE_PROFILE_BASE64`, `WATCHOS_APP_STORE_PROFILE_BASE64` oraz
dodania `IOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64` i
`WATCHOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64`. Sprawdza zgodność
bundle ID i grup przed podpisywaniem. Nie używać profili laboratoryjnych.

Do kolejnej weryfikacji: syntetyczna rodzina staging i rzeczywisty
Nightscout fixture, instalacja podpisanego Runnera, pomiar renderu CarPlay,
komplikacji i Live Activity, test reconnect/re-pair i zdalnego cofnięcia
zgody. Następnie neutralne sygnały tła; nie włączać docelowej synchronizacji
APNs do produkcji przed testami i decyzją o bezpiecznym autoryzowaniu
odczytu przez rozszerzenie.

## Bezpośredni WidgetKit push — implementacja etapowa

- Oddzielny trigger `dispatchAppleGlucoseWidget` z własnym markerem,
  bez wpływu na Android FCM. Podpis ES256 i stałe topic/hosty APNs;
  wysyłka wyłączona domyślnie. `registerAppleGlucoseWidgetV1` wymaga
  zweryfikowanego Google Auth i App Check iOS, a rejestracja wykorzystuje
  dwuminutowy podpisany ticket związany z dokładnymi parametrami i bieżącą
  rewizją zgody. Osiem aktywnych slotów na konto; wygasłe rekordy sprzątamy
  po okresie ochronnym dłuższym od ticketu. `checkAppleGlucoseWidgetV1`
  przyjmuje krótkożyjący grant wyłącznie w nagłówku, zwraca bool i nie
  przyjmuje odczytów ani poświadczeń NS. Ograniczenia grantów i rejestracji
  oraz konfiguracja Secret Manager opisane w planie podpisywania.
- iOS source: osobny opt-in `APPLE_WIDGET_PUSH_CLIENT_ENABLED` (off by
  default), token WidgetKit i minimalny grant wraz z lokalnym read-only NS
  credential w Keychain współdzielonym dla App Group. Rozszerzenie może
  wykonać GET tylko podczas timeline: pre-check, HTTPS bez redirect,
  maksymalnie jeden odczyt i post-check. Plik cache zabezpieczony blokadą
  międzyprocesową oraz generacją. Testy używają sztucznych danych.
- Neutralny sygnał APNs dla Apple Watch może być routowany serwerowo;
  bezpośrednia rejestracja i bezpieczny lokalny transfer jego poświadczenia
  wymagają jeszcze integracji watchOS. Live Activity pozostaje lokalną
  sesją do 8 h (brak przesyłania health content-state w APNs).
- 8.12.2026: rzeczywisty średni widget Runnera na symulatorze iPhone 18 Pro
  Max wyrenderował syntetyczne 142, trend, deltę +2, 30-min historię i czas
  pomiaru; brak przycięcia. Rozszerzenie watchOS osadzone i rozpoznane przez
  chronod, lecz systemowy picker na iPhonie nie pokazał komplikacji nawet
  wielu wbudowanych aplikacji. To nie jest dowód renderu na tarczy.
- Rzeczywiste transakcje Firestore na emulatorze: równoczesny register/revoke,
  limit 8 aktywnych slotów, wygasanie i cleanup oraz odmowa odczytu/zapisu
  rejestrów przez klienta — test zaliczony. Żadne APNs produkcyjne nie wysłano.

### Natywny bezpośredni Watch WidgetKit

- Oddzielny opt-in dla zegarka na iPhonie, oddzielny grant `kind=watch` i
  własny token WidgetKit. Dotyczą watchOS 26+, xcodebuild symulator potwierdził
  użycie API `pushHandler`; podpisane urządzenie i rzeczywista dostawa APNs
  nadal wymagają osobnego testu.
- Po dodaniu komplikacji użytkownik otwiera obie aplikacje i wybiera na Watch
  Connect / renew. Telefon musi być aktywny, sparowany i osiągalny. Prawdziwy
  token Nightscout powinien mieć wyłącznie uprawnienia odczytu. Poświadczenia
  nie trafiają do trwałego WC applicationContext ani do Firebase; live
  sendMessage reply jest związany z jednorazowym nonce, generacją i tokenem.
- Nowy grant trafia najpierw do nieaktywnego konta staging w Keychain;
  provider używa tylko konta aktywnego. Dopiero potwierdzone ACK i CAS
  generacji/rewizji/tokena aktywują odczyt. Staging jest usuwany po restarcie,
  zmianie tokenu lub rozłączeniu. Utrata ACK/restart mogą pozostawić
  nieużywany grant serwerowy — najbliższy foreground reconcile ponowi revoke,
  a grant wygasa najpóźniej po 24 h od wydania. Zwykłe odczyty z telefonu
  pozostają fallbackiem (bez nowego poświadczenia dla starszego watchOS).
- Wyłączenie na iPhonie zapisuje trwałe żądanie cofnięcia i lokalnego fence.
  Rozłączony zegarek nie gwarantuje natychmiastowego usunięcia lokalnych
  danych; backend sprawdza zgodę i konto przed i po niezależnym odczycie.
  Przycisk Disconnect na Watch usuwa poświadczenia lokalnie; aby cofnąć
  serwerowy grant, wyłącz niezależne aktualizacje również na iPhonie.
- Grant 24 h: po wygaśnięciu konieczne jest ponowne połączenie przy aktywnych
  obu aplikacjach. Nie obiecujemy stałego pięciominutowego odświeżania.
- Finalny review Terra High potwierdził usunięcie blokera aktywacji przed ACK.
  Testy urządzenia mają objąć m.in. dwa procesy, rzeczywisty Keychain/App
  Groups, utratę ACK, zmianę pary i tokenu oraz cofnięcie zgody offline.
- Eksperymentalna neutralna Live Activity (tryb `activity-neutral` w
  GlucoseGlanceLab) odczytuje wyłącznie syntetyczny cache App Group; wymaga
  A/B na podpisanym, zablokowanym telefonie. Nie jest to produkcyjna
  gwarancja renderowania ani sposób obejścia maksymalnego czasu Live Activity.

### Opcjonalny cichy fallback Live Activity (staging)

- Start z jawnym kliknięciem zapisuje identyfikator natywnej aktywności i
  jej oryginalny termin, maksymalnie 8 h. Kolejny start istniejącej aktywności
  nie wydłuża terminu. Ten dodatkowy kanał jest domyślnie wyłączony w kliencie
  (`APPLE_LIVE_ACTIVITY_SIGNAL_ENABLED=true` tylko do testów).
- Serwer wykorzystuje ten sam neutralny sygnał dziecka; FCM iOS ma oddzielny
  wariant background / priority 5 / content-available, bez alertu i bez
  glikemii. Maksymalnie jedna próba wysyłki co 20 minut **na rodzinę**; nowa
  sesja może poczekać do 20 min. Android zachowuje dotychczasowy rytm.
- Handler iOS sprawdza lokalne uprawnienie, aktualną aktywność i zgodę przed
  HTTPS GET Nightscout, po nim oraz przy publikacji natywnej (scope, Activity
  ID i deadline). Stop blokuje Activity ID jeszcze przed końcem asynchronicznego
  wywołania ActivityKit. Brak ścieżki automatycznego restartu aktywności.
- System nie gwarantuje dostarczenia silent push, zwłaszcza po force quit.
  Cichy fallback nie zastępuje bezpośredniego WidgetKit push i nie jest
  odpowiedzią na wymóg gwarantowanej świeżości co 5 min. Wysłany sygnał
  nie jest dowodem, że aplikacja została wznowiona i odczyt widoczny.
- Slot FCM prawie zawsze współdzielony z rodzinnymi powiadomieniami; jego
  dodatkowe pole czasu jest ograniczone przez reguły Firestore. Platforma
  deklarowana przez klienta nie jest attestation — tylko wariant iOS
  jawnie zawiera content-available; fizyczny test APNs/FCM pozostaje bramą.

### Dostępność Android Auto — 8 grudnia 2026

Oficjalny [poradnik Android Developers: Adapt Widgets for Cars](https://developer.android.com/design/ui/cars/guides/flows/widgets)
opisuje widgety samochodowe; pierwsze wdrażanie zaczyna się od Android Auto.
Dostępność hosta nadal zależy od wersji i rollout. Przygotowany Glance widget
nie udaje aplikacji multimedialnej czy nawigacji. [Desktop Head Unit](https://developer.android.com/training/cars/testing/dhu)
wymaga kompatybilnej wersji Android Auto; nie należy odblokowywać
niepublicznych flag. Jeśli w danej wersji hosta nie ma systemowego pickera
widgetów, weryfikacja faktycznego renderowania w samochodzie pozostaje
nieukończona.

### Przybliżona skala kosztów

Przy założeniu maks. 288 sygnałów/dobę (co 5 min, 24 h przez 30 dni),
jeden opiekun z iPhonem i niezależnym zegarkiem daje do 34 560 wywołań
admission/miesiąc (2 urządzenia × 2 kontrole przed/po GET × 8640 sygnałów).
Jedna udana kontrola wykonuje dwie transakcje po około 8 odczytów, czyli
ok. 553 tys. odczytów i 34,6 tys. zapisów licznika na miesiąc. To tylko
admission: osobno trigger FCM/APNs, rejestracja, opłaty za indeksy,
ponowienia, compute, logi i pozostałe funkcje aplikacji.

Przykładowo, przy stawkach $0,03/100 tys. odczytów i $0,09/100 tys. zapisów,
sam powyższy admission kosztowałby **około $0,20 miesięcznie na taką
rodzinę ponad darmowy limit** (nie jest to wycena całego systemu).
Rzeczywista częstotliwość zależy od systemu i czasu aktywności użytkownika;
darmowy limit Firestore i Cloud Functions jest współdzielony przez projekt,
nie każdą rodzinę. Przed rolloutem trzeba zmierzyć staging przez co najmniej
dobę i uwzględnić rzeczywistą lokalizację oraz cenę projektu.

Źródła: [Firestore Standard pricing](https://cloud.google.com/firestore/pricing),
[Firebase pricing](https://firebase.google.com/pricing).


### Pełna regresja Firestore

Pełen zestaw 27 testów reguł na izolowanym emulatorze: 24 zaliczone.
Trzy błędy w niezmienionych testach porównano z osobną syntetyczną kopią
`git archive HEAD` (commit `43b65112120ade08287f3ac5cb3a196a22de4e94`,
identyczna wersja emulatora i zależności). Bazowe dwa pliki, 12 testów:
9 zaliczonych, dokładnie te same 3 błędy:

- SDK receipts preserve content, authenticate the recipient, and mark the index atomically
- the first typed export respects grant closure (consent during pairing: true)
- the first typed export respects grant closure (consent during pairing: false)

Zmiany glikemii nie wprowadzają nowych niepowodzeń reguł w tym porównaniu.
Nie zmieniano istniejących reguł czatu/mirrora ani ich testów, ponieważ są
poza zakresem zadania. Nie należy traktować całości jako zielonej regresji;
istniejące błędy wymagają osobnego rozwiązania przed wspólnym rolloutem.
Logi lokalne: `/tmp/car-play-full-family-rules.log` i
`/tmp/car-play-rules-head.log`.
