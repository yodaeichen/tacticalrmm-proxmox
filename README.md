# Proxmox LXC Installer für Tactical RMM

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Proxmox VE](https://img.shields.io/badge/Proxmox_VE-7%2B-orange)](https://www.proxmox.com)
[![Tactical RMM](https://img.shields.io/badge/Tactical_RMM-latest-blue)](https://tacticalrmm.com)

> **Disclaimer:** Dieses Script ist ein unabhängiges Community-Projekt und steht in keiner
> Verbindung zu AmidaWare LLC. „Tactical RMM" ist eine eingetragene Marke von AmidaWare LLC.
> Das Script lädt die offizielle Tactical RMM Software herunter und installiert sie gemäß der
> öffentlichen Installationsdokumentation unter [docs.tacticalrmm.com](https://docs.tacticalrmm.com)
> – ohne sie zu verändern.

Automatisiertes Community-Hilfscript zur Installation von [Tactical RMM](https://tacticalrmm.com)
auf Proxmox VE – im Stil der [Proxmox Community Helper Scripts](https://community-scripts.github.io/ProxmoxVE/).

**Funktionen:**
- 🖥️ **Container erstellen** – Debian-LXC, vorbereitet für Tactical RMM
- 🔄 **Aktualisieren** – Offizielles Update-Script mit automatischem Pre-Update-Backup
- 💾 **Backup** – Vollständiges App-Backup + täglicher Cron-Job (02:00 Uhr)

---

## ⚠️ Wichtig: LXC wird von Tactical RMM nicht unterstützt

Dieses Script legt einen **Debian-LXC-Container** an. Laut [offizieller Dokumentation](https://docs.tacticalrmm.com/unsupported_guidelines/)
werden LXC-Container **nicht unterstützt**, bei Problemen gibt es dort also keine Hilfe. Für den produktiven Einsatz
ist eine normale Debian-VM mit der offiziellen Installation der sichere Weg. Nutzung auf eigene Gefahr.

---

## Schnellstart

Auf dem **Proxmox-Host** als `root` ausführen:

```bash
wget -qO /tmp/trmm-install.sh https://raw.githubusercontent.com/yodaeichen/tacticalrmm-proxmox/main/tacticalrmm.sh && bash /tmp/trmm-install.sh
```

Das Script öffnet ein interaktives Menü mit allen Funktionen.

---

## Voraussetzungen

| Anforderung | Detail |
|---|---|
| Proxmox VE | 7.0 oder höher |
| RAM | Mindestens 4 GB für den Container |
| Disk | Mindestens 50 GB |
| DNS | 3 A-Records: `rmm`, `api`, `mesh` → Container-IP |
| Internet | Zugang vom Proxmox-Host (Image-Download) |

---

## Dateistruktur

```
tacticalrmm-proxmox/
├── tacticalrmm.sh          ← Haupt-Script (läuft auf dem Proxmox-Host)
├── scripts/
│   ├── trmm-update.sh      ← Update-Hilfscript (wird im Container installiert)
│   └── trmm-backup.sh      ← Backup-Hilfscript (wird im Container installiert)
├── README.md
├── GITHUB-SETUP.md         ← Anleitung zur Veröffentlichung
└── LICENSE
```

---

## Funktionen im Detail

### 1. Container erstellen

Erstellt einen Debian-LXC-Container (Debian 12 empfohlen) mit:
- wählbarer CPU, RAM, Disk, Netzwerk und Storage, auf Wunsch unprivilegiert
- Benutzer `tactical`, UFW-Firewall und den Hilfsscripts
- automatischem Backup per Cron täglich um 02:00 Uhr

**Danach:**
```bash
# 1. DNS A-Records erstellen (alle → Container-IP)
#    rmm.deine-domain.de / api.deine-domain.de / mesh.deine-domain.de

# 2. Auf dem Proxmox-Host in den Container wechseln
pct enter <CTID>
su - tactical

# 3. Offizielles TRMM-Installationsscript starten
./install.sh
```

### 2. Tactical RMM aktualisieren

Im Menü „Aktualisieren" wählen – oder direkt im Container:

```bash
sudo trmm-update
```

Das Script:
1. Erstellt automatisch ein Pre-Update-Backup (DB + Konfiguration)
2. Führt das offizielle TRMM-Update-Script von amidaware aus
3. Zeigt den Service-Status nach dem Update

### 3. Backup erstellen

```bash
sudo trmm-backup           # Interaktiv
sudo trmm-backup --auto    # Automatisch (Cron)
sudo trmm-backup --list    # Vorhandene Backups anzeigen
sudo trmm-backup --restore # Backup wiederherstellen
```

**Was gesichert wird:**
- PostgreSQL-Datenbanken von TRMM und MeshCentral (komprimiert)
- Nginx-Konfiguration
- TRMM `local_settings.py`
- Let's Encrypt und eigene Zertifikate, systemd-Dienste
- MeshCentral-Daten
- TRMM-API-Codebase (ohne virtualenv)

**Speicherort:** `/opt/trmm-backups/` im Container, nur für root lesbar  
**Retention:** 7 Backups (älteste werden automatisch gelöscht)

Fehlt bei einem Lauf etwas Wichtiges, endet das Script mit einem Fehler, legt den Stand als `unvollstaendig-…` ab und
löscht keine älteren Backups.

Die Backups liegen auf demselben System. Für einen Ausfall des Containers zusätzlich extern sichern, z. B. mit dem
Proxmox Backup Server. Für den Umzug auf einen neuen Server das offizielle `/rmm/backup.sh` verwenden.

**Wiederherstellen** spielt die Datenbanken, `local_settings.py` und die MeshCentral-Daten zurück. Nginx, Zertifikate und
Programmcode bleiben unverändert. Das geht nur mit derselben TRMM-Version wie beim Backup (steht in `MANIFEST.txt`).

### Bestehende Installation reparieren

Bis Dezember 2026 kam das nächtliche Backup nicht zustande. Einmal auf dem Proxmox-Host ausführen:

```bash
pct exec <CTID> -- bash -c 'curl -fsSL https://raw.githubusercontent.com/yodaeichen/tacticalrmm-proxmox/main/scripts/trmm-backup.sh -o /usr/local/bin/trmm-backup && chmod 755 /usr/local/bin/trmm-backup && sed -i "s# tactical /usr/local/bin/trmm-backup# root /usr/local/bin/trmm-backup#" /etc/crontab && /usr/local/bin/trmm-backup --auto'
```

---

## Ressourcen

- [Offizielle Tactical RMM Dokumentation](https://docs.tacticalrmm.com)
- [Installationsanleitung](https://docs.tacticalrmm.com/install_server/)
- [GitHub amidaware/tacticalrmm](https://github.com/amidaware/tacticalrmm)
- [Tactical RMM Discord](https://discord.gg/upGTkWp)
- [Tactical RMM Lizenz](https://docs.tacticalrmm.com/license/)

---

## Lizenz dieses Scripts

MIT – siehe [LICENSE](LICENSE)

Dieses Script selbst steht unter der MIT-Lizenz. Die durch das Script installierte
Software (Tactical RMM) unterliegt der separaten
[Tactical RMM License Version 1.0](https://docs.tacticalrmm.com/license/) von AmidaWare LLC.
