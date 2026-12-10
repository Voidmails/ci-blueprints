# Integrationspraktik

> **Kompetenz HZ4:** Bestimmen einer geeigneten Integrationspraktik und Festhalten dieser in der
> Dokumentation.

Dieses Dokument legt fest, **wie Code bei Voidmails integriert wird**: wann Änderungen
zusammengeführt werden, welche automatischen Prüfungen vorher bestanden sein müssen und welche
Regeln für das Team gelten. Wie der Code danach auf die Server kommt, beschreibt
[Deployment-Praktik](deployment-praktik.md).

## 1. Ausgangslage

| | |
|---|---|
| Anwendungen | Backend (NestJS) und Frontend (Flutter Web) in einem Repository, Landingpage (React) und Mailserver je in einem eigenen Repository |
| Team | kleines Team, mehrere Personen arbeiten gleichzeitig am selben Repository |
| Plattform | GitHub (Repositories, Pull Requests, GitHub Actions), Images in der GitHub Container Registry (GHCR) |
| Umgebungen | `staging` (Test) und `production` auf einem Hetzner-Server |
| Pipeline | zentral im Repository `ci-blueprints`, von allen Projekten mit `@v2` eingebunden |

## 2. Anforderungen an die Integrationspraktik

Die Praktik wurde an diesen Kriterien gemessen:

| # | Kriterium | Warum es wichtig ist |
|---|---|---|
| K1 | **Integrierbarer Stand jederzeit**: `dev` und `main` bauen und bestehen die Tests immer | Staging und Produktion werden direkt aus diesen Branches erstellt |
| K2 | **Schnelles Feedback**: Ergebnis innerhalb weniger Minuten nach einem Push | Fehler werden behoben, solange die Änderung noch präsent ist |
| K3 | **Kleine, häufige Integrationen** statt grosser Merges | weniger Merge-Konflikte, Fehler lassen sich einer Änderung zuordnen |
| K4 | **Vier-Augen-Prinzip**: jede Änderung wird vor dem Merge angesehen | Qualität und Wissensaustausch im Team |
| K5 | **Wenig Wartungsaufwand**: eine Pipeline für alle Repositories | vier Repositories sollen nicht vier Pipelines bedeuten |
| K6 | **Keine Secrets im Klartext** im Repository | Secrets liegen verschlüsselt im Git (SOPS), ein Fehler darf nicht durchrutschen |
| K7 | **Kostenlos und ohne eigene Build-Server** | Schulprojekt, keine eigene Infrastruktur für die CI |

## 3. Betrachtete Varianten

| Variante | Beschreibung | Vorteile | Nachteile | Bewertung |
|---|---|---|---|---|
| **A. Trunk-Based Development** | alle arbeiten direkt auf `main`, sehr kurze oder keine Branches, unfertige Funktionen hinter Feature-Flags | maximale Integrationshäufigkeit, kaum Merge-Konflikte | braucht Feature-Flags und viel Disziplin; ohne PR kein Review vor dem Merge (K4); keine getrennte Staging-Linie | ungeeignet: K4 und das Staging-Konzept nicht erfüllt |
| **B. Klassischer GitFlow** | `develop`, `feature/*`, `release/*`, `hotfix/*`, `main` | klare Rollen, gut für geplante Releases | viele langlebige Branches, Release-Branches verzögern die Integration (K3), aufwendig für ein kleines Team | zu schwergewichtig |
| **C. Feature-Branches + Pull Requests, Umgebungs-Branches `dev` / `main`** | kurzlebige Feature-Branches, Integration per PR in `dev` (Staging), Freigabe per PR `dev` → `main` (Produktion) | Review vor jedem Merge, automatische Prüfung jedes PR, Staging vor Produktion, einfach verständlich | zwei Merge-Schritte bis Produktion | **gewählt** |
| **D. Periodische Integration** (z. B. nächtlicher Build) | Code wird gesammelt und einmal täglich gebaut und getestet | wenig CI-Läufe | Feedback erst am nächsten Tag (K2), defekter Stand kann auf `dev` landen (K1) | ungeeignet |

Als Werkzeug wurden **GitHub Actions**, **GitLab CI** und **Jenkins** verglichen. GitHub Actions
wurde gewählt, weil der Code bereits auf GitHub liegt, keine eigene Infrastruktur nötig ist (K7)
und **wiederverwendbare Workflows** (`workflow_call`) eine zentrale Pipeline für alle Repositories
ermöglichen (K5). Jenkins bräuchte einen eigenen Server, GitLab CI einen Umzug der Repositories.

## 4. Entscheid

> **Voidmails integriert kontinuierlich über kurzlebige Feature-Branches und Pull Requests in
> `dev`.** Jeder Pull Request wird automatisch gebaut und getestet. Gemergt wird erst, wenn die
> Prüfung `ci-ok` grün ist und eine zweite Person den PR freigegeben hat. `main` enthält nur
> Stände, die vorher über `dev` auf Staging liefen. Eine Version für die Produktion entsteht erst
> durch ein Release-Tag `vX.Y.Z` auf `main`.

**Begründung pro Kriterium**

| Kriterium | So wird es erfüllt |
|---|---|
| K1 integrierbarer Stand | Branch-Regeln auf `dev` und `main`: kein direkter Push, Merge nur per PR mit grünem `ci-ok` |
| K2 schnelles Feedback | CI startet bei jedem Push auf einen PR; im Monorepo wird nur der geänderte Teil geprüft; veraltete Läufe desselben PR werden abgebrochen |
| K3 kleine Integrationen | Teamregel: ein Branch pro Aufgabe, Lebensdauer höchstens wenige Tage, regelmässig `dev` einmergen |
| K4 Vier-Augen-Prinzip | PR-Review durch mindestens eine andere Person; für Produktion zusätzlich die Freigabe im GitHub-Environment |
| K5 wenig Wartung | Build-, Test- und Prüflogik liegen nur in `ci-blueprints`; jedes Projekt hat eine kurze `ci.yml` |
| K6 keine Secrets im Klartext | CI bricht ab, wenn eine `deploy/*/secrets.yaml` nicht mit SOPS verschlüsselt ist |
| K7 kostenlos | GitHub Actions mit GitHub-gehosteten Runnern (im kostenlosen Kontingent) |

## 5. Ablauf

```mermaid
flowchart LR
    A["feature/xyz<br/>(Branch pro Aufgabe)"] -->|Pull Request| B{"CI-Prüfung<br/>+ Review"}
    B -->|rot| A
    B -->|"grün (ci-ok) + Freigabe"| C["dev"]
    C -->|automatisch| S[("Staging")]
    C -->|"Pull Request dev → main<br/>(CI-Prüfung + Review)"| D["main"]
    D -->|"Release-Tag vX.Y.Z"| R["Release"]
    R -->|"nach Freigabe"| P[("Produktion")]
```

1. **Branch erstellen** von `dev`, z. B. `feature/login-rate-limit` oder `fix/cors-header`.
2. **Klein committen und pushen**, mindestens täglich.
3. **Pull Request in `dev`** öffnen. Die CI läuft sofort und bei jedem weiteren Push.
4. **Review**: eine andere Person prüft den Code, Rückmeldungen werden im selben PR umgesetzt.
5. **Merge**, sobald `ci-ok` grün ist und das Review freigegeben ist. Der Branch wird gelöscht.
   Der Merge löst automatisch das Deployment auf Staging aus.
6. **Release**: Ist Staging in Ordnung, wird ein Pull Request `dev` → `main` geöffnet. Er
   durchläuft dieselbe CI. Der Merge selbst liefert noch nichts aus: Erst ein Release mit dem Tag
   `vX.Y.Z` auf `main` (GitHub Release) startet das Produktions-Deployment, das noch freigegeben
   werden muss.

## 6. Qualitätstore (Quality Gates)

Jeder Pull Request muss diese automatischen Prüfungen bestehen:

| Prüfung | Backend / Landingpage | Frontend (Flutter) | Mailserver |
|---|---|---|---|
| Abhängigkeiten reproduzierbar installieren | `npm ci` (Lockfile) | `flutter pub get` | – |
| Code-Stil / statische Analyse | `npm run lint` | `dart format` (Prüfung), `flutter analyze` | – |
| Automatische Tests | `npm test` | `flutter test` | – |
| Build | `npm run build` | `flutter build web` | Docker-Image wird gebaut |
| Secrets verschlüsselt | alle `deploy/*/secrets.yaml` müssen SOPS-verschlüsselt sein | ebenso | ebenso |
| Sammelprüfung | **`ci-ok`**: grün, wenn keine der obigen Prüfungen fehlgeschlagen ist | ebenso | ebenso |

Dazu kommen die **manuellen Tore**:

- Review durch mindestens eine andere Person (Branch-Regel *Require a pull request*)
- für Produktion zusätzlich die Freigabe des Deployments im GitHub-Environment `production`

Die Sammelprüfung `ci-ok` ist die einzige Pflichtprüfung in den Branch-Regeln. So bleibt die
Regel in allen Repositories gleich, und übersprungene Teile (z. B. Frontend, wenn nur das Backend
geändert wurde) blockieren den Merge nicht.

## 7. Technische Umsetzung

| Baustein | Datei | Aufgabe |
|---|---|---|
| CI für Node-Projekte | `.github/workflows/node-ci.yml` | Install, Lint, Test, Build |
| CI für Flutter | `.github/workflows/flutter-ci.yml` | Format, Analyze, Test, Web-Build |
| Image bauen | `.github/workflows/docker-publish.yml` | Docker-Build mit Cache; nach dem Merge Push nach GHCR (beim Mailserver im PR auch als Prüfung) |
| Projekt-Workflow | `examples/consumers/*/ci.yml` | Vorlage pro Projekt; ruft die Bausteine mit `@v2` auf |
| Selbsttest | `.github/workflows/test-templates.yml` | prüft die Bausteine selbst bei jeder Änderung an `ci-blueprints` |
| Updates | `.github/dependabot.yml` | wöchentliche Updates der verwendeten Actions |

Weitere Punkte der Umsetzung:

- **Änderungserkennung im Monorepo:** Der Job `changes` vergleicht den PR mit dem Zielbranch.
  Wurde nur `backend/` geändert, laufen nur die Backend-Prüfungen. Änderungen an `.github/` oder
  `.sops.yaml` prüfen beide Teile.
- **Abbruch veralteter Läufe:** Ein neuer Push auf denselben PR bricht den laufenden CI-Lauf ab
  (`concurrency` mit `cancel-in-progress`).
- **Versionierte Pipeline:** Die Projekte verwenden `@v2`. Nicht brechende Verbesserungen werden
  als neue Version getaggt und `v2` nachgeführt; brechende Änderungen bekommen `v3`. So
  verändert eine Anpassung an der Pipeline kein Projekt ungeplant.
- **Minimale Rechte:** Jeder Job erhält nur die nötigen Berechtigungen (`contents: read`,
  `packages: write` nur beim Image-Build).

## 8. Regeln für das Team

1. Kein direkter Push auf `dev` oder `main`; immer über einen Pull Request.
2. Ein Branch pro Aufgabe, Name `feature/…` oder `fix/…`, Lebensdauer höchstens wenige Tage.
3. Mindestens einmal täglich pushen; `dev` regelmässig in den eigenen Branch mergen.
4. Ein PR wird erst zum Review angefragt, wenn `ci-ok` grün ist.
5. Eine rote CI auf `dev` oder `main` hat Vorrang vor neuer Arbeit.
6. Neue Funktionen bringen Tests mit; ein Fix bringt einen Test mit, der den Fehler zeigt.
7. Secrets nur mit `sops` bearbeiten (siehe [secrets.md](secrets.md)), nie im Klartext committen.
8. Releases nur über ein neues Tag `vX.Y.Z` auf `main`; ein Tag wird nie verschoben oder
   wiederverwendet.

## 9. Grenzen und Ausblick

- **Keine Tests über mehrere Dienste hinweg:** Backend und Frontend werden je für sich getestet.
  Ein End-to-End-Test gegen Staging (z. B. mit Playwright) wäre der nächste Schritt.
- **Keine Mindest-Testabdeckung:** Die Abdeckung wird nicht erzwungen. Ein Schwellwert in
  `npm test` bzw. `flutter test --coverage` liesse sich ergänzen.
- **Abhängigkeits- und Sicherheitsprüfungen:** Dependabot hält bisher nur die Actions aktuell.
  Für `npm`, `pub` und die Docker-Basisimages könnten weitere Dependabot-Einträge sowie
  `npm audit` oder CodeQL folgen.
