# Deployment-Praktik

> **Kompetenz HZ5:** Bestimmen und Dokumentieren einer geeigneten Deployment-Praktik.

Dieses Dokument legt fest, **wie Voidmails ausgeliefert wird**: welche Deployment-Strategie gilt,
wann welche Umgebung aktualisiert wird, wie Konfiguration und Secrets auf den Server kommen und
wie bei einem Fehler zurückgerollt wird. Wie Änderungen vorher integriert und geprüft werden,
beschreibt [Integrationspraktik](integrationspraktik.md).

## 1. Ausgangslage

| | |
|---|---|
| Zielsystem | ein Hetzner-Server (Ubuntu), Docker Compose, Traefik als Reverse Proxy mit automatischem HTTPS |
| Umgebungen | `staging` (`staging.`, `app.staging.`, `api.staging.voidmails.com`) und `production` (`voidmails.com`, `app.`, `api.`) auf demselben Server, je als eigenes Compose-Projekt |
| Dienste | `backend`, `frontend`, `landing`, `mailserver` (nur Produktion) |
| Artefakte | Docker-Images in der GitHub Container Registry (`ghcr.io/voidmails/<dienst>`) |
| Kein | Kubernetes, kein Load Balancer, keine zweite Maschine |

## 2. Anforderungen an die Deployment-Praktik

| # | Kriterium | Warum es wichtig ist |
|---|---|---|
| D1 | **Vollautomatisch**: keine Befehle von Hand auf dem Server | Fehlerquelle Mensch, Nachvollziehbarkeit |
| D2 | **Reproduzierbar**: jede Version ist eindeutig identifizierbar und erneut auslieferbar | Fehleranalyse und Rollback |
| D3 | **Schnelles, sicheres Rollback**, im Fehlerfall automatisch | kurze Störungen |
| D4 | **Produktion nur mit Freigabe**, Staging ohne Wartezeit | Testen auf Staging, kontrollierte Releases |
| D5 | **Nur der geänderte Dienst** wird angefasst | ein Frontend-Release darf das Backend nicht stören |
| D6 | **Konfiguration und Secrets** sind versioniert und gehören zur ausgelieferten Version | Code und Konfiguration passen immer zusammen |
| D7 | **Passend zu einem Server**: wenig Ressourcen, wenig Betriebsaufwand | ein kleiner Server, betreut von einem kleinen Team |
| D8 | **Sicher**: CI darf auf dem Server nur deployen, sonst nichts | ein geleakter Schlüssel darf den Server nicht kompromittieren |

## 3. Betrachtete Varianten

### 3.1 Auslieferungsmodell

| Variante | Beschreibung | Bewertung |
|---|---|---|
| Manuelles Deployment | jemand verbindet sich per SSH und startet die neue Version von Hand | widerspricht D1 und D2 |
| Continuous Delivery | jede Version ist automatisch auslieferbar, das Ausliefern selbst wird freigegeben | passt für Produktion (D4) |
| Continuous Deployment | jede integrierte Version geht ohne Freigabe live | passt für Staging (D4) |

### 3.2 Deployment-Strategie

| Strategie | Ablauf | Vorteile | Nachteile auf einem Server | Bewertung |
|---|---|---|---|---|
| **Recreate pro Dienst mit Health-Check und automatischem Rollback** | alter Container wird durch den neuen ersetzt, danach wird auf den Health-Check gewartet; schlägt er fehl, wird die vorherige Version wiederhergestellt | einfach, wenig Ressourcen, jeder Dienst einzeln | wenige Sekunden Unterbruch beim Wechsel | **gewählt** |
| Rolling Update | Instanzen werden nacheinander ersetzt | kein Unterbruch | braucht mehrere Instanzen pro Dienst und Orchestrierung (z. B. Kubernetes, Swarm) | zu aufwendig |
| Blue-Green | neue Version läuft parallel, Umschalten im Proxy | kein Unterbruch, sofortiges Zurückschalten | doppelte Ressourcen pro Dienst, Umschaltlogik nötig | später möglich (siehe Kap. 9) |
| Canary | kleiner Teil der Nutzer erhält die neue Version | Risiko gestaffelt | braucht Traffic-Splitting und Metriken zur Bewertung | für die Projektgrösse übertrieben |

### 3.3 Anstoss des Deployments

| Variante | Beschreibung | Bewertung |
|---|---|---|
| **Push** | die CI verbindet sich nach dem Build per SSH zum Server und startet das Deployment | **gewählt**: einfach, Ergebnis direkt in der CI sichtbar, Freigabe über GitHub-Environments |
| Pull (z. B. Watchtower, GitOps-Agent) | ein Prozess auf dem Server holt neue Images selbst | kein SSH von aussen nötig, aber Freigaben, Rollback und Rückmeldung an die CI sind schwerer umzusetzen |

## 4. Entscheid

> **Staging wird kontinuierlich deployed (Continuous Deployment), Produktion kontinuierlich
> ausgeliefert mit manueller Freigabe (Continuous Delivery).** Die CI liefert per SSH an den
> Server. Jeder Dienst wird einzeln ersetzt (Recreate). Danach wird auf seinen Health-Check
> gewartet; schlägt er fehl, werden Image **und** Konfiguration automatisch auf die vorherige
> Version zurückgesetzt.

**Begründung pro Kriterium**

| Kriterium | So wird es erfüllt |
|---|---|
| D1 automatisch | Merge in `dev` bzw. `main` löst Build und Deployment aus; auf dem Server läuft nur `deploy.sh` |
| D2 reproduzierbar | jedes Image trägt den Commit-SHA als Tag (unveränderlich); dieselbe Version lässt sich jederzeit erneut ausliefern |
| D3 Rollback | automatisch bei fehlgeschlagenem Health-Check; manuell durch erneutes Ausführen eines älteren Deploy-Jobs |
| D4 Freigabe | GitHub-Environment `production` mit Pflicht-Reviewern; `staging` ohne Freigabe |
| D5 nur ein Dienst | `docker compose up --no-deps <dienst>`; die anderen Container bleiben unberührt |
| D6 Konfiguration | `deploy/<umgebung>/values.yaml` und SOPS-verschlüsselte `secrets.yaml` aus demselben Commit wie das Image |
| D7 ein Server | kein Orchestrator, keine doppelten Container; Docker Compose und Traefik genügen |
| D8 sicher | der Deploy-Schlüssel darf auf dem Server nur `deploy.sh` ausführen; der Server-Schlüssel ist fest hinterlegt (kein blindes Vertrauen beim Verbindungsaufbau) |

**Bewusst in Kauf genommen:** Beim Wechsel ist der betroffene Dienst einige Sekunden nicht
erreichbar. Für ein Projekt dieser Grösse ist das vertretbar; Kapitel 9 zeigt, wie es ohne
Unterbruch ginge.

## 5. Ablauf eines Deployments

```mermaid
sequenceDiagram
    participant Dev as Entwickler
    participant GH as GitHub Actions
    participant Reg as GHCR
    participant S as Server (deploy.sh)
    Dev->>GH: Merge in dev (bzw. main)
    GH->>GH: Docker-Image bauen
    GH->>Reg: Push ghcr.io/voidmails/backend:commit-sha
    Note over GH: Produktion: wartet auf Freigabe
    GH->>S: SSH (fester Host-Key): deploy.sh backend SHA staging + Konfiguration (verschlüsselt)
    S->>S: secrets.yaml entschlüsseln, Konfiguration schreiben
    S->>Reg: Image mit diesem SHA holen
    S->>S: Container ersetzen, auf Health-Check warten (max. 180 s)
    alt gesund
        S-->>GH: OK, Deploy-Job grün
    else nicht gesund
        S->>S: vorherige Version + Konfiguration wiederherstellen
        S-->>GH: Fehler, Deploy-Job rot
    end
```

| Auslöser | Ziel | Freigabe |
|---|---|---|
| Merge in `dev` | `staging` | keine, läuft sofort |
| Merge in `main` | `production` | Freigabe durch eine berechtigte Person im laufenden Workflow |
| Pull Request | – | kein Deployment, nur CI |

Die Regeln sind in GitHub hinterlegt: Das Environment `staging` erlaubt nur den Branch `dev`, das
Environment `production` nur `main` und verlangt Reviewer.

## 6. Bausteine im Detail

### 6.1 Artefakte und Versionierung

- Jeder Build erzeugt `ghcr.io/voidmails/<dienst>:<voller Commit-SHA>`. Dieser Tag wird nie
  überschrieben; damit ist jederzeit klar, welcher Code läuft.
- Zusätzlich zeigt `latest` auf den neuesten Build von `main`. Deployments verwenden immer den
  SHA, nie `latest`.
- Für die Produktion wird aus dem Merge-Commit auf `main` ein eigenes Image gebaut. Es enthält
  denselben Code, der auf Staging getestet wurde.

### 6.2 Auf dem Server: `servers/deploy.sh`

Das Skript ist das Einzige, was die CI auf dem Server ausführen darf. Es:

1. prüft die Eingaben (Dienst, Tag, Umgebung) und sperrt die Umgebung gegen gleichzeitige
   Deployments (`flock`);
2. entschlüsselt `secrets.yaml` mit dem age-Schlüssel des Servers und schreibt die Konfiguration
   (`env/<umgebung>/<dienst>.env` bzw. `config/<umgebung>/<dienst>.json`);
3. trägt den neuen Image-Tag ein und holt das Image (`docker compose pull`); schlägt das fehl,
   bleibt alles unverändert;
4. ersetzt nur diesen Dienst und wartet auf den Health-Check (`docker compose up -d --no-deps --wait`);
5. stellt bei einem Fehler den vorherigen Tag **und** die vorherige Konfiguration wieder her und
   meldet den Fehler an die CI;
6. protokolliert jedes Deployment mit Ergebnis in `deploy-history.log`.

### 6.3 Health-Checks

Jeder Dienst definiert einen Health-Check in `servers/docker-compose.yml`; ohne ihn gibt es kein
Deployment. Das Backend antwortet auf `GET /health`, Frontend und Landingpage auf `/healthz`. Das
Backend bricht beim Start ab, wenn eine Pflicht-Variable fehlt. So fällt eine falsche
Konfiguration schon beim Deployment auf und wird zurückgerollt, statt erst im Betrieb Fehler zu
verursachen.

### 6.4 Konfiguration und Secrets

| Art | Ort | Auf dem Server |
|---|---|---|
| Einstellungen | `deploy/<umgebung>/values.yaml` im Projekt-Repository | Teil der Umgebungsvariablen des Containers |
| Secrets | `deploy/<umgebung>/secrets.yaml`, mit SOPS verschlüsselt | erst auf dem Server entschlüsselt, Datei nur für `deploy` lesbar |
| Öffentliche Frontend-Einstellungen | `frontend/deploy/<umgebung>/values.yaml` | als `/config.json` ausgeliefert |

GitHub sieht Secrets nie im Klartext. Weil Konfiguration und Image aus demselben Commit stammen,
stellt ein Rollback beides gemeinsam wieder her. Details: [secrets.md](secrets.md).

### 6.5 Routing und HTTPS

Traefik ist der einzige Container mit offenen Ports (80/443). Er findet die Dienste beider
Umgebungen über ihre Labels und holt die Zertifikate automatisch bei Let's Encrypt. Auf Docker
greift er nur lesend über einen Socket-Proxy zu. Ein neuer Container wird nach dem Deployment
automatisch eingebunden, ohne Neustart von Traefik.

### 6.6 Sicherheit

- Der Deploy-Schlüssel ist auf dem Server auf den Befehl `deploy.sh` beschränkt
  (`restrict,command=…`): keine Shell, keine Portweiterleitung.
- Der Host-Key des Servers ist als Secret hinterlegt; die CI verbindet sich nur mit genau diesem
  Server.
- Die Deploy-Secrets liegen in GitHub-Environments und stehen nur dem Deploy-Job des erlaubten
  Branches zur Verfügung.
- Die Workflows erhalten nur minimale Rechte, gleichzeitige Deployments desselben Dienstes sind
  ausgeschlossen (`concurrency`).

## 7. Rollback

| Fall | Vorgehen |
|---|---|
| Neue Version startet nicht oder ist nicht gesund | **automatisch**: `deploy.sh` stellt die vorherige Version und Konfiguration wieder her, der Deploy-Job wird rot |
| Fehler wird erst später bemerkt | in GitHub den Workflow-Lauf der letzten guten Version öffnen und den Deploy-Job erneut ausführen (*Re-run*); er verwendet das damalige Image und die damalige Konfiguration |
| GitHub nicht erreichbar | auf dem Server `./deploy.sh <dienst> <älterer-sha> <umgebung>`; die SHAs stehen in `deploy-history.log` |

Danach wird der fehlerhafte Commit auf `dev`/`main` rückgängig gemacht (Revert), damit das nächste
Deployment ihn nicht erneut ausliefert.

## 8. Nachvollziehbarkeit

- **GitHub:** jeder Workflow-Lauf mit Commit, Image-Tag, Freigabe (wer, wann) und Log; die
  Environment-Ansicht zeigt den aktuellen Stand je Umgebung.
- **Server:** `deploy-history.log` mit Zeitpunkt, Umgebung, Dienst, Tag und Ergebnis
  (`ok`, `rolled-back-to:<sha>`, `pull-failed`, …).
- **Selbsttest:** `test-templates.yml` prüft `deploy.sh` (inkl. Rollback und Secrets) sowie das
  Traefik-Routing bei jeder Änderung an der Pipeline.

## 9. Grenzen und Ausblick

- **Kurzer Unterbruch beim Deployment:** Mit Traefik wäre Blue-Green möglich: zweiter Container
  `<dienst>-next` starten, auf Health-Check warten, dann den alten entfernen. Erst sinnvoll, wenn
  die Verfügbarkeit wichtiger wird als die Einfachheit.
- **Datenbank-Migrationen:** Noch nicht Teil der Pipeline. Sobald es eine Datenbank gibt, müssen
  Migrationen rückwärtskompatibel sein (erst erweitern, später aufräumen), damit ein Rollback
  des Codes möglich bleibt.
- **Ein Server = ein Single Point of Failure:** Backups (Hetzner Backups, externe Kopie) sind
  Pflicht. Ein zweiter Server, zum Beispiel für den Mailserver, liesse sich ohne Änderung der
  Pipeline anbinden (andere `DEPLOY_HOST`-Secrets).
- **Monitoring:** Ausser den Health-Checks gibt es noch keine Überwachung im Betrieb. Ein externer
  Uptime-Check und Benachrichtigungen bei fehlgeschlagenen Deployments wären der nächste Schritt.
