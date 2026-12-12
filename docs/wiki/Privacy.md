# Prywatność i dane

Ta strona opisuje, jakie dane przetwarza DiaBeatThis, gdzie są zapisywane, kto
ma do nich dostęp i jak je usunąć. Formalna polityka prywatności jest na
[diabeatthis.pl/privacy](https://diabeatthis.app/privacy/).

## W skrócie

- Dane o glukozie, insulinie, posiłkach i aktywności dotyczą zdrowia. Traktujemy
  je jako dane wrażliwe.
- **Bez logowania i bez funkcji AI dane zostają na telefonie.** Aplikacja
  pobiera je z Twojego Nightscout albo z AAPS na tym samym telefonie.
- Do chmury (Firebase, Google) trafiają tylko dane funkcji, które sam włączasz:
  rodziny, prywatnej kopii w chmurze i ustawień konta.
- Do AI dane trafiają dopiero po osobnej zgodzie: przy funkcji AI, którą
  uruchomisz, oraz nazwy i marki składników do doboru ikon.
- Nie przeglądamy Twoich danych i nie wykorzystujemy ich do własnych celów:
  reklam, analityki, profilowania ani trenowania modeli. Nie sprzedajemy ich i nie
  przekazujemy dalej poza usługami opisanymi niżej. Aplikacja nie zawiera Firebase
  Analytics ani Crashlytics.
- W treści zapytań do AI nie ma imienia ani e-maila, ale przy Gemini (Firebase AI)
  Google wie, z którego konta pochodzi zapytanie, a w danych mogą być Twoje
  notatki. Dane w chmurze nie są anonimowe — są powiązane z kontem, żeby działała
  rodzina i kopia.

## Dane na telefonie

Lokalna baza aplikacji (SQLite) zawiera:

| Rodzaj danych | Skąd pochodzą |
|---|---|
| Odczyty glukozy, status pompy i urządzeń | Nightscout, AAPS lub xDrip |
| Bolusy, wpisy kalkulatora, węglowodany i eCarbs, cele tymczasowe | Nightscout lub AAPS |
| Posiłki, składniki, porcje, szablony posiłków | Wpisujesz sam |
| Aktywności, harmonogramy, dosładzanie | Wpisujesz sam |
| Zdarzenia stresu z notatkami | Wpisujesz sam |
| Zaakceptowane wyniki analiz AI | Zapisane po Twojej akceptacji |

Na telefonie są też ustawienia, adres i token Nightscout, zdjęcie profilowe
wybrane w aplikacji oraz plik logów. Klucz API dostawcy AI jest w zaszyfrowanym
magazynie systemu (Android Keystore / iOS Keychain).

Aplikacja może też zapisywać dane w Twoim Nightscout: cele tymczasowe i wpisy
dosładzania, jeśli włączysz te opcje. Dane w Nightscout podlegają ustawieniom
Twojej instancji.

Uprawnienie „Aktywność fizyczna” jest potrzebne Androidowi do działania usługi
w tle. Aplikacja nie liczy kroków i nie odczytuje danych z Google Fit ani Health
Connect.

### Kopia zapasowa Androida

Jeśli w telefonie jest włączona kopia zapasowa Google, Android może dołączyć do
niej lokalną bazę i ustawienia aplikacji, w tym adres i token Nightscout. Ta kopia trafia na Twoje konto Google,
a nie do autora aplikacji. Klucze z zaszyfrowanego magazynu i lokalna baza czatu
są z niej wyłączone. Kopią zarządzasz w ustawieniach systemu.

## Dane w chmurze (Firebase)

Firebase to usługa Google. Funkcje serwerowe działają w regionie `europe-west1`
(Belgia). Dane w chmurze pojawiają się dopiero po zalogowaniu kontem Google.

### Konto

Przy logowaniu Google aplikacja otrzymuje identyfikator konta, adres e-mail,
nazwę i zdjęcie profilu. Służą one do logowania, parowania rodziny i kontroli
dostępu. Aplikacja nie prosi o dostęp do kontaktów, Gmaila ani Dysku.

Na koncie zapisywane są:

- język, motyw i kraj (kraj wynika z ustawień telefonu, można go usunąć),
- ustawienia synchronizacji: adres Nightscout i wybrane źródła danych.
  Token Nightscout nie jest wysyłany do chmury.

### Funkcje rodzinne

Po sparowaniu dziecka z opiekunem telefon dziecka udostępnia rodzinie:

- posiłki, ich składniki, przebieg i historię,
- katalog składników, porcje i szablony posiłków,
- aktywności, harmonogramy i ich historię,
- listę szybkich produktów do dosładzania,
- wyniki doradcy posiłku,
- zdarzenia stresu z notatkami, wyłącznie po osobnej zgodzie dziecka.

W chmurze są też dane działania rodziny: członkostwo, zaproszenia, plany od
opiekuna, prośby o decyzję i dosładzanie, wiadomości czatu oraz tokeny
powiadomień urządzeń.

**Glukoza i insulina nie są zapisywane w Firebase** (do AI trafiają tylko w
analizie, którą uruchomisz). Opiekun widzi je
bezpośrednio z Nightscout, po wpisaniu adresu i tokenu na własnym telefonie.

Dostęp do danych rodziny mają tylko zatwierdzeni członkowie. Pilnują tego
reguły bezpieczeństwa Firestore po stronie serwera. Samo zaproszenie nie
udostępnia historii.

Wiadomości czatu wygasają po okresie ustawionym dla rodziny: 1 dzień, 7 dni
(domyślnie), 30 dni albo bez wygasania. Przy braku wygasania zostają w chmurze
do usunięcia konta.

### Prywatna kopia w chmurze

Opcjonalna kopia historii dostępna tylko dla Twojego konta. Obejmuje te same
rodzaje danych co udostępnianie rodzinie. Powstaje tylko na Twoje polecenie.

## Usługi zewnętrzne

| Usługa | Kiedy | Co otrzymuje |
|---|---|---|
| Google Firebase | Po zalogowaniu | Dane opisane w sekcji o chmurze |
| Google Gemini (przez Firebase AI) | Gdy uruchomisz funkcję AI z tym dostawcą | Zdjęcie etykiety lub jedzenia, dane posiłku albo dnia do analizy |
| OpenAI / ChatGPT | Gdy wybierzesz tego dostawcę i uruchomisz funkcję AI | Jak wyżej. Łączysz się własnym kluczem API lub kontem ChatGPT |
| Open Food Facts | Gdy zeskanujesz kod kreskowy | Sam numer kodu kreskowego |
| Twój Nightscout | Zawsze, gdy jest skonfigurowany | Zapytania o dane i zapisy wybranych wpisów |

Dane wysyłane do analizy AI nie zawierają imienia, adresu e-mail ani
identyfikatorów Nightscout. Zawierają jednak dane zdrowotne: przebieg glukozy,
insulinę, posiłki i aktywność z analizowanego okresu. Jeśli nie chcesz ich
wysyłać, nie używaj analizy AI. Pozostałe funkcje działają bez niej.

## Zgody

Zanim dane o zdrowiu trafią do chmury lub do AI, aplikacja prosi o wyraźną zgodę:

- **Chmura** — przed pierwszym włączeniem udostępniania rodzinie, zatwierdzeniem
  opiekuna albo utworzeniem prywatnej kopii.
- **AI** — przed pierwszym użyciem analizy posiłku, analizy dnia lub rozpoznawania
  zdjęć. Ta sama zgoda obejmuje automatyczny dobór ikon składników (wysyłana jest
  nazwa i marka). Bez niej ikony nie są dobierane przez AI.

W **Ustawienia → Twoje dane** widać, kiedy udzielono zgody, i można ją cofnąć.
Bez zgody na AI nic nie trafia do dostawcy AI. Bez zgody na chmurę nowe dane
nie są wysyłane do rodziny — czekają na telefonie — i nie da się ponownie włączyć
udostępniania ani kopii. Zgoda jest zapisywana osobno dla każdego konta na
telefonie. Dane już zapisane w chmurze usuwasz, usuwając kopię albo prosząc o
usunięcie konta.

## Jak usunąć dane

| Co | Jak |
|---|---|
| Historia posiłków, aktywności i analiz na telefonie | **Ustawienia → Baza danych → Wyczyść historię i posiłki**. Składniki, porcje i szablony zostają |
| Pojedyncze wpisy | Usuń wpis w historii posiłków, aktywności lub dosładzania |
| Wszystkie dane na telefonie | Wyczyść dane aplikacji w ustawieniach Androida albo odinstaluj aplikację |
| Prywatna kopia w chmurze | **Prywatna kopia w chmurze → Usuń prywatną kopię** |
| Historia czatu | Krótszy okres wygasania. **Czat → Wyczyść moją historię** tylko ukrywa wiadomości u Ciebie; z chmury znikają po okresie wygasania albo z usunięciem konta |
| Dostęp opiekuna | Odłącz konto w ustawieniach rodziny. Opiekun traci dostęp, ale dane już wyświetlone na jego telefonie zostają na tym telefonie |
| Klucz AI | **Ustawienia AI → Usuń zapisany klucz** lub **Odłącz ChatGPT** |
| Konto i wszystkie dane w Firebase | Napisz na **kontakt@diabeatthis.app** z adresu konta. Gotową wiadomość otworzysz w **Ustawienia → Konto Google → Poproś o usunięcie konta**. Usuwamy w ciągu miesiąca. Przy koncie dziecka usuwamy całą rodzinę; prosi o to rodzic lub opiekun prawny. Szczegóły w [polityce prywatności](https://diabeatthis.app/privacy/#delete-account) |

Przed usunięciem możesz zapisać kopię danych: **Ustawienia → Baza danych →
Eksportuj do pliku** (format JSON). Plik eksportu i logi zawierają dane
zdrowotne. Udostępniaj je ostrożnie.

## Dzieci

Funkcje rodzinne są przeznaczone dla dziecka z cukrzycą i jego opiekunów.
Rodzinę i telefon dziecka powinien skonfigurować rodzic lub opiekun prawny. Po
pierwszej konfiguracji dziecko nie może samo odłączyć rodzica.

## Kontakt

Pytania o dane i prośby o ich usunięcie kieruj do administratora wskazanego w
[polityce prywatności](https://diabeatthis.app/privacy/). Nie wysyłaj w
wiadomości tokenów, haseł ani historii leczenia.
