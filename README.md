# 🏢 Open Workspace – Proxmox VE Installer

Ein-Klick-Installer (LXC, Community-Scripts-Stil) für **[Open Workspace](https://github.com/dream-num/openworkspace)** (Apache-2.0, Beta) – ein selbstgehostetes, agentisches All-in-One-Workspace aus dem Univer-Ökosystem: **Office** (Docs, Sheets, Slides, PDFs, Smart Tables, Whiteboards), **Drive**, **Chat**, **Mail**, **Calendar**, **Projects**, **Flows**, **Sites** und optionale KI-Agenten.

Der Installer legt einen **unprivilegierten Debian-13-LXC** an und installiert Open Workspace **nativ ohne Docker**: Node.js 24 aus dem offiziellen NodeSource-Repo, das offizielle npm-Paket `openworkspace.io` (GitHub-Release-Tarball, SHA-256-geprüft, Fallback npm-Registry), einen Systembenutzer `ows`, Datenverzeichnis `/var/lib/open-workspace` (SQLite) und eine gehärtete systemd-Unit. Web-UI auf Port **3010**.

![Vorschaubild der Web-UI von Open Workspace](docs/preview.png)

<details>
<summary>Mobile Ansicht (390 × 844)</summary>

![Mobile Ansicht von Open Workspace](docs/preview-mobile.png)

</details>

## Installation (One-Liner)

Auf dem **Proxmox-VE-Host als root** (Proxmox-Shell oder `sudo -i`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen oder mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)" -- --non-interactive --id 150 --admin-email du@example.org --admin-password 'DeinSicheresPasswort'
```

**Was das Script tut:** Community-Check (kein offizielles Script) → prüft Storage/Template → legt einen unprivilegierten Debian-13-LXC (Fallback Debian 12, Hostname `openworkspace`, `nesting=1,keyctl=1`, `onboot=1`) an → installiert Basis-Pakete + **Node.js 24** (NodeSource `nodistro`) → lädt `openworkspace.io@<version>` von GitHub-Release und prüft **SHA-256 gegen `SHA256SUMS`** (sonst npm-Registry-Fallback mit 3× Retry bei Registry-Publish-Races) → legt Systembenutzer `ows`, `/var/lib/open-workspace`, `/etc/open-workspace/server.env` (0600) und die systemd-Unit `openworkspace.service` an → startet den Dienst → wartet auf `/workspace-api/health/ready` → liest den **Einmal-Setup-Link** aus dem Journal und legt per `ows setup` das **Administrator-Konto** mit dem übergebenen/gewählten Passwort an → verifiziert Health, Web-UI (`/` = 200) und Login (`POST /workspace-api/account/sign-in/password` = 200, `step: done`).

### Ressourcen

| Lastprofil | vCPU | RAM | Disk | Hinweis |
|---|---|---|---|---|
| **Test / kleines Team** (Default) | 4 | 8192 MB | 16 GB | Upstream-Minimum für 1–50 Plätze ist 4 vCPU / 8 GB RAM (App-RSS ca. 0,7–1,1 GB); 16 GB Disk reichen für Installation + Datenbank, Drive-Dateien wachsen mit |
| **Produktiv 1–50 Plätze** | 4 | 8192 MB | 250 GB+ | Upstream-Empfehlung: Drive-Blobs 100 GB, Mail 50 GB, DB/WAL 20 GB, Backups 80 GB |
| **50–150 Plätze** | 8 | 16384 MB | 1 TB+ | PostgreSQL 15+ statt SQLite, lokale NVMe |
| **150–300 Plätze** | 8–12 | 32768 MB | 2,5 TB+ | PostgreSQL 15+, NVMe/RAID-1, ggf. S3 für Drive-Blobs |

Default: **4 vCPU, 8192 MB RAM, 2048 MB Swap, 16 GB Disk**, unprivileged, `onboot: 1`, DHCP auf `vmbr0`, Web-Port **3010**, `NODE_OPTIONS=--max-old-space-size=2048`. Storage: automatisch (Thin-Pool zuerst, aber nur mit 25 %/min. 5 GB Reserve; sonst `dir`/`lvm` mit genug Platz; sonst Abbruch vor `pct create`). Disk später vergrößern: `pct resize <CTID> rootfs +100G` und im CT das Dateisystem erweitern.

### Optionen

| Option | Bedeutung | Default |
|---|---|---|
| `--id ID` | Container-ID | bestehender CT mit Hostname `openworkspace`, sonst `pvesh get /cluster/nextid` (CT- und VM-IDs beachtet) |
| `--storage NAME` | Storage für rootfs | automatisch (Thin-Pool mit Reserve zuerst) |
| `--template-storage S` | Template-Storage | `local` |
| `--disk GB` | Root-Disk | `16` |
| `--cores N` | vCPUs | `4` |
| `--memory MB` | RAM | `8192` |
| `--swap MB` | Swap | `2048` |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` / `--gateway IP` | statische IP statt DHCP | `dhcp` |
| `--ct-password PW` | Root-Passwort des CT | automatisch generiert |
| `--privileged` | privilegierten CT statt unprivileged | unprivileged |
| `--admin-email MAIL` | E-Mail des ersten Administrators | `admin@openworkspace.local` |
| `--admin-name NAME` | Anzeigename des Administrators | `Administrator` |
| `--admin-org NAME` | Name der Organisation | `Open Workspace` |
| `--admin-password PW` (Alias `--password`) | Admin-Passwort (≥ 12 Zeichen) | automatisch generiert (Summary) |
| `--heap-mb MB` | `NODE_OPTIONS=--max-old-space-size` | `2048` |
| `--version TAG` | npm-Paketversion von `openworkspace.io` | neueste vom npm-Registry, Fallback `0.1.0-beta.4` |
| `--update` | Paket auf neueste Version aktualisieren, Daten/Konfiguration erhalten | – |
| `--status` | CT, Dienst, HTTP-Health, Version, Admin-Konto anzeigen | – |
| `--uninstall [--yes]` | Container inkl. Datenbank/Dateien löschen (`--purge`) | – |
| `--force` | bestehenden eigenen CT löschen + neu installieren (braucht `--yes` bzw. Rückfrage) | – |
| `--non-interactive` | keine Rückfragen (Defaults / Env-Vars) | – |
| `--debug` | Bash-Trace (`set -x`) | – |

Umgebungsvariablen: `CTID CPU RAM MEMORY DISK SWAP STORAGE TEMPLATE_STORAGE BRIDGE UNPRIV STATIC_IP GATEWAY CT_PASSWORD ADMIN_EMAIL ADMIN_NAME ADMIN_ORG APP_PASSWORD ADMIN_PASSWORD APP_VERSION NODE_HEAP_MB`.

## Erster Login

Das Installations-Summary zeigt **URL, Admin-E-Mail und das einmalig generierte/gewählte Passwort** (sicher speichern). Alternativ selbst vergeben:

```bash
... -- --non-interactive --admin-email du@example.org --admin-password 'DeinSicheresPasswort' --admin-name "Dein Name" --admin-org "Deine Organisation"
```

- Die App läuft im Modus **`WORKSPACE_AUTH=accounts`** (eigene Benutzerkonten). Die Ersteinrichtung nutzt den Einmal-Setup-Link (`#/setup/<token>`), den `ows setup` mit `--password-stdin` automatisch einlöst – kein manuelles Kopieren nötig.
- **Passwort ändern:** in der UI unter **Settings › Signing in and security** (dort auch Passkeys/2FA), oder per Neusetzen über die CLI im CT.
- Weitere Mitglieder werden vom Admin in **Admin › Directory › Users** per Einladung angelegt (kein offener Sign-up).
- Der Workspace ist **nicht nur localhost**: `HOST=0.0.0.0` bindet an alle Interfaces, die Workspace-URL wird automatisch als `http://<CT-IP>:3010` erkannt (ändert sich die IP per DHCP, passt sich die App beim Neustart an; feste URL optional über `WORKSPACE_URL` in `/etc/open-workspace/server.env`).

## Was sofort geht – und was Extras braucht

| Bereich | Status nach Installation |
|---|---|
| Office (Docs, Sheets, Slides, PDFs, Smart Tables, Whiteboards), Drive, Chat, Kalender, Kontakte, Projekte, Flows, Sites, Approvals | **läuft sofort** (SQLite, keine externen Dienste nötig) |
| Mail | interne Team-Mail läuft sofort; **externer Mailversand/-empfang** braucht eigene Domain + DNS (MX/SPF/DKIM/DMARC) – siehe Upstream `docs/guides/trial.md` |
| Meet | Teilnehmerliste ja; **Audio/Video** braucht den optionalen Media-Service (mediasoup, nicht Teil dieses Installers) und einen TURN-Relay fürs Internet |
| KI-Agenten (Copilot, Zusammenfassungen, Minuten) | optional: Modell-Provider in **Admin › Apps › AI models › Connections** eintragen (selbstgehostet OpenAI-kompatibel oder extern) |
| Office-Lizenz | ohne eigene Univer-Lizenz holt sich der Server automatisch die **kostenlose Univer-Lizenz** (gültig für `localhost`, `127.*`, `10.*`, `172.*`, `192.*`; Kontakt zu `univer.ai`, keine Dokumente/Kontodaten). Abschaltbar via `WORKSPACE_EXCHANGE_AUTOMATIC_LICENSE=false` (dann nur Entwicklungs-Lizenz für localhost/127.0.0.1) oder eigene Lizenz im Admin/`ows license set` |

## Update / Status / Deinstallieren

```bash
# Update über denselben veröffentlichten One-Liner (neueste npm-Version, Daten/env/Unit bleiben erhalten)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)" -- --update --id <CTID>

# Status
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)" -- --status --id <CTID>

# Entfernen (Container inkl. Datenbank/Dateien = weg; vorher Backup/Snapshot!)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh)" -- --uninstall --id <CTID> --yes
```

`--update` prüft vorher/nachher per SHA-256, dass `/etc/open-workspace/server.env`, `installation.json`, `secret.key` und die Datenbank unverändert erhalten bleiben, installiert die neue Version über den verifizierten Release-Tarball (npm-Fallback) und startet `openworkspace` neu (mit Login-Check, wenn `--admin-password`/`APP_PASSWORD` mitgegeben wird). Version pinnen: `--version 0.1.0-beta.4`.

## Offline-Verhalten

Open Workspace ist eine **serverbasierte, online-only** Multi-User-Anwendung (Login, Collaboration, Drive, Chat, Mail). Die Upstream-Web-UI bringt **kein Web-App-Manifest und keinen Service Worker** mit → **keine PWA-Installierbarkeit, kein „Zum Home-Bildschirm mit Offline"**, kein App-Shell-Cache; ohne Server ist die UI nicht nutzbar (kein Fake-Offline). Das Betriebssystem-LAN-HTTP (`http://<CT-IP>:3010`) ist außerdem kein Secure Context – Kamera/Mikrofon (Meet/Sprachfunktionen) und Passkeys funktionieren erst mit HTTPS (Reverse Proxy mit TLS) oder auf `localhost`. Mobil ist die App per Browser nutzbar (responsive; Ergebnisse siehe Live-Test).

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten & sichern:** Vor der Installation Snapshot/Backup des Proxmox-Hosts bzw. der bestehenden CTs/VMs anlegen (`vzdump`), genug Storage-Platz prüfen (`pvesm status` – der Installer braucht `--disk` frei, Thin-Pools zusätzlich 25 %/min. 5 GB Reserve), feste IP oder DHCP-Reservierung einplanen.
2. **Installieren:** One-Liner auf dem Proxmox-Host als root ausführen, Abfragen (ID, CPU/RAM/Disk, Admin-E-Mail/Name/Organisation/Passwort) beantworten, Ausgabe mit URL/CTID/Passwort notieren. Produktiv `--disk` und ggf. `--memory` nach Upstream-Tabelle setzen.
3. **Erster Login & Zugänge:** `http://<CT-IP>:3010/` öffnen, mit der Admin-E-Mail und dem gewählten Passwort anmelden; in **Settings › Signing in and security** Passwort ändern, Passkey und zweiten Faktor einrichten. In **Admin › Directory › Users** Mitglieder per Einladungslink anlegen (kein offener Sign-up), Rollen setzen. Beispieldaten („Northstar Meridian") nur zur Orientierung nutzen oder mit „Clean Slate" starten.
4. **Netzwerk & Absicherung:** Port 3010 nur im LAN/VPN erreichbar lassen; keine direkte Freigabe ins Internet. Für HTTPS (und damit Kamera/Mikrofon/Passkeys) einen Reverse Proxy mit TLS im CT oder davor setzen und `WORKSPACE_URL=https://workspace.example.org` + `WORKSPACE_TRUSTED_PROXIES=<Proxy-IP>` in `/etc/open-workspace/server.env` eintragen, danach `systemctl restart openworkspace`. Die App prüft `Origin`/`Host` – die bestätigte Adresse in **Admin › Account › HTTPS and device trust** kontrollieren.
5. **App konfigurieren:** In der UI **Admin › Account** (Organisation, Sprache/Region, Zeitzone), **Admin › Apps** (Office-Lizenz, AI-Modelle, Mail, Calls); Zeitzone des CT ist `Europe/Berlin`. Secrets/URLs nur in `/etc/open-workspace/server.env` (0600, Besitzer `ows`) oder im Admin-UI hinterlegen – nie im Repo.
6. **Backup einrichten & testen:** Daten liegen in `/var/lib/open-workspace` (`workspace.sqlite`, `collaboration.sqlite`, `blobs/`, `files/`, `secret.key`) und `/etc/open-workspace/server.env`. **Nächtlicher `vzdump`-Job** auf ein zweites Ziel (3-2-1) und **einmal Restore proben**. Alternativ app-konsistent: `ows backup --to <dir> --key-file <key>` als Benutzer `ows` mit denselben Env-Werten (siehe Upstream `docs/guides/operations.md`); `secret.key`/Backup-Key getrennt aufbewahren.
7. **Updates:** Regelmäßig `--update` über denselben veröffentlichten One-Liner; vorher Snapshot/Backup. Nach jedem Update `--status` + Login prüfen; Release Notes beachten (Projekt ist **Beta**, `0.1.0-beta.x`; DB-Migrationen laufen beim Start automatisch).
8. **Betrieb & Monitoring:** `--status`, `systemctl status openworkspace`, `journalctl -u openworkspace -f`, `pct status <id>`, Disk-Auslastung (`df -h`, `pct exec <id> -- df -h /`) beobachten; Health-Endpunkte: `GET /workspace-api/health/live` und `/workspace-api/health/ready`. Einmal `pct reboot <id>` testen (Autostart + Erreichbarkeit).
9. **Sicherheit regelmäßig prüfen:** OS- und App-Updates, starke individuelle Passwörter, 2FA/Passkeys für Admins, keine Standard-Zugänge, Admin-Konten minimieren, Logs ohne Secrets, Backups auf Ransomware-Schutz (unveränderliches/offline Ziel) prüfen.
10. **Deinstallation / Datenlöschung:** `--uninstall --yes` entfernt Container und alle Daten (SQLite, Dateien, Konfiguration). Eigene Backups/Kopien separat löschen; Aufbewahrungsfristen prüfen.
11. **Rechtliches & Grenzen:** Lizenz, Datenschutz und bekannte Einschränkungen (siehe unten) lesen; öffentliche oder gewerbliche Bereitstellung nur nach rechtlicher Prüfung (Impressum/Datenschutzerklärung/AVV).

## Bekannte Stolpersteine

- **Beta-Software:** Open Workspace ist `0.1.0-beta.4` (sehr aktive Entwicklung, tägliche Commits). Vor Updates Backup ziehen; Breaking Changes/DB-Migrationen sind möglich.
- **Node.js ≥ 24.7 Pflicht:** Der Installer nutzt NodeSource 24.x (aktuell 24.24.0). Kein Debian-eigenes Node.
- **Erster Start dauert:** Beim ersten Start installiert der Server 32 Features und legt SQLite-Schemata an (auf schwacher CPU 1–3 Minuten); der Installer wartet bis 180 s auf `/workspace-api/health/ready`.
- **RAM:** Upstream empfiehlt für 1–50 Plätze 8 GB RAM; gemessene RSS ca. 0,7–1,1 GB. `--heap-mb` setzt `NODE_OPTIONS=--max-old-space-size` (Default 2048). Kleiner CT (2–4 GB) nur für Tests.
- **Disk & Storage:** 16 GB reichen für Test; produktiv ≥ 250 GB einplanen (Drive-Dateien, Mail, Backups). Auf Hosts mit fast vollem Thin-Pool wählt der Installer automatisch `local`/`dir` oder bricht vor `pct create` ab. Reicht der freie Platz auf dem Host nicht für die Default-16-GB-Disk, mit `--disk 10` installieren (so im zweiten Live-Test) oder die Disk später vergrößern (`pct resize <CTID> rootfs +100G`).
- **Bare One-Liner bei bestehendem CT:** Existiert bereits ein eigener CT mit Hostname `openworkspace`, findet der Installer ihn auch ohne `--id` und fragt „Update von Open Workspace in <ID> durchführen? [J/n]" – mit `--id <CTID>` wird gezielt dieser CT verwendet, mit `--force --yes` neu aufgesetzt.
- **npm-Registry-Races:** Beim Installieren/Aktualisieren kann npm eine Version kurzzeitig nicht finden (z. B. `@aws-sdk/client-s3 … notarget`, weil abhängige Pakete Sekunden später erscheinen). Der Installer versucht `npm install -g` bis zu 3× im Abstand von 10 s; Normalweg bleibt der Release-Tarball mit SHA-256-Prüfung.
- **Uninstall/Force stoppt den CT vorher:** `pct stop` auf PVE 9.1.1 kennt kein `--timeout`; der Installer ruft `pct stop <ID>` ohne Option auf und löscht danach mit `pct destroy --purge` (im zweiten Live-Test verifiziert).
- **SQLite vs. PostgreSQL:** Standard ist SQLite (ein Server, kleine Teams). Für 50+ Plätze/PostgreSQL ab Installation auf PostgreSQL setzen (`WORKSPACE_DATABASE=postgres`, `WORKSPACE_DATABASE_URL=…` in `server.env`, DB vorher anlegen) – Rückweg von PostgreSQL zu SQLite ist nicht vorgesehen.
- **Office-Lizenz:** Ohne eigene Lizenz kontaktiert der Server `univer.ai` für die kostenlose Lizenz (nur lokale/private IP-Muster, keine Dokumente/Kontodaten). Offline/air-gapped: `WORKSPACE_EXCHANGE_AUTOMATIC_LICENSE=false` setzen → Entwicklungs-Lizenz nur für `localhost`/`127.0.0.1`, für LAN-Zugriff eigene Univer-Lizenz hinterlegen.
- **Meet ohne Audio/Video:** Ohne optionalen Media-Service (mediasoup) sehen sich Teilnehmer nur; für Video/Audio Media-Service+Ports (UDP/TCP 44000) und bei NAT einen TURN-Relay nachrüsten.
- **Externe Mail:** Interner Mailversand funktioniert; für echte Internet-Mails braucht es eigene Domain mit MX/SPF/DKIM/DMARC (Upstream `docs/guides/trial.md`, `mail-cutover.md`).
- **Kein PWA/Offline:** siehe oben – die UI ist serverbasiert; kein Service Worker, kein Manifest.
- **LAN-HTTP:** Kamera/Mikrofon, Passkeys und Browser-Push brauchen HTTPS (Reverse Proxy bzw. lokales CA-Verfahren von Upstream). Login per E-Mail/Passwort funktioniert über HTTP.
- **Passwortregeln:** mindestens 12 Zeichen (Installer); Open Workspace lehnt zu häufige/persönliche Passwörter zusätzlich ab – `ows setup` meldet das und der Installer fragt interaktiv nach einem anderen (non-interactive: klare Fehlermeldung + Recovery-Kommando).
- **Update:** `--update` erhält `server.env`, Unit, `secret.key`, `installation.json` und SQLite; alte globale npm-Pakete werden durch die neue Version ersetzt.
- **Datenverlust bei Uninstall:** `--uninstall` löscht den kompletten CT inkl. SQLite und Dateien.

## Sicherheitshinweis

Vor der Installation Backup/Snapshot der bestehenden CTs/VMs bzw. der PVE-Konfiguration ziehen. Der Container läuft unprivileged, die App als Systembenutzer `ows` (nicht root), `/etc/open-workspace/server.env` hat Rechte `600`, die systemd-Unit nutzt `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem=full` und `UMask=0077`. Port 3010 nur im LAN/VPN exponieren; für Internetzugriff HTTPS-Reverse-Proxy mit Auth davor. Admin- und Root-Passwörter werden nur einmal in der Install-Summary angezeigt; das Logfile `/tmp/openworkspace-install-*.log` ist auf `600` gesetzt und enthält die Summary – nach Einrichtung löschen oder sicher aufbewahren.

## Rechtliches

- **Lizenz des Installers:** MIT – siehe [LICENSE](LICENSE). Upstream **Open Workspace** (`dream-num/openworkspace`) steht unter **Apache License 2.0** (inkl. `NOTICE`); es wird unverändert als offizielles npm-Paket vom GitHub-Release installiert. Der Installer verbreitet keine veränderten Upstream-Binaries.
- **Drittkomponenten:** Node.js 24 (MIT, von NodeSource), `openworkspace.io` npm-Paket inkl. seiner Dependencies (Apache-2.0/MIT u. a.; vollständige Liste unter `docs/third-party-licenses.txt` in der Installation bzw. im Paket `web/third-party-licenses.txt`). Die Univer Office SDK-Komponenten (Univer 1.7.0) stehen unter der Univer-Lizenz (kostenlose Lizenz für lokale/private IPs bzw. eigene Lizenz); Details in Upstream `docs/guides/installation.md`.
- **Datenschutz:** Läuft vollständig lokal im Container. Keine Telemetrie, kein Analytics, keine Tracker, keine externen CDNs/Schriften (Fonts sind im Paket gebündelt). Gespeicherte personenbezogene Daten: Konto-/Organisationsdaten, Dateien, Nachrichten, Sitzungen in `/var/lib/open-workspace` (SQLite + Blobs) bzw. `/etc/open-workspace/server.env` (Secrets); Löschung über `--uninstall` bzw. Admin-UI, eigene Backups separat löschen. **Einzige optionale Außenkontakte:** (1) automatische Univer-Office-Lizenz (`univer.ai`, keine Dokumente/Kontodaten, abschaltbar), (2) von dir konfigurierte KI-Model-Provider/Mail-DNS, (3) npm/GitHub beim Installieren/Aktualisieren. Keine Daten verlassen die Box ungefragt.
- **Betrieb:** Nur im eigenen Netz/VPN betreiben. Öffentliche oder gewerbliche Bereitstellung (Impressum, Datenschutzerklärung, AVV, TOM) liegt in der Verantwortung des Betreibers; bei personenbezogenen Daten in Mail/Chat/Drive sind DSGVO-Pflichten zu prüfen. Keine Rechtsberatung.
- **Haftung:** Software wird ohne Gewähr bereitgestellt; Nutzung auf eigene Verantwortung. Upstream ist **Beta** – produktiver Einsatz auf eigenes Risiko (Backups!).

## Tests

- **Mock-PVE-Harness:** `bash harness/run.sh` → **289/289 Assertions grün** (Argument-/Optionsvalidierung, Storage-/Template-Wahl inkl. Reserve-Regel/KiB/Bytes/Arch-Filter, Container-Erstellung, NodeSource-/Tarball-/SHA-256-/npm-Fallback inkl. Retry bei Registry-Publish-Race, env/Unit, Setup-Link/`ows setup`/Login, Fehlerfälle, One-Liner-Formen, Update/Status/Uninstall inkl. `pct stop`, Idempotenz/`--force`, Default-Hinweis `[J/n]`, Logrechte).
- **UI-Check (Playwright):** `BASE_URL=… OW_EMAIL=… OW_PASS=… python3 harness/ui_check.py` (Viewports 320–1920 px, Login-Flow, PWA-Bausteine, Konsole/Netzwerk).
- **Vorschaubilder:** `BASE_URL=… OW_EMAIL=… OW_PASS=… python3 harness/capture_preview.py` → `docs/preview.png` + `docs/preview-mobile.png`.
- **Live-Nachweis:** siehe unten.

## Live-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-29, ProxSmartHome 10.120.1.11, Kernel 6.17.2-2-pve):**

### Test 1 – CT 119 (Installer-Commit `cfe6451`)

- **Frischer Install über den veröffentlichten One-Liner** (`raw.githubusercontent.com/HatchetMan111/OpenWorkspace-Proxmox/main/install/openworkspace.sh`, Raw 200, SHA-256 lokal == remote) → **Exit 0**
- CT **119** `openworkspace` @ **10.120.1.102:3010**, unprivileged, `onboot: 1`, `features: nesting=1,keyctl=1`, `rootfs: local:119/vm-119-disk-0.raw,size=16G` (Storage automatisch `local`, weil die Thin-Pool-Reserve-Regel auf `local-lvm` griff), 4 vCPU / 8192 MB RAM / 2048 MB Swap
- Node.js **24.24.0** (NodeSource `nodistro`), npm 11.21.3, `openworkspace.io@0.1.0-beta.3` vom GitHub-Release, **SHA-256 gegen `SHA256SUMS` geprüft**; native Engines `engine-mail-linux-x64-gnu` + `engine-search-linux-x64-gnu` installiert
- `systemctl is-active openworkspace` = `active`; `GET /workspace-api/health/ready` = `200`, `GET /workspace-api/health/live` = `200`, `GET /` = `200`; Login-API `POST /workspace-api/account/sign-in/password` = `200` mit `{"step":"done"}`; Admin-Konto `admin@nordlicht.example` (Organisation „Nordlicht GmbH", Name „Ada Admin") per Einmal-Setup-Link + `ows setup` angelegt
- **Ressourcen live:** Disk 2,3 GB von 16 GB belegt (Paket 828 MB, `/var/lib/open-workspace` 12 MB nach Einrichtung), RAM im CT ca. 430–500 MB belegt; `/etc/open-workspace/server.env` = `600 ows:ows`, Datenverzeichnis = `750 ows:ows`, SQLite-Dateien = `600`
- **Reboot-Test** (`pct reboot 119`): Service sofort `active`, `health/ready` = 200 nach ca. 44 s, `GET /` = 200, IP unverändert `10.120.1.102`, `onboot: 1`
- **Update-Test** (derselbe veröffentlichte One-Liner mit `-- --update --id 119 --admin-password …`): **Exit 0**; `server.env`-SHA-256 `c214e6b7…`, `installation.json`-SHA-256 `f6f5429c…`, `secret.key`-SHA-256 `3f397e41…` vorher == nachher; Version `0.1.0-beta.3 → 0.1.0-beta.3` (aktuellste Version, Release-Assets neu installiert und Dienst neu gestartet); Login 200. Dabei gefunden & behoben: `--update` überschrieb Admin-Name/Organisation in `/etc/open-workspace/installer.env` → Fix `cfe6451`, danach Update-Lauf erneut über den veröffentlichten One-Liner: Exit 0, Meta/Name/Organisation erhalten, Summary zeigt „Nordlicht GmbH"
- **Status-Test** (`-- --status --id 119`): Exit 0 – running, Service active, HTTP 200, Version 0.1.0-beta.3, Admin `admin@nordlicht.example`
- **Passwortänderung getestet:** `PUT /workspace-api/account/password` mit Session-Cookie (alt → neu) = 200; Login mit neuem Passwort = 200 (`step: done`), UI-Login mit neuem Passwort = „Home - Drive"; Zurückwechseln auf das alte Passwort wird von der Wiederholungs-Policy erwartungsgemäß abgelehnt (`400 reused`)
- **UI-/PWA-Check** (`harness/ui_check.py`, Playwright/Chromium): **64 grün, 0 Probleme, 15 Upstream-Hinweise** – Login-Seite + angemeldete Drive-Ansicht bei Mobile 320/360/375/390/414/430 px, Tablet 768, Desktop 1024/1280/1440/1920 px: kein horizontales Scrollen (`scrollWidth == innerWidth`, `scrollX = 0`), keine Überläufer, sichtbare Inputs ≥ 16 px, keine JS-Konsolenfehler, keine 4xx/5xx-Antworten; Tab-Fokus sichtbar (`outline: 2px solid`). Upstream-Hinweise: kompakte Touch-Ziele (< 40 px, z. B. Sidebar-Links 32 px, „Suggested files"-Button 32 px, Mobil-Menü 36 px) und **keine PWA**: kein Manifest, kein `apple-touch-icon`, kein Service Worker, kein `viewport-fit=cover` (die Upstream-Web-UI ist online-only; `theme-color` + Favicon sind vorhanden)
- **Vorschaubilder:** `docs/preview.png` (1440×900, 89 KB) und `docs/preview-mobile.png` (390×844, 35 KB) – echte Live-UI (Drive-Startseite, angemeldet als fiktiver Test-Admin `admin@nordlicht.example`)

### Test 2 – frischer End-to-End-Test CT 123 (Installer-Commit `2e1afd7`)

- **Frischer interaktiver Install über den veröffentlichten One-Liner** – nur Standard-Aufruf mit `-- --id 123`, alle Abfragen mit Enter/Default beantwortet (Storage-Abfrage `10` GB Disk wegen knappem Host-Platz; Raw-Script 200, SHA-256 `2ea707d1…` lokal == remote) → **Exit 0** (Log `/tmp/ow-fresh-123c.log`)
- CT **123** `openworkspace` @ **10.120.1.47:3010** (DHCP), `unprivileged: 1`, `onboot: 1`, `features: nesting=1,keyctl=1`, `rootfs: local:123/vm-123-disk-0.raw,size=10G`, 4 vCPU / 8192 MB RAM / 2048 MB Swap. Generierte Zugangsdaten (Root-Passwort und Admin-Passwort, je 24 Zeichen) standen nur in der Summary und sind nicht im README. Admin `admin@openworkspace.local` (Organisation „Open Workspace", Name „Administrator") per Einmal-Setup-Link + `ows setup` angelegt
- `systemctl is-active openworkspace` = `active`; `health/ready` = 200, `health/live` = 200, `GET /` = 200; Login-API mit dem generierten Passwort = 200 `{"step":"done"}`; Disk 2,3 GB von 10 GB belegt (Paket 828 MB, `/var/lib/open-workspace` 11 MB), RAM ca. 450 MB
- **UI-Check auf dem frischen CT** (`harness/ui_check.py`, Playwright/Chromium): **64 grün, 0 Probleme, 15 Upstream-Hinweise** – Login mit dem generierten Passwort → Drive-Ansicht „Home – Drive"
- **Status-Test** (`-- --status --id 123`): Exit 0 – running, Service active, HTTP 200, Version 0.1.0-beta.3, Admin `admin@openworkspace.local`
- **Reboot-Test** (`pct reboot 123`): `boot_id` gewechselt (echter Neustart), Service `active`, `health/ready` = 200 nach **49 s**, IP unverändert `10.120.1.47`, `GET /` = 200, Login 200; SHA-256 von `server.env` (`ac626974…`), `installation.json` (`7bc7d796…`) und `secret.key` (`90bdb280…`) vorher == nachher; `onboot: 1`
- **Update-Test** (veröffentlichter One-Liner `-- --update --id 123 --admin-password …`): **Exit 0**; Hashes von `server.env`/`installation.json`/`secret.key` vorher == nachher; `/etc/open-workspace/installer.env` mit `ADMIN_NAME=Administrator`, `ADMIN_ORG=Open Workspace`, `INSTALLED_VERSION=0.1.0-beta.3` erhalten; Version `0.1.0-beta.3 → 0.1.0-beta.3`; Service `active`, `health/ready` = 200, Login 200
- **Uninstall-Test live** (veröffentlichter One-Liner `-- --uninstall --id 123 --yes`): **Exit 0** → CT 123 gestoppt und entfernt (`pct status 123`: Konfiguration existiert nicht mehr, nicht mehr in `pct list`, `/etc/pve/lxc/123.conf` weg, `nextid` = 123); freier Platz auf `local` von 7,0 GiB auf 11 GiB gestiegen. CT 123 ist danach vollständig entfernt; als dauerhafte Live-Instanz bleibt CT 119 stehen
- **Beim frischen Test gefundene & behobene Fehler:**
  - `npm error notarget No matching version found for @aws-sdk/client-s3@^3.1199.0` (transientes Registry-Publish-Race: abhängiges Paket erschien Sekunden später) → `npm install -g` versucht es jetzt bis zu 3× mit 10 s Pause (`eceeb2c`); Install-Lauf danach Exit 0
  - `ask_yes_no` zeigte `[j/N]` obwohl Default „ja" (Update-Angebot) → korrekter Hinweis `[J/n]` (`0a26f49`)
  - `pct stop 123 --timeout 60` → `Unknown option: timeout` auf PVE 9.1.1, dadurch scheiterte `--uninstall`/`--force` am laufenden CT → `pct stop <ID>` ohne Option (`2e1afd7`); Uninstall-Test danach live Exit 0
  - Mock-Harness nach den Fixes: **289/289 Assertions grün**

### Test 3 – frischer End-to-End-Test CT 100 mit Upstream 0.1.0-beta.4 (2026-12-30, Installer-Code `2e1afd7`)

- **Upstream-Release 0.1.0-beta.4** (30.12.2026) wurde vom Installer automatisch als neueste npm-Version erkannt; GitHub-Release-Tarball + `SHA256SUMS` geladen und per SHA-256 geprüft → `openworkspace.io@0.1.0-beta.4` installiert (Node.js 24.24.0, npm 11.21.3)
- **Frischer interaktiver Install über den veröffentlichten One-Liner** – Standard-Aufruf mit `-- --id 100`, alle Abfragen mit Enter/Default beantwortet (Disk-Antwort `5` GB, weil auf dem Host nur 5,4 GiB frei waren; Raw 200, SHA-256 `2ea707d1…`) → **Exit 0** (Log `/tmp/ow-fresh-100.log`)
- **Bare One-Liner mit bestehendem CT 119** (Antwort `n` auf das Update-Angebot): Installer findet CT 119 automatisch, fragt „Update von Open Workspace in 119 durchführen? [J/n]" und beendet mit „Kein Update gewünscht – beende." → Exit 0, CT 119 unverändert (running, `health/ready` = 200)
- CT **100** `openworkspace` @ **10.120.1.116:3010** (DHCP), `unprivileged: 1`, `onboot: 1`, `features: nesting=1,keyctl=1`, `rootfs: local:100/vm-100-disk-0.raw,size=5G`, 4 vCPU / 8192 MB RAM / 2048 MB Swap; Admin `admin@openworkspace.local` (Organisation „Open Workspace", Name „Administrator") per Einmal-Setup-Link + `ows setup`; generierte Passwörter (Root + Admin) nur in der Summary, nicht im README
- `systemctl is-active openworkspace` = `active`; `health/ready` = 200, `health/live` = 200, `GET /` = 200; Login-API = 200 `{"step":"done"}`; Disk 2,5 GB von 5 GB belegt (53 %, Paket 945 MB, `/var/lib/open-workspace` 11 MB), RAM ca. 425 MB
- **UI-Check** (`harness/ui_check.py`, Playwright/Chromium): **64 grün, 0 Probleme, 15 Upstream-Hinweise** – Login mit generiertem Passwort → Drive-Ansicht „Home – Drive"
- **Status** (`-- --status --id 100`): Exit 0 – running, Service active, HTTP 200, Version 0.1.0-beta.4 (der erste Status-Aufruf lief während einer Host-Lastspitze in einen 10-s-Timeout → HTTP 000; die Wiederholung Sekunden später lieferte 200 – kein Installer-Fehler)
- **Reboot** (`pct reboot 100`): `boot_id` gewechselt, Service `active`, `health/ready` = 200 nach **43 s**, IP unverändert, Login 200; SHA-256 von `server.env` (`23f52ed7…`), `installation.json` (`5c2ffb54…`) und `secret.key` (`807b4b48…`) vorher == nachher; `onboot: 1`
- **Update** (veröffentlichter One-Liner `-- --update --id 100 --admin-password …`): **Exit 0**; Version `0.1.0-beta.4 → 0.1.0-beta.4` (Release-Assets neu installiert, Dienst neu gestartet); Hashes und `installer.env` (`ADMIN_NAME=Administrator`, `ADMIN_ORG=Open Workspace`) erhalten; Service `active`, `health/ready` = 200, Login 200
- **Uninstall live** (veröffentlichter One-Liner `-- --uninstall --id 100 --yes`): **Exit 0** → CT 100 gestoppt und entfernt (`pct status 100` ohne Konfiguration, nicht mehr in `pct list`, `/etc/pve/lxc/100.conf` weg); CT 119 bleibt als Live-Instanz unverändert (`health/ready` = 200)
- **Cross-Version-Update CT 119** (`-- --update --id 119 --admin-password …`, veröffentlichter One-Liner mit dem neuen Fallback-Commit `ee26957`): Version **`0.1.0-beta.3 → 0.1.0-beta.4`** → **Exit 0**; SHA-256 von `server.env` (`c214e6b7…`), `installation.json` (`f6f5429c…`) und `secret.key` (`3f397e41…`) unverändert; `installer.env` mit `ADMIN_NAME=Ada Admin`, `ADMIN_ORG=Nordlicht GmbH` erhalten; Service `active`, `health/ready` = 200, `GET /` = 200, Login 200, UI-Check danach **64 grün, 0 Probleme, 15 Upstream-Hinweise**; Disk 2,3 → 2,7 GB von 16 GB
- **Mock-Harness:** `bash harness/run.sh` → **289/289 Assertions grün** (Fallback-Version auf `0.1.0-beta.4` aktualisiert)

### Nicht live getestet

Meet-Audio/Video (optionaler Media-Service), KI-Provider, externer Mailversand (Domain/DNS), HTTPS-Reverse-Proxy, PostgreSQL-Modus. CT 119 läuft mit **fiktiven Testdaten** (`admin@nordlicht.example`, Organisation „Nordlicht GmbH"); CT 123 (Test 2) und CT 100 (Test 3) wurden nach den Tests per `--uninstall` entfernt.
