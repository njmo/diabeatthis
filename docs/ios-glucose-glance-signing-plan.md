# DiabeatThis — App Groups, podpisywanie widgetów i GitHub Secrets

**Status:** przygotowanie przed podpisanym testem. Najpierw testy na symulatorach;
nie zmieniaj sekretów GitHub ani nie uruchamiaj wydania TestFlight, dopóki
lokalne testy i review nie są zakończone.

## 1. Co trzeba utworzyć

Nadal publikujemy **jedną aplikację DiabeatThis**. Osobne App ID są
potrzebne do podpisania osadzonych rozszerzeń WidgetKit. Nie twórz dla
nich nowych aplikacji w App Store Connect.

| Target Xcode | Bundle ID | Status | App Group |
|---|---|---|---|
| Runner | `pl.diabeatthis.app` | istnieje | `group.pl.diabeatthis.app.glucose-glance` |
| CaregiverGlucoseWidget | `pl.diabeatthis.app.glucosewidget` | **nowy App ID** | `group.pl.diabeatthis.app.glucose-glance` |
| CaregiverWatch | `pl.diabeatthis.app.watchkitapp` | istnieje | `group.pl.diabeatthis.app.watch.glucose-glance` |
| CaregiverWatchGlucoseWidget | `pl.diabeatthis.app.watchkitapp.glucosewidget` | **nowy App ID** | `group.pl.diabeatthis.app.watch.glucose-glance` |

CarPlay i Live Activity należą do widgetu iOS, więc nie potrzebują
kolejnych identyfikatorów. Zegarek ma oddzielny kontener danych; synchronizacja
między urządzeniami jest przez WatchConnectivity, a nie przez App Groups.

## 2. Apple Developer — grupy i identyfikatory

Otwórz [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list).
Używaj tego samego teamu, który podpisuje obecną aplikację w TestFlight.

### A. Dwie App Groups

W **Identifiers → + → App Groups** utwórz:

- [ ] Description: `DiabeatThis Glucose Glance iPhone`, Identifier: `group.pl.diabeatthis.app.glucose-glance`
- [ ] Description: `DiabeatThis Glucose Glance Watch`, Identifier: `group.pl.diabeatthis.app.watch.glucose-glance`

Jeżeli któraś już istnieje, użyj jej, nie twórz duplikatu.
[Instrukcja Apple: rejestracja App Group](https://developer.apple.com/help/account/identifiers/register-an-app-group/).

### B. Dwa nowe App IDs

W **Identifiers → + → App IDs → App → Explicit**:

- [ ] Description: `DiabeatThis Glucose Widget iOS`, Bundle ID: `pl.diabeatthis.app.glucosewidget`
- [ ] Description: `DiabeatThis Glucose Widget Watch`, Bundle ID: `pl.diabeatthis.app.watchkitapp.glucosewidget`

Zaznacz **App Groups** dla obu oraz **Push Notifications** dla obu identyfikatorów widgetów (iOS i watchOS); zapisz identyfikatory. [Instrukcja Apple: App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/).

### C. Przypisz grupy do wszystkich czterech App ID

W **Identifiers** otwórz kolejno każdy z czterech identyfikatorów z tabeli.
Włącz **App Groups → Configure**, zaznacz dokładnie odpowiednią grupę,
potwierdź przypisanie i zapisz. Nie usuwaj istniejących capabilities
Runnera, w szczególności Push Notifications i App Attest.

- [ ] Runner — grupa iPhone.
- [ ] CaregiverGlucoseWidget — grupa iPhone.
- [ ] CaregiverWatch — grupa Watch.
- [ ] CaregiverWatchGlucoseWidget — grupa Watch.

[Instrukcja Apple: przypisanie App Groups](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/#Enable-app-groups).

## 3. Cztery profile dystrybucyjne do GitHub Actions

W Apple Developer: **Profiles → + → Distribution → App Store Connect**
(dla iOS/watchOS). Wybierz odpowiedni App ID, następnie istniejący
certyfikat **Apple Distribution** — ten sam, którego klucz prywatny jest
w obecnym `.p12` GitHub Actions. Nazwij profil, Generate, Download.

| App ID | Przykładowa nazwa profilu | Nazwa pobranego pliku |
|---|---|---|
| `pl.diabeatthis.app` | `DiabeatThis iOS App Store Glance` | `diabeatthis-ios.mobileprovision` |
| `pl.diabeatthis.app.glucosewidget` | `DiabeatThis iOS Glucose Widget App Store` | `diabeatthis-ios-widget.mobileprovision` |
| `pl.diabeatthis.app.watchkitapp` | `DiabeatThis Watch App Store Glance` | `diabeatthis-watch.mobileprovision` |
| `pl.diabeatthis.app.watchkitapp.glucosewidget` | `DiabeatThis Watch Glucose Widget App Store` | `diabeatthis-watch-widget.mobileprovision` |

Pierwszy i trzeci profil zastępują dotychczasowe profile, ponieważ
zmienił się zestaw uprawnień. Nie trzeba odwoływać starego certyfikatu
Apple Distribution ani tworzyć nowego `.p12`, jeśli obecny certyfikat
jest ważny i masz jego klucz prywatny. Nie usuwaj starych profili przed
udanym podpisanym buildem.

[Instrukcja Apple: App Store Connect provisioning profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/).

### Sprawdzenie plików lokalnie na Macu

Po zmianie nazw plików w Downloads uruchom jedną kontrolę wszystkich czterech
plików na Macu, z katalogu aktualnego projektu zsynchronizowanego na Maca:

```bash
python3 .github/scripts/verify_glucose_ipa.py --profiles-dir "$HOME/Downloads"
```

Skrypt sprawdza App ID, team, App Group, wymagane `aps-environment =
production`, daty ważności, typ App Store oraz czy profile mają wspólny
certyfikat dystrybucyjny. Nie wypisuje zawartości plików. Opcjonalnie
dodaj `--team "$APPLE_TEAM_ID"`, jeśli masz tę zmienną ustawioną lokalnie.
Samo sprawdzenie profili nie zastępuje podpisanego builda.

## 4. GitHub — co dokładnie wgrać

Repozytorium: [`njmo/diabeatthis`](https://github.com/njmo/diabeatthis/settings/secrets/actions).
**Settings → Secrets and variables → Actions → Secrets → Repository secrets**.
Nie używaj GitHub Variables dla kluczy prywatnych ani profili. Nie wrzucaj
plików do repozytorium, komentarza, issue ani wiadomości czatu.

Nazwy wynikają bezpośrednio z [workflow wydania iOS](../.github/workflows/ios-testflight.yml).

| GitHub Secret | Operacja | Wartość |
|---|---|---|
| `IOS_APP_STORE_PROFILE_BASE64` | **podmień** | base64 nowego `diabeatthis-ios.mobileprovision` |
| `WATCHOS_APP_STORE_PROFILE_BASE64` | **podmień** | base64 nowego `diabeatthis-watch.mobileprovision` |
| `IOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64` | **dodaj** | base64 `diabeatthis-ios-widget.mobileprovision` |
| `WATCHOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64` | **dodaj** | base64 `diabeatthis-watch-widget.mobileprovision` |

### Wygodna metoda bez wyświetlania treści w terminalu

Na Macu wykonuj po jednej komendzie, następnie od razu wklej schowek
(`Cmd+V`) do właściwego pola Secret i zapisz. Każda kolejna komenda
nadpisuje schowek.

```bash
# IOS_APP_STORE_PROFILE_BASE64
base64 -i ~/Downloads/diabeatthis-ios.mobileprovision | tr -d '\n' | pbcopy

# WATCHOS_APP_STORE_PROFILE_BASE64
base64 -i ~/Downloads/diabeatthis-watch.mobileprovision | tr -d '\n' | pbcopy

# IOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64
base64 -i ~/Downloads/diabeatthis-ios-widget.mobileprovision | tr -d '\n' | pbcopy

# WATCHOS_GLUCOSE_WIDGET_APP_STORE_PROFILE_BASE64
base64 -i ~/Downloads/diabeatthis-watch-widget.mobileprovision | tr -d '\n' | pbcopy
```

Po zapisaniu ostatniego sekretu wyczyść schowek: `printf '' | pbcopy`.
Nie wypisuj base64 na ekran i nie zapisuj jako tracked file. Base64 to
kodowanie, nie szyfrowanie.

### Istniejące sekrety — pozostają bez zmian

| Nazwa | Co zawiera |
|---|---|
| `IOS_DISTRIBUTION_CERTIFICATE_BASE64` | zakodowany `.p12` z certyfikatem dystrybucyjnym i kluczem prywatnym |
| `IOS_DISTRIBUTION_CERTIFICATE_PASSWORD` | hasło tego `.p12` |
| `APP_STORE_CONNECT_API_KEY_BASE64` | zakodowany klucz `.p8` App Store Connect |
| `APP_STORE_CONNECT_API_KEY_ID` | Key ID klucza App Store Connect |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID App Store Connect |
| `APPLE_TEAM_ID` (**Actions Variable**, nie Secret) | identyfikator teamu Apple |

Nie generuj nowych kluczy, jeśli aktualne są ważne. Klucz APNs z laboratorium
nie jest kluczem App Store Connect i nie może zastąpić tego sekretu.

### APNs a podpisywanie

Na etapie lokalnego widgetu, komplikacji i local Live Activity **nie jest
potrzebny nowy GitHub Secret APNs**. Automatyczne aktualizacje przez
bezpośredni WidgetKit push będą osobnym etapem. Klucz serwera APNs należy
wtedy przechowywać w Firebase/Google Cloud Secret Manager, nie w aplikacji
ani w commitach. Dokładne nazwy i zakres tego klucza ustalimy po wdrożeniu
mechanizmu i teście sandbox; nie wgrywaj klucza laboratoryjnego do produkcji.

## 5. Kolejność testów i podpisywania

1. [x] Testy jednostkowe Flutter/Swift i etapowe review Terra High (ostatni wynik: Flutter 61/61, Swift 15/15).
2. [x] Build Runner na symulator iPhone + osadzony Watch; obie aplikacje i oba rozszerzenia znajdują się w finalnym bundle; sprawdzono natywne ID projektu w czterech Info.plist.
3. [ ] Test prezentacji i synchronizacji na syntetycznych danych: widget iPhone sprawdzony na symulatorze; rzeczywisty picker komplikacji watchOS oraz pełny przepływ push, Keychain i CarPlay wymagają testu podpisanych urządzeń. Żadnych prawdziwych danych dziecka.
4. [ ] Dopiero po akceptacji testów utwórz App Groups/App ID i wygeneruj cztery profile.
5. [ ] Podpisany test na urządzeniu: w Xcode otwórz `ios/Runner.xcworkspace`, na czterech targetach **Signing & Capabilities** wybierz ten sam Team i Automatic Signing (development profile). Profil App Store nie jest profilem do uruchamiania na fizycznym urządzeniu przez Cmd+R. Nie instaluj testowego Runnera na istniejącej produkcyjnej aplikacji użytkownika bez osobnej zgody.
6. [ ] Po podpisanym teście podmień/dodaj cztery sekrety w GitHub.
7. [ ] Uruchom kontrolny **build_only** workflow i zweryfikuj podpis i zawartość IPA. Nie publikuj do TestFlight automatycznie.
8. [ ] Osobny test neutralnego APNs/cadence z zablokowanym telefonem i zegarkiem; dostarczenie/render są best effort.

Workflow blokuje release jeszcze przed buildem przy braku lub błędach
profili. Po buildzie kontroluje rzeczywisty IPA: obecność wszystkich
czterech targetów, bundle ID, wersję, projekt Firebase, podpis Apple
z właściwego teamu, faktyczne uprawnienia podpisanego kodu i certyfikat
zgodny z osadzonym profilem. Kontrole logiki przeszły na syntetycznych
przypadkach (7/7); rzeczywisty podpisany build nadal jest wymagany. Żadne profile i sekrety nie zostały
zmienione przez agenta. Nie ma automatycznego wdrożenia do produkcji.

## 6. Dodatkowy etap WidgetKit push (kod przygotowany, nie wdrożony)

Dla bezpośrednich aktualizacji widżetu w tle Apple wymaga Push
Notifications także w App ID rozszerzeń iOS (`pl.diabeatthis.app.glucosewidget`) i watchOS (`pl.diabeatthis.app.watchkitapp.glucosewidget`).
Zaznacz capability przed wygenerowaniem jego profilu, a w gotowym profilu
sprawdź `aps-environment = production` (development dla testu Xcode).
Runner zachowuje wcześniejszą konfigurację push. Nie należy wykorzystywać
profilu ani tokenów laboratoryjnej aplikacji do produkcyjnego topicu.

Nowy backend ma odrębny dispatcher i domyślnie wyłączony przełącznik. Te
sekrety należą do **Firebase Secret Manager**, a nie GitHub Actions:

| Firebase Secret | Zawartość |
| --- | --- |
| `APPLE_WIDGET_TICKET_KEY` | Minimum 32 bajty losowego sekretu HMAC do krótkich ticketów rejestracji. Nigdy w aplikacji. |
| `APPLE_WIDGET_APNS_PRIVATE_KEY` | Treść dedykowanego klucza APNs `.p8` (PEM), nie klucza App Store Connect. |

Pozostałe parametry funkcji (nie klucze prywatne):

| Parametr | Wartość |
| --- | --- |
| `APPLE_WIDGET_PUSH_ENABLED` | `false` do momentu zakończenia testów i zatwierdzenia wdrożenia. |
| `APPLE_WIDGET_APNS_ENVIRONMENT` | `sandbox` na staging, `production` dla TestFlight/App Store. Nie mieszać tokenów środowisk. |
| `APPLE_WIDGET_APNS_TEAM_ID` | Team ID zespołu Apple Developer. |
| `APPLE_WIDGET_APNS_KEY_ID` | Key ID właściwego klucza APNs. |
| `APPLE_WIDGET_APP_CHECK_APP_ID` | Firebase App ID **iOS** dla danego środowiska (nie Bundle ID). |

Kroki konfiguracji wykonać dopiero dla jawnie wskazanego projektu staging;
nie używać prawdziwych odczytów w testach. Klucz można wprowadzić przez
interaktywny `firebase functions:secrets:set` bez umieszczania wartości w
historii poleceń. Włączyć TTL kolekcji `appleGlucoseWidgetGrants` oraz
`appleGlucoseWidgetRate` na polu `purgeAfter`; sloty mają osobny, pięciominutowy
fence po wygaśnięciu. Politykę TTL dla grupy o generycznej nazwie `slots`
ustalić osobno, aby nie dotknąć innych funkcji rodziny. Nie usuwamy wcześniej
aktualnych tombstones, nawet jeśli limit aktywnych slotów został zwolniony.

Aplikacja klienta ma niezależny build-time gate
`--dart-define=APPLE_WIDGET_PUSH_CLIENT_ENABLED=true`, domyślnie `false`.
W stagingu włącz go w buildzie po skonfigurowaniu i sprawdzeniu backendu.
Następnie opiekun włącza lokalny widget oraz osobny opt-in aktualizacji w tle,
używając tokenu Nightscout wyłącznie do odczytu. Po dodaniu widgetu należy
ponownie otworzyć aplikację w celu rejestracji tokenu WidgetKit. Grant
admission wygasa po 24 h, a aplikacja ponawia rejestrację przed jego
wygaśnięciem przy aktywnym foreground. Nie obiecujemy, że widget lub
zegarek będzie aktualizowany dokładnie co 5 min ani że grant odnowi się
przy trwale zamkniętej aplikacji.

**Rozdzielenie etapów:** neutralny WidgetKit push aktualizuje sam widget
(i CarPlay, gdy używa tej samej powierzchni). Nie budzi automatycznie
Fluttera, Live Activity ani sparowanego zegarka. Bezpośrednia ścieżka watchOS ma osobny opt-in i grant: po dodaniu komplikacji
otwórz obie aplikacje, włącz osobne przełączniki na iPhonie według potrzeb
i naciśnij Connect / renew glucose widget na zegarku. Poświadczenia tylko
przez odpowiedź WCSession na aktywne żądanie, nigdy applicationContext.
Odnowienie wymaga ponownego połączenia przed upływem 24 h. Wyłączenie
na iPhonie cofa grant, nawet gdy Watch nie jest osiągalny.
Odświeżanie działającej Live Activity wymaga osobnego transportu.
Żadnych wartości glikemii, historii, adresów ani tokenów Nightscout w APNs
lub Firebase.

### Cichy fallback Live Activity

Nie wymaga osobnego klucza APNs w GitHub ani osobnego App ID. Backend ma dodatkowy parametr `APPLE_LIVE_ACTIVITY_FALLBACK_ENABLED=false` (włączyć wyłącznie w jawnym staging). Wykorzystuje
istniejące Firebase Messaging i APNs Runnera (Background Modes:
Remote notifications). Na stagingu można zbudować aplikację z dodatkową
flagą `--dart-define=APPLE_LIVE_ACTIVITY_SIGNAL_ENABLED=true`. Jest
niezależna od `APPLE_WIDGET_PUSH_CLIENT_ENABLED`, domyślnie również
wyłączona. Dla testowego konta należy mieć poprawnie skonfigurowane
Firebase Cloud Messaging i APNs dla **Runnera**. Nie włączać w workflow
publikującym do TestFlight do zakończenia podpisanych testów.

### Izolacja projektu testowego

Przed testem integracyjnym przygotuj osobny Firebase staging (syntetyczne
kontakty/dane, osobne App Check, OAuth i konfiguracja FCM). Nie włączaj flag
w buildzie wskazującym przypadkowo produkcję. Do lokalnego builda staging
przygotuj jego plik FlutterFire `firebase_options.dart` i schemat Google
Sign-In w izolowanym katalogu testowym; nie commituj tych zmian do gałęzi
produkcyjnej. Native Xcode build setting
`GLANCE_FIREBASE_PROJECT_ID=<staging-project-id>` musi być jednakowy dla
Runner, obu widgetów i CaregiverWatch. Domyślnie ma wartość projektu
produkcyjnego. Przy ręcznym buildzie Xcode można ustawić tę zmienną na
poziomie projektu lub jako argument `xcodebuild` po przygotowaniu konfiguracji
Fluttera. Wartości w końcowych Info.plist sprawdź przed podpisanym testem.

Aplikacja porównuje native project z rzeczywistym Firebase project; przy
niezgodności nie rejestruje poświadczeń. Grant niesie identyfikator projektu;
widget porównuje go z własnym, wbudowanym project ID **przed** żądaniem do
Cloud Functions i Nightscout. Host jest zawsze wyliczany z walidowanego
ID i stałej ścieżki funkcji, nigdy z adresu podanego w pushu.
