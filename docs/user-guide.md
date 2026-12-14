# Uživatelská příručka

Interní AI platforma viberator: chat s AI, tvorba interních aplikací
pomocí builder agenta a sdílený git. Tahle příručka je pro běžné
uživatele; administrátorské a provozní postupy jsou v
[admin-guide.md](admin-guide.md) a [operator-guide.md](operator-guide.md)
(anglicky). Dokumentace je také na
https://docs.vib.xmob.cz (po přihlášení).

## Přístup a přihlášení

1. O přístup požádej na https://access-approval.vib.xmob.cz —
   vyplníš jméno, e-mail, požadovanou roli a důvod. Samotná žádost
   účet nevytvoří, schvaluje ji administrátor.
2. Po schválení ti administrátor předá dočasné heslo (jinou cestou
   než e-mailem, platforma zatím e-maily neposílá).
3. Otevři libovolnou službu platformy, třeba chat
   https://chat.vib.xmob.cz. Přesměruje tě na přihlášení Keycloak
   (auth.vib.xmob.cz). Přihlas se uživatelským jménem a dočasným
   heslem.
4. Při prvním přihlášení si nastavíš vlastní heslo (alespoň 12 znaků,
   velké a malé písmeno a číslice) a zapneš dvoufázové ověření (MFA):
   naskenuj QR kód aplikací typu Google Authenticator / Microsoft
   Authenticator / 1Password a zadej vygenerovaný kód. Bez MFA se
   dál nedostaneš, platí to pro všechny.
5. Stejný účet a MFA pak platí pro všechny služby platformy:
   chat, Forgejo, builder i aplikace. Přihlášení se sdílí, takže
   další služby už většinou heslo nechtějí.

Role, které můžeš dostat:

- **ai-user** — chat, čtení v Forgeju, používání aplikací, ke kterým
  máš přístup.
- **ai-builder** — navíc builder agent a zápis do repozitářů
  aplikací; můžeš tedy nechat vyrábět aplikace.
- K jednotlivým aplikacím se přístup dává zvlášť (skupiny
  `app-<název>-user`); když aplikaci nevidíš nebo tě odmítne, požádej
  administrátora o zařazení.

Přístup může mít nastavenou platnost. Po vypršení nebo odebrání se
účet vypne a klíče zruší; o prodloužení požádej administrátora
dopředu.

## Chat (Open WebUI)

- Adresa: https://chat.vib.xmob.cz
- Modely vybíráš nahoře v chatu. Nabídka odpovídá tomu, co platforma
  právě poskytuje přes interní gateway (např. gpt-6-sol,
  gpt-5.6-sol); vlastní API klíče ani vlastní endpointy si přidat
  nejde, záměrně — veškerý přístup k LLM jde řízeně přes platformu.
- Do chatu můžeš nahrávat soubory a pracovat s nimi v konverzaci.
- Platí denní limit tokenů sdílený pro chat; když se vyčerpá, chat
  do dalšího dne neodpovídá. Není to chyba tvého účtu, obrať se na
  administrátora.
- Nepiš do chatu hesla, klíče ani citlivá data, která do interní
  platformy nepatří. Konverzace se logují na úrovni metadat
  (kdo, kdy, kolik tokenů); detailní logování promptů se zapíná jen
  vědomě pro konkrétní účely.

## Builder agent: aplikace na zadání

Jen pro roli ai-builder. Adresa: https://builder.vib.xmob.cz
(přihlášení stejné jako všude; bez role builder tě odmítne).

1. Popiš agentovi, jakou interní aplikaci potřebuješ: co má dělat,
   kdo ji bude používat, s jakými daty a případně na jaké interní
   API se má napojit. Čím konkrétnější zadání, tím lepší výsledek.
2. Agent aplikaci vytvoří v jednotné šabloně platformy (webová
   aplikace s vlastním přihlášením přes Keycloak, vlastní databází a
   úložištěm souborů), otestuje ji a připraví náhled / pull request.
   Z pravidel šablony se vystoupit nedá — to je záměr, drží to
   bezpečnost a provozní jednoduchost.
3. Zkontroluj výsledek a schval publikování. Bez schváleného pull
   requestu se nic nenasadí do provozu.
4. Po nasazení běží aplikace na vlastní adrese
   `https://<název>.vib.xmob.cz`; přístup k ní mají jen uživatelé ve
   skupině dané aplikace.
5. Úpravy zadávej stejně: popiš změnu, agent připraví další verzi,
   ty schválíš.

Builder je v pilotu jeden sdílený pro všechny stavitele, takže
současná práce více lidí se může ovlivňovat; domluvte se, kdo právě
staví. Agent má denní limit tokenů; při vyčerpání počkej na další
den nebo se obrať na administrátora.

## Forgejo (git, issues, CI)

- Adresa: https://git.vib.xmob.cz, přihlášení přes Keycloak.
- Repozitáře aplikací jsou v organizaci `ai-platform`. Jako ai-user
  je můžeš číst, jako ai-builder do nich zapisovat přes pull
  requesty.
- Issues slouží k zadávání a sledování práce na aplikacích; CI
  automaticky staví a kontroluje každou změnu.
- Lokální účet ani vlastní registrace neexistují; když tě Forgejo
  odmítne, zkontroluj, že jsi přihlášený přes Keycloak, a případně
  se obrať na administrátora.

## Publikované aplikace

- Každá aplikace má adresu `https://<název>.vib.xmob.cz` a vlastní
  přihlášení přes Keycloak. Vidíš jen aplikace, ke kterým máš
  skupinu; ostatní tě odmítnou i po přihlášení.
- Schvalovací aplikace https://access-approval.vib.xmob.cz je
  zároveň vzorová první aplikace platformy.

## Pravidla a limity

- Účet je osobní, nesdílej heslo ani MFA kódy.
- Denní tokenové limity chrání sdílené předplatné LLM; plýtvání
  (nekonečné smyčky, obří dávky) omezuje ostatní.
- Data aplikací jsou oddělená per aplikace (vlastní databáze a
  úložiště); co do aplikace nahraješ, vidí jen její uživatelé a
  administrátoři platformy.
- Platforma běží v pilotním režimu na jednom serveru: krátké výpadky
  při údržbě jsou možné, zálohy běží denně mimo server.

## Kam se obrátit

- Přístup, role, limity, zapomenuté heslo/MFA: administrátor
  platformy (schvaluje žádosti v access-approval).
- Chyba aplikace: issue v jejím repozitáři ve Forgeju.
- Chat/builder neodpovídá a není to limitem: nahlas administrátorovi
  čas a co jsi dělal, pomůže to v logách.
