# Kayvni: architektura

Nativní macOS aplikace pro poštu a kalendář. Místo složek ukazuje, co kdo potřebuje, a ke každé konverzaci navrhne další krok, který uživatel potvrdí jednou klávesou. Tenhle dokument říká, jak je postavená a proč.

## Rozhodnutí

| Oblast | Volba | Proč |
|---|---|---|
| Jazyk a UI | Swift 6, SwiftUI, AppKit tam, kde SwiftUI nestačí | Nativní vzhled a výkon; menu bar, panel nad celou obrazovkou a EventKit jsou dostupné jen nativně |
| Úložiště | SQLite přes GRDB, režim WAL | Jeden soubor, stovky tisíc řádků bez serveru, čtení neblokuje zápis |
| Hledání | SQLite FTS5 bez uloženého textu, tokenizer bez diakritiky | Fulltext přes celou poštu lokálně; „nabidka“ najde „nabídka“ |
| Stránkování | Podle pozice (datum, id), nikdy OFFSET | Hluboká stránka je stejně rychlá jako první |
| Pošta | Rozhraní `IncomingMessage`, napojený Gmail API (`NodSync`) | Gmail API má vlákna, štítky a přírůstkovou synchronizaci; IMAP a Microsoft Graph se přidají za stejné rozhraní |
| Kalendář | Události v lokální databázi; synchronizace přes Google Calendar API, EventKit pro ostatní účty | Pozvat lidi a vytvořit odkaz na Google Meet jde jen přes API poskytovatele. EventKit účastníky zapisovat neumí, hodí se jen na čtení a jednoduchý zápis |
| Claude | Claude API přes HTTPS, klíč v Klíčence | Oficiální Swift SDK neexistuje; API klíč je jediná cesta, která obstojí i jako produkt pro další lidi |
| Co jde Claudovi | Jen konverzace s novou příchozí zprávou za posledních 14 dní | Archiv se indexuje lokálně a neposílá se; cena roste s novou poštou, ne s velikostí archivu |
| Fronta | Tabulka `ai_job` v databázi | Ukončení aplikace ani limit API nic neztratí; chyby se opakují s odstupem |
| Bezpečnost návrhů | Claude nic nevykoná, jen navrhuje | Text mailu je cizí vstup; je zabalený a označený jako data a každý krok potvrzuje člověk |

## Moduly

- `Sources/NodCore`: schéma, zápis pošty (`Store.ingest`), seznamy, hledání, výsledky třídění, fronta.
- `Sources/NodAI`: klient Claude API (`ClaudeClient`) a třídění (`TriageEngine`): sestavení dotazu, strukturovaný výstup, opakování, uložení.
- `Sources/NodBench`: zátěžový test úložiště.
- `App/`: SwiftUI aplikace (okno, menu bar, nastavení). Projekt generuje XcodeGen z `App/project.yml`.

## Jak teče pošta

1. Napojení na účet předá dávku zpráv do `Store.ingest`. Známé zprávy jen obnoví příznaky.
2. Zpráva se uloží (hlavička, tělo zvlášť, fulltext) a přepočítá se řádek konverzace.
3. Konverzace s čerstvou příchozí zprávou jde do fronty.
4. `TriageEngine` bere frontu po několika, pošle konverzaci Claudovi a uloží stav, shrnutí, téma a návrh.
5. Seznamy čtou jen tabulku `thread` spojenou s `triage`.

Konverzace, která se od posledního třídění nezměnila, se znovu neposílá (otisk vstupu). Změna promptu zvedne `promptVersion` a staré výsledky se přepočítají.

Text, který je platné UTF-8, se čte jako UTF-8, i když hlavička části uvádí windows-1250 nebo latin-2: Gmail ho tak někdy předá a čtení podle hlavičky dělalo z „Dobrý“ „DobrĂ˝“. Takto poškozená těla z dřívějška opravují migrace `v10`/`v11` (`Mojibake.repair`, po jednotlivých písmenech) včetně fulltextu.

Prázdná odpověď (bez shrnutí a zároveň bez navrženého kroku s popiskem) se neuloží a jde na nový pokus. Spam jen s „Archivovat“ a bez shrnutí je platná odpověď; seznam pak ukáže předmět. Prázdné výsledky uložené dřív, i odpovědi dřív odmítnuté jako prázdné, vrátí do fronty `Store.requeueBlankTriage` při startu.

Klik na konverzaci (nebo šipky, nebo otevření odjinud) ji označí jako přečtenou i v Gmailu. Automatický výběr po načtení nebo archivaci ne.

Přepínač účtů vlevo se ukáže jen s víc než jedním účtem a jde schovat; účet se pak vybírá z hlavičky panelu. Vlastní fotka účtu leží jako čtverec 160 px v `photos/<id>.png` vedle databáze.

Další účet Google se přidává jen čtyřmi kroky přístupu a přihlášením (`AppModel.addingAccount`). Kalendáře se nastaví na hlavní kalendář účtu, podpis se převezme z Gmailu, klíč Claude zůstává; celý úvodní průvodce dostane jen první účet. Levý panel jde roztáhnout za pravý okraj (220–400 bodů, `sidebarWidth`). Horní lišta pošty má vlevo, nad seznamem, tlačítko Nová zpráva a hledání; vpravo jsou tlačítka pro otevřenou konverzaci. Když je okno úzké, lišta schová nejdřív stavový řádek, pak text na Nové zprávě, pak text na přepínači Pošta/Kalendář a nakonec Odpovědět všem a Přeposlat (`TopBar.bar(width:)`). Stavový řádek se ukazuje, jen když se něco děje: stahování, třídění, oznámení nebo chyba. Panel s kontaktem (`ContactSide`) stojí vedle lišty na celou výšku okna, takže lišta končí tam, kde končí konverzace, a její tlačítka jsou nad zprávou, které se týkají. Kalendář má na stejném místě tlačítko Nová událost a pole pro větu (`BarPrimaryButton`, `CalendarBar`). Oprava zařazení („Zařazeno špatně?“) je v konverzaci u řádku, kdo ji roztřídil, a v nabídce pravého tlačítka.

**Dnes** (`Today.swift`, `DayBriefer`, `DayBrief.swift`) je první stránka aplikace a první řádek levého panelu (⌘0). Seznamy bere z místní databáze: konverzace, které čekají na tebe a na druhou stranu, a schůzky dneška a zítřka. Claude z nich jednou denně napíše přehled: jednu větu o dni, až tři body, co nesmí uniknout, až pět konverzací k vyřízení se štítkem proč, poznámky ke schůzkám a koho připomenout. Claude nedostává poštu, jen to, co o konverzacích řeklo třídění (shrnutí, štítek, tón, navržený krok, stáří). Přehled se ukládá do tabulky `day_brief` podle dne a výběru účtu. Sám se napíše při prvním otevření dne a znovu, když se seznamy změnily a přehled je starší než tři hodiny; jinak tlačítkem Aktualizovat. Nepíše se, dokud třídění neskončilo. Odpověď se kontroluje (`DayBriefer.checked`): neznámá id se zahodí. Bez klíče nebo na ukázkových datech stránka seřadí seznamy sama. Volání se účtuje pod účelem `today` (Přehled dne).

**Tabulka zpráv.** Křížek v liště nebo Esc zavře konverzaci (`AppModel.detailClosed`) a seznam se roztáhne přes celou šířku, řádek na konverzaci (`ThreadTableRow`). Klik nebo Enter konverzaci zase otevře, šipky jen posouvají označený řádek a nic neoznačují jako přečtené. Najetí myší nabídne archivaci, smazání a přečtení.

**Tělo zprávy.** Zprávu, která přišla jako HTML, kreslí WebKit tak, jak ji odesílatel sestavil (`MessageBody`, `MailWebView`). Skripty zprávy se nespouštějí, cookies a mezipaměť žijí jen do ukončení aplikace a ve view se načte jen zpráva sama: klik na odkaz otevře prohlížeč, e-mailová adresa novou zprávu v aplikaci, rámce, formuláře a přesměrování nevedou nikam. Obrázky ze sítě se načítají; obrázky vložené přímo ve zprávě (`cid:`) se nestahují a jsou skryté. View je vysoké jako jeho stránka (výšku hlásí vložený skript přes `ResizeObserver`), takže se posouvá celá konverzace; zpráva širší než panel se zmenší na jeho šířku. `HTMLText.document` dá každé zprávě stejný doctype. HTML se čte z databáze až při kreslení (`Store.messageHTML`). U dlouhé konverzace se takhle kreslí jen osm nejnovějších zpráv, starší zůstávají textem, protože každá HTML zpráva má vlastní webový proces. Zpráva bez HTML je prostý text; `Links.attributed` v něm najde webové a e-mailové adresy a udělá z nich odkazy.

**Oznámení.** Co se právě stalo, říkají tmavá oznámení dole u seznamu (`AppModel.toasts`, `ToastStack`): co a s čím (odesílatel a název konverzace), Vrátit a křížek. Skládají se nad sebe, vidět jsou nejvýš tři. Zavřou se sama: za 5 s, s Vrátit za 8 s, s dalším krokem za 12 s, chyba za 15 s; pod kurzorem zůstanou. ⌘Z vrátí nejnovější změnu, která se vrátit dá. Oznámení se stejným klíčem (`Undo.key`) se nahrazují, takže odeslání má jedno: čeká, odesílám, odesláno. Po archivaci nebo jiné změně se ukáže další konverzace na stejném místě seznamu, ne první (`AppModel.advance`).

**Odeslání.** Zpráva odchází až za 10 s (`AppModel.sendDelay`); do té doby lišta dole nabízí Vrátit (i ⌘Z) a zpráva se otevře zpět jako koncept. Další odeslání nebo ukončení aplikace pošle čekající zprávu hned (`sendWaitingNow`, `AppDelegate`). Před odesláním se `SendCheck` zeptá na chybějící předmět a na slova o příloze v textu, který psal majitel (bez citace a podpisu), protože aplikace posílá jen text.

**Odložení a připomenutí.** `thread.snoozedUntil` vyřadí konverzaci ze seznamů zúžených na stav, téma, složku nebo frontu; Odložené v panelu je ukáže. `Store.wakeSnoozed` ji po čase vrátí nahoru (`lastDate` na čas návratu, `note = 'woke'`), nová zpráva od druhé strany odložení ukončí hned. Připomenutí odpovědi (`reply_reminder`, zvonek při psaní nebo nabídka konverzace, která čeká na odpověď) drží Gmailové id konverzace a čas odeslání; `fireReplyReminders` zahodí ta, na která přišla odpověď, a konverzaci bez odpovědi vrátí do Čeká na tebe s `note = 'noReply'`. Obojí spouští `AppModel.wake` dvakrát za minutu. Gmail o odložení neví.

**Rozesílky.** Hlavičky List-Unsubscribe se čtou při ukládání zprávy (`ListUnsubscribe.parse`, sloupec `message.unsubscribe`). Starší poštu dočte `GoogleService.scan` z Gmailu při otevření konverzace; `message.scanned` drží verzi čtení (`Store.scanVersion`). Odhlášení se nejdřív zeptá a řekne jak: žádost podle RFC 8058, kterou aplikace pošle sama (jen přes https, když ji rozesílka nabízí a zpráva prošla DKIM), e-mail z adresy majitele, nebo stránka rozesílky v prohlížeči. Potom nabídne archivaci zbylé pošty od odesílatele. Spam cestu ven nenabízí.

**Pozvánky.** Kalendářní část zprávy (text/calendar; Gmail ji dává jako přílohu, `GmailAPI.message` ji dotáhne) čte `ICS.invite` a ukládá se do `message.invite`. Událost v kalendáři se k pozvánce hledá podle `event.icalUID`. Karta nad zprávou ukáže čas, místo, pořadatele, kolize s jinými událostmi a odpověď; `GoogleCalendarAPI.respond` změní jen odpověď majitele a Google dá vědět pořadateli. Odmítnutá událost zůstává uložená (`event.myResponse = 'declined'`), aby karta znala odpověď, a `Store.events(from:to:)` ji z kalendáře vynechává.

**Odesílatelé bez odpovědi.** Na notifikační adresy se e-mailem neodpovídá. Tlačítko „Nenavrhovat odpovědi“ u návrhu (a v nabídce konverzace) uloží adresu nebo celou doménu do `no_reply_sender`; u sdílených domén jako gmail.com jen adresu (`Store.ownDomain`). `Store.setNoReply` zároveň stáhne nepoužité návrhy odpovědí pro toho odesílatele, stav konverzace nechá. Třídění to pravidlo dostane v zadání a návrh odpovědi zahodí, i kdyby ho Claude vrátil. Pravidla se ruší v Nastavení → Pravidla.

Snímek okna (`-snapshot`) obsah WebKitu nezachytí, proto `Snapshot` přes prázdná místa dokreslí vlastní snímky jednotlivých web view.

Karta návrhu má vedle hlavního kroku i „Archivovat“ (kromě návrhů, které samy archivují): konverzace odejde z Doručené bez odpovědi. Klik do mřížky kalendáře, kterým se zavírají otevřené detaily události, novou událost nezakládá (`CalendarModel.justClosed`); tu založí jen další klik nebo tažení.

Klávesové zkratky (`Shortcuts.swift`) zachytává jeden `NSEvent` monitor hlavního okna dřív než menu a textová pole. Každý příkaz má jednu zkratku, změnit ji jde v Nastavení → Zkratky (uloženo jako `shortcuts` v UserDefaults). Výchozí jsou podle Apple Mail, jen Archivovat je na ⌫. Klávesy bez ⌘ nebo ⌃ fungují, jen když kurzor není v textu. ⌘A/C/V/X/Z v textu dál pracují s textem.

V seznamu jde vybrat víc konverzací: ⌘ přidá nebo ubere jednu, ⇧ vybere rozsah v pořadí seznamu a Esc výběr zruší (`AppModel.picked`). Lišta, zkratky a menu pravého tlačítka pak působí na všechny vybrané a jedno „Vrátit“ vrací všechny. Odpovědět a Přeposlat zůstávají jen pro jednu konverzaci. Menu ukazují ikony díky `.labelStyle(.titleAndIcon)`, bez něj macOS ukáže jen text.

## Volání Claude API

- `POST /v1/messages`, hlavička `anthropic-version: 2026-10-21`.
- Výstup je vynucený schématem (`output_config.format`, `json_schema`), takže se neparsuje volný text.
- Systémový prompt a vlastní pokyny uživatele tvoří stálý začátek dotazu s `cache_control`; proměnlivé věci (dnešní datum, známá témata, konverzace) jsou až za ním.
- `output_config.effort` je `low`. Parametr `thinking` se neposílá, na Claude Opus 5.5 je přemýšlení vždy zapnuté.
- U modelů, které to umí, se posílá `fallbacks: "default"` s hlavičkou `server-side-fallback-2026-07-01`.
- Opakuje se při 408, 409, 429, 5xx a síťové chybě, s ohledem na `retry-after`. Odmítnutí (`refusal`) a useknutá odpověď (`max_tokens`) jsou chyby, ne výsledek.
- Dlouhé zprávy se zkracují s viditelnou značkou v textu, citované starší zprávy se vypouštějí.

## Naměřeno

`swift build -c release --product nod-bench && .build/release/nod-bench 300000`, Mac s M3 Ultra, 300 000 zpráv ve zhruba 100 000 konverzacích:

| Operace | Čas |
|---|---|
| Zápis 300 000 zpráv včetně fulltextu | 39,5 s |
| První stránka veškeré pošty (60 řádků) | 1,0 ms |
| Stránka v hloubce 30 000 řádků | 0,2 ms |
| První stránka podle stavu nebo tématu | do 0,6 ms |
| Počty v postranním panelu | 0,9 ms |
| Otevření konverzace | 0,1 ms |
| Fulltext, velmi časté slovo | 165 ms |
| Fulltext, dvě slova v jednom účtu | 24 ms |
| Zápis 200 nových zpráv (jedna synchronizace) | 23 ms |
| Velikost databáze | 509 MB |

Syntetická data mají malý slovník, takže každé slovo je ve velké části zpráv. Na skutečné poště bude hledání rychlejší.

## Cena třídění

Odhad, ne měření: 100 nových konverzací denně, 2 000 tokenů na vstupu a 500 na výstupu na konverzaci, bez započtení úspory z cache.

| Model | Cena za konverzaci | Za měsíc |
|---|---|---|
| Claude Opus 5.5 (4 / 20 USD za milion tokenů) | 0,018 USD | asi 54 USD |
| Claude Sonnet 5.5 (2 / 10 USD) | 0,009 USD | asi 27 USD |
| Claude Haiku 5.5 (0,10 / 0,50 USD) | 0,00045 USD | asi 1,40 USD |

Model se volí v Nastavení zvlášť pro každou úlohu. Třídění čte každou konverzaci, takže výchozí je Claude Haiku 5.5. Odpověď nebo připomínku pak napíše druhým voláním Claude Sonnet 5.5 (účel `draft`), jen když ji navržený krok potřebuje, asi u třetiny konverzací; Haiku v tom případě nechá `draft` prázdný a do `summary` napíše, co má odpověď říct. Shrnutí lidí a čtení vět pro kalendář jsou na Sonnetu. Textová pole od modelu prochází `ModelText.clean`, který usekne kus JSONu, když se model občas „přeběhne“ do dalšího pole, i s jednoduchými uvozovkami (migrace `v12` tak opravila uložená témata).

## Co ještě není

Napojení Googlu (modul `Sources/NodSync`, v appce `GoogleService` a `OnboardingView`):

- Přihlášení OAuth s PKCE v prohlížeči, návrat na jednorázový server na 127.0.0.1. Klient OAuth (typ Desktop app) si majitel založí v Google Cloud Console. Onboarding ho vede čtyřmi kroky přes osobní režim Googlu (`auth/overview/personal?apis=ws&clientType=desktop&authuser=<adresa>`): ten jedním kliknutím založí projekt se zapnutým Gmailem a Kalendářem a klienta, kterého smí použít jen účet, co ho založil, bez ověření aplikace a bez týdenního odhlašování. Stažený JSON jde do Klíčenky jako `google-client` (klient pro příští přihlášení); po přihlášení si ho účet uloží pod `google-client:<adresa>`, takže každá adresa může mít vlastního klienta a starší účty spadnou na sdíleného. Trvalé přihlášení každého účtu je v Klíčence pod `google:<adresa>`. Když má projekt vypnuté Gmail nebo Calendar API (chyba 403 „has not been used in project“), Kayvni nabídne odkaz, který je v projektu klienta zapne. Rozsahy: `gmail.modify`, `calendar`, `openid email profile`.
- Gmail: první synchronizace načte posledních 60 dní od nejnovějších (`messages.list` + `messages.get`, 8 souběžně, po třiceti do `Store.ingest`), pak každou minutu jen změny přes `history.list`. Gmail dovolí jednomu uživateli 6 000 jednotek kvóty za minutu a celá zpráva stojí 60, takže `GoogleSession.spend` drží volání pod 5 400 jednotkami za klouzavou minutu (zhruba 90 zpráv) a 403 „Quota exceeded“ se opakuje s čekáním až minutu. Přerušené první čtení přeskočí zprávy, které už jsou uložené, a dávka se uloží i když jedna zpráva selže. Kalendáře se synchronizují před poštou, aby dlouhé nebo neúspěšné čtení pošty nenechalo týden prázdný. Záložka Promo v Gmailu zařadí do Newsletterů bez Clauda, Sociální sítě do Oznámení. Archiv, koš, spam a přečteno se zrcadlí do Gmailu i s Vrátit. Odpověď z návrhu a nová zpráva se posílají přes `messages.send` se zpožděním 5 s, během kterého jde odeslání vrátit.
- Google Kalendář: vybrané kalendáře 30 dní zpět a 120 dopředu se zrcadlí do tabulky `event` (`Store.mirrorEvents`, neodeslané místní změny nepřepíše), nové, upravené a smazané události jdou hned do Googlu, s pozvánkami a s odkazem na Meet. Odmítnuté pozvánky se neukazují. Typ z Googlu (`eventType`) je ve sloupci `event.kind`: soustředění je šrafovaný blok se sluchátky, čas mimo kancelář šedý pruh pod bloky celého sloupce, místo práce (domov, kancelář, jinde), narozeniny a jiné celodenní události (`allDay`) jsou štítky nad hodinami. Mimo kancelář, místo práce a narozeniny se nepočítají do kolizí, vytížení ani volna. Týden má sedm dní (víkend užší, jde vypnout v postranním panelu) a hodiny se roztáhnou podle nejranější a nejpozdější události; souběžné události stojí vedle sebe.
- Podpis se při připojení převezme z Gmailu (`settings/sendAs`).
- Ověřeno testy proti napodobené síti (`Tests/NodSyncTests`) včetně skutečného místního serveru pro návrat z přihlášení. Proti skutečnému Googlu neověřeno, dokud majitel nezaloží OAuth klienta.

Blokuje ostatní:

- Živé ověření proti Claude API a Googlu.
- Microsoft 365 a IMAP.
- Notarizace: aplikace je podepsaná Developer ID (no big deals s.r.o.) s hardened runtime, pro spuštění na jiném Macu ji ještě musí ověřit Apple (`notarytool`).

Hotové nad ukázkovými daty: odpovědět, odpovědět všem, přeposlat, přečteno a nepřečteno, archiv, koš, spam, ruční přesun mezi stavy a složkami (Důležité, Newslettery, Oznámení, Spam), pravidla podle odesílatele a opravy třídění, které jdou Claudovi do zadání (posledních 40). Kalendář: listování měsícem a týdny, přehled „Stojí za pozornost“.
Příchozí pošta jde přes složku Příchozí (fronta `ai_job`): u každé konverzace je vidět „Čeká na Clauda“, „Claude čte…“ nebo „Třídění se nepovedlo“ s možností zkusit znovu. Konverzace s nepovedeným tříděním z fronty odejde, jakmile ji majitel archivuje (`Store.inQueue`). Bez klíče se ukázková pošta třídí připravenými odpověďmi (`DemoTransport`) a výsledek to přizná. Kontaktní panel u konverzace: firma, role, telefon z podpisu, tykání a vykání (odhad z pozdravů a sloves v `Formality`, Claude ho může upřesnit), graf zpráv po měsících, medián doby odpovědi obou stran, kdo začíná, kdy píše, nálada posledních konverzací (`tone` z třídění) a další lidé ze stejné firemní domény (index na `fromDomain`). Dál souhrn od Clauda (`PersonSummarizer`, uložený v `contact_note`), rozjeté konverzace, schůzky a statistika pošty; složení profilu trvá u odesílatele s 21 000 zprávami 116 ms a běží mimo hlavní vlákno.

Spotřeba Claude API: každé zodpovězené volání (i odmítnuté nebo useknuté, i ta se platí) zapíše `ClaudeClient.onUsage` do tabulky `api_usage` s modelem, účelem (třídění, shrnutí lidí, čtení události z věty), tokeny po druzích a cenou v USD podle ceníku z 29. 11. 2026 (`Pricing`, včetně levnějšího čtení z cache a dražšího pásma Haiku 5.5 nad 100 000 tokenů). Cena se ukládá k volání, pozdější změna ceníku historii nepřepíše. Ukázkové třídění bez klíče se nepočítá. Záložka Spotřeba v Nastavení ukazuje dnešek, tento a minulý měsíc, graf po dnech, rozpad podle účelu a modelu.

Návrh „Přidat do kalendáře“ nese konkrétní události (`Proposal.events`: název, den, začátek, délka, místo, poznámka, příznak „čas odhadl Claude“). Panel je ukáže jako kartičky s datem, místem, účtem a tím, jestli je v tu dobu volno; každou jde odškrtnout a tlačítko říká, kolik událostí přidá. Potvrzení události opravdu zapíše do lokálního kalendáře s odkazem na konverzaci (`event.threadId`), lišta dole řekne co přibylo s tlačítky Ukázat a Vrátit, a konverzace pak ukazuje „Přidány 2 události do kalendáře“.

Nastavení je standardní okno macOS se záložkami Obecné (spuštění po přihlášení, mini aplikace v liště, potvrzení smazání, panel s kontaktem), Účty, Podpisy, Claude (klíč v Klíčence s ověřením přes `GET /v1/models`, který nespotřebuje tokeny, model a odhad ceny, vlastní pokyny), Pravidla (pravidla podle odesílatele a opravy třídění, obojí jde smazat) a Pokročilé (umístění a velikost databáze, obnova ukázky). Ukazuje jen volby, které opravdu fungují.

Základní funkce pošty, které chybí:

- Přílohy: zobrazení, uložení, přiložení k nové zprávě.
- Zobrazení HTML zpráv a obrázků v nich (zatím jen prostý text).
- Skrytá kopie, více podpisů na účet, odložené odeslání a vrácení odeslané zprávy.
- Upozornění na novou poštu, odložení zprávy na později.
- Filtry v hledání (od koho, období, s přílohou).
- Klávesové zkratky kromě Enter, šipek a Cmd+N; tisk.

Základní funkce kalendáře, které chybí:

- Opakované a celodenní události, připomenutí, časová pásma.
- Posun a změna délky existující události tažením; denní a měsíční pohled; víkend.
- Odpověď na pozvánku odeslaná organizátorovi, stav odpovědí pozvaných, volno a obsazeno u pozvaných.
- Skutečné pozvánky a odkaz na Google Meet (potřebují Google Calendar API).
- Upozornění na schůzku.

Ostatní:

- Tmavý vzhled. Okno je vždy světlé, podle prototypu.
- Zpětné roztřídění starší pošty přes Batch API (poloviční cena).
- Sandbox a notarizace.

## Příkazy

Ladicí přepínače aplikace: `-demo` (nová ukázková data), `-startView calendar`, `-box all`, `-compose`, `-select <název události>`, `-addText "…"`, `-snapshot <cesta>` (uloží okno pošty a kalendáře jako PNG, bez přepnutí na aplikaci), `-snapshotSettings <cesta>` (uloží každou záložku Nastavení), `-thread <začátek předmětu>` (vybere konverzaci), `-confirm` (s `-thread` potvrdí její návrh).

```
swift test                                   # jednotkové testy
swift build -c release --product nod-bench   # zátěžový test
cd App && xcodegen generate && xcodebuild -project Kayvni.xcodeproj -scheme Kayvni -derivedDataPath ../.build/xcode build
open .build/xcode/Build/Products/Debug/Kayvni.app
tools/install.sh                             # podepsaná Release do /Applications
tools/release.sh 0.2.0 [poznámky.txt]       # notarizace, DMG a zip, appcast, GitHub Release
```

Aktualizace: Sparkle 2 čte jednou denně `releases/latest/download/appcast.xml`, stáhne `Kayvni.zip` na pozadí a nainstaluje ho při ukončení. Feed mají jen buildy z `tools/release.sh` (`KAYVNI_FEED_URL`), takže build ze zdrojáků se sám nepřepíše. Aktualizace podepisuje EdDSA klíč `kayvni` v Klíčence; jeho veřejná půlka je `SUPublicEDKey` v `App/project.yml`. Bez něj už nainstalované kopie nové verze nepřijmou, takže musí mít zálohu.

Ikona se kreslí skriptem `tools/make-icon.swift` (hlava nad šipkou a její světlá kopie o kus výš: právě kývla).
