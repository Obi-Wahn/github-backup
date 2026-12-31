# github-backup

Sichert alle eigenen GitHub-Repositories in eine einzige ZIP-Datei – mit kompletter Git-Historie, allen Branches und Tags. Gibt es Releases, landen die Dateien des jeweils neuesten Releases in einer zweiten ZIP-Datei.

Es gibt zwei gleichwertige Skripte:

| Skript | System |
| --- | --- |
| `github-backup.sh` | Linux (Bash) |
| `github-backup.ps1` | Windows (PowerShell 7 oder Windows PowerShell 5.1) |

## Voraussetzungen

**Linux:**

```bash
sudo dnf install gh git zip unzip      # Fedora/RHEL
sudo apt install gh git zip unzip      # Debian/Ubuntu
gh auth login
```

**Windows:**

```powershell
winget install --id GitHub.cli
winget install --id Git.Git
gh auth login
```

Falls man noch nicht angemeldet ist, startet das Skript `gh auth login` auch selbst.

## Benutzung

Das Skript im Ordner starten, in dem die ZIP-Dateien landen sollen:

```bash
./github-backup.sh
```

```powershell
.\github-backup.ps1
```

Ergebnis sind bis zu zwei Dateien im aktuellen Ordner:

| Datei | Inhalt |
| --- | --- |
| `github-backup-JJJJ-MM-TT_HHMM.zip` | alle Repos |
| `github-backup-JJJJ-MM-TT_HHMM-releases.zip` | je Repo ein Ordner mit dem neuesten Release: `Release-Notizen.md` und die angehängten Dateien im Unterordner `Dateien`. Entsteht nur, wenn mindestens ein Repo einen Release hat. |

### Optionen

| Linux | Windows | Wirkung |
| --- | --- | --- |
| `--no-forks` | `-NoForks` | Forks fremder Projekte weglassen |
| `--no-git` | `-NoGit` | nur Dateien, ohne `.git`-Ordner (kein Versionsverlauf, kleinere ZIP) |
| `--no-releases` | `-NoReleases` | keine Releases sichern (spart Zeit und Platz bei großen Release-Dateien) |
| `--owner NAME` | `-Owner NAME` | Repos einer Organisation oder eines anderen Kontos sichern |
| `--help` | `Get-Help .\github-backup.ps1` | Hilfe anzeigen |

## Was gesichert wird

- Gesichert: Code, kompletter Versionsverlauf, alle Branches und Tags (auch private Repos)
- Gesichert: der neueste Release je Repo (der auf GitHub als „Latest“ markierte) mit Notizen und angehängten Dateien. Den Quellcode dazu enthält bereits die Git-Historie.
- **Nicht** gesichert: Issues, Pull Requests, Wikis, ältere Releases, Entwürfe und Vorabversionen (Pre-Releases), Repo-Einstellungen
- **Nicht eigens** gesichert: Inhalte von Submodulen und Git-LFS-Dateien. Repos, die Submodule (`.gitmodules`) oder Git LFS (`filter=lfs` in `.gitattributes`) nutzen, werden beim Sichern und in der Zusammenfassung mit einem Hinweis angezeigt. Der Rückgabewert ändert sich dadurch nicht.

## Ablauf

1. Repo-Liste über `gh repo list` holen (bis zu 1000 Repos, darüber gibt es eine Warnung)
2. Jedes Repo mit Git in einen temporären Ordner klonen – bei Verbindungsabbrüchen bis zu 3 Versuche
3. ZIP-Datei im Temp-Ordner erstellen und auf Beschädigung prüfen (Linux: `unzip -t`; Windows: jede Datei vollständig entpacken und mit dem Original vergleichen)
4. Fertige ZIP-Datei unter einem Zwischennamen (`….zip.partial`) in den Zielordner verschieben und dort umbenennen. So sehen Cloud-Sync-Clients nie eine halbe Datei unter dem endgültigen Namen, auch wenn Temp- und Zielordner auf verschiedenen Laufwerken liegen.
5. Danach die neuesten Releases laden (ebenfalls bis zu 3 Versuche) und wie in Schritt 3 und 4 als eigene ZIP-Datei ablegen. Die ZIP-Datei mit den Repos ist zu diesem Zeitpunkt schon fertig; Fehler bei den Releases betreffen sie nicht.
6. Temp-Ordner und halb fertige ZIP-Dateien aufräumen – auch bei Fehlern oder Abbruch mit Strg+C. Nur eine fertige, geprüfte ZIP-Datei bleibt liegen, wenn das Verschieben scheitert; das Skript zeigt dann den Pfad an.

Geklont wird direkt mit Git; `gh` liefert nur die Zugangsdaten. Dadurch funktioniert das Skript auch dann, wenn `gh` selbst Git nicht findet (aufgetreten mit gh 2.106.0 unter Windows).

## Rückgabewerte

| Code | Bedeutung |
| --- | --- |
| 0 | alles gesichert |
| 1 | Fehler, keine ZIP-Datei erstellt |
| 2 | ZIP-Datei mit den Repos erstellt, aber einzelne Repos oder Releases fehlgeschlagen |

## Bekannte Stolperfallen unter Windows

- **„gh ist nicht installiert“ direkt nach der Installation:** Das Skript ergänzt den Suchpfad selbst. Hilft das nicht, PowerShell neu öffnen.
- **ZIP-Datei lässt sich nicht im Zielordner speichern** („Could not find file …“): Der Ransomware-Schutz („Überwachter Ordnerzugriff“) blockiert PowerShell. Unter *Windows-Sicherheit → Viren- & Bedrohungsschutz → Ransomware-Schutz verwalten → App durch überwachten Ordnerzugriff zulassen* `C:\Program Files\PowerShell\7\pwsh.exe` freigeben. Die fertige ZIP-Datei bleibt in diesem Fall im Temp-Ordner liegen; das Skript zeigt den Pfad an.
- **Skript wird nicht ausgeführt:** `powershell -ExecutionPolicy Bypass -File .\github-backup.ps1`
