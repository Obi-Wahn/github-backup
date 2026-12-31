<#
.SYNOPSIS
Sichert alle GitHub-Repositories in eine ZIP-Datei und die Dateien der jeweils
neuesten Releases in eine zweite (Windows / PowerShell).

.DESCRIPTION
Ergebnis im aktuellen Ordner:
  github-backup-JJJJ-MM-TT_HHMM.zip            Repos (Code, alle Branches und Tags)
  github-backup-JJJJ-MM-TT_HHMM-releases.zip   neuester Release je Repo (Dateien und
                                               Notizen); nur, wenn es Releases gibt

Issues, Pull Requests, Wikis, ältere Releases sowie Entwürfe und
Vorabversionen (Pre-Releases) sind NICHT enthalten.
Inhalte von Submodulen und Git-LFS-Dateien werden nicht eigens gesichert;
Repos, die so etwas nutzen, werden mit einem Hinweis angezeigt.

Voraussetzungen: GitHub CLI (gh) und Git
  winget install --id GitHub.cli
  winget install --id Git.Git
  gh auth login

.EXAMPLE
.\github-backup.ps1
Alle eigenen Repos (inkl. Forks)

.EXAMPLE
.\github-backup.ps1 -NoForks
Ohne Forks

.EXAMPLE
.\github-backup.ps1 -Owner ORG
Repos einer Organisation/eines anderen Nutzers

.EXAMPLE
.\github-backup.ps1 -NoGit
Nur Dateien, ohne .git-Ordner (keine Historie)

.EXAMPLE
.\github-backup.ps1 -NoReleases
Ohne die zweite ZIP-Datei mit den Releases

.NOTES
Rückgabewerte: 0 = alles gesichert, 1 = Fehler (keine ZIP-Datei),
2 = Repos-ZIP erstellt, aber einzelne Repos oder Releases fehlgeschlagen
#>

param(
    [string]$Owner = "",
    [switch]$NoForks,
    [switch]$NoGit,
    [switch]$NoReleases
)

# --- Suchpfad nur bei Bedarf ergänzen (falls gh/git gerade erst installiert wurden) ---
# Es werden nur fehlende Einträge angehängt; der vorhandene Suchpfad bleibt unverändert.
function Test-Programm($name) {
    [bool](Get-Command $name -CommandType Application -ErrorAction SilentlyContinue)
}
if (-not (Test-Programm "gh") -or -not (Test-Programm "git")) {
    $vorhanden = $env:Path -split ";" | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim().TrimEnd("\") }
    $neu = @("Machine", "User") |
        ForEach-Object { [Environment]::GetEnvironmentVariable("Path", $_) -split ";" } |
        Where-Object { $_.Trim() -and ($vorhanden -notcontains $_.Trim().TrimEnd("\")) } |
        Select-Object -Unique
    if ($neu) { $env:Path = ($env:Path.TrimEnd(";") + ";" + ($neu -join ";")) }
}

# --- Voraussetzungen prüfen ---
foreach ($cmd in @("gh", "git")) {
    if (-not (Test-Programm $cmd)) {
        Write-Host "Fehler: '$cmd' ist nicht installiert." -ForegroundColor Red
        Write-Host "Installieren mit: winget install --id GitHub.cli   bzw.   winget install --id Git.Git"
        exit 1
    }
}
git --version *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Fehler: Git ist installiert, lässt sich aber nicht starten." -ForegroundColor Red
    exit 1
}

gh auth status *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Du bist bei GitHub nicht angemeldet. Starte jetzt 'gh auth login' ..."
    gh auth login
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

# --- Namen festlegen (mit Uhrzeit, damit mehrere Läufe pro Tag möglich sind) ---
$name = "github-backup-" + (Get-Date -Format "yyyy-MM-dd_HHmm")
$zip  = Join-Path (Get-Location).Path "$name.zip"
$releaseZip = Join-Path (Get-Location).Path "$name-releases.zip"

foreach ($datei in @($zip, $releaseZip)) {
    if (Test-Path -LiteralPath $datei) {
        Write-Host "Fehler: '$datei' existiert bereits." -ForegroundColor Red
        exit 1
    }
}

# --- Temporärer Arbeitsordner ---
# Geklont wird in den Temp-Ordner, nicht in den Zielordner.
# So muss z. B. ein Cloud-Sync-Client nicht tausende Einzeldateien synchronisieren,
# sondern nur am Ende die fertige ZIP-Datei.
$tmp  = Join-Path ([System.IO.Path]::GetTempPath()) ("github-backup-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$ziel = Join-Path $tmp $name
# Die folgenden drei Werte gelten für die ZIP-Datei, die gerade in Arbeit ist (erst die
# Repos, dann die Releases); Save-Zip setzt sie jeweils neu.
# Die ZIP-Datei entsteht neben dem Temp-Ordner, damit sie bei einem gescheiterten
# Verschieben nicht mit dem Temp-Ordner gelöscht wird.
$tmpZip = "$tmp.zip"
# Zwischenname im Zielordner, siehe "Verschieben" in Save-Zip.
$partial = "$zip.partial"
# Wird erst nach bestandener Prüfung gesetzt; vorher wird $tmpZip beim Aufräumen gelöscht.
$zipGeprueft = $false
New-Item -ItemType Directory -Path $ziel -Force | Out-Null

# --- Zippen, prüfen, verschieben ---
# Packt einen Ordner aus dem Temp-Ordner, prüft die ZIP-Datei und legt sie im
# Zielordner ab. Rückgabe: $true = fertig abgelegt, $false = Fehler (Meldung ist ausgegeben).
function Save-Zip($ordner, $zielZip, $tempZip) {
    $script:tmpZip = $tempZip
    $script:partial = "$zielZip.partial"
    $script:zipGeprueft = $false
    $ordnerName = Split-Path -Leaf $ordner

    # --- Zippen ---
    # ZipFile statt Compress-Archive, weil Compress-Archive versteckte Ordner wie .git auslässt.
    # Die ZIP-Datei entsteht zuerst neben dem Temp-Ordner (eindeutiger Name) und wird
    # danach in den Zielordner verschoben. So stört z. B. ein Cloud-Sync-Client nicht,
    # während die Datei noch geschrieben wird.
    Write-Host "Erstelle ZIP-Datei ..."
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::CreateFromDirectory(
            $ordner, $tmpZip, [System.IO.Compression.CompressionLevel]::Optimal, $true)
    } catch {
        Write-Host "Fehler beim Erstellen der ZIP-Datei: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }

    # --- ZIP-Datei prüfen: jede Datei vollständig lesen und mit dem Original vergleichen ---
    # .NET prüft beim Lesen die CRC32-Prüfsummen der Einträge erst ab .NET 11, also weder
    # unter Windows PowerShell 5.1 noch unter den bisherigen Versionen von PowerShell 7.
    # Deshalb wird jeder Eintrag vollständig entpackt und sein SHA-256-Wert mit der
    # Originaldatei im Temp-Ordner verglichen. Das findet beschädigte Daten sowie fehlende
    # und überzählige Dateien – mindestens so gründlich wie "unzip -t" unter Linux.
    Write-Host "Prüfe ZIP-Datei ..."
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $archiv = $null
    try {
        # Ältere .NET-Versionen speichern in der ZIP-Datei teils "\" statt "/" als Trenner.
        # Unter Windows darf "\" in Dateinamen nicht vorkommen, daher wird dort vereinheitlicht.
        $windows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
        $originale = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
        foreach ($datei in [System.IO.Directory]::EnumerateFiles($ordner, "*", [System.IO.SearchOption]::AllDirectories)) {
            $schluessel = "$ordnerName/" + $datei.Substring($ordner.Length + 1)
            if ($windows) { $schluessel = $schluessel.Replace('\', '/') }
            $originale[$schluessel] = $datei
        }
        $archiv = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
        foreach ($eintrag in $archiv.Entries) {
            if ($eintrag.Name -eq "") { continue }   # Eintrag für einen (leeren) Ordner
            $schluessel = $eintrag.FullName
            if ($windows) { $schluessel = $schluessel.Replace('\', '/') }
            $original = $null
            if (-not $originale.TryGetValue($schluessel, [ref]$original)) {
                throw "Unerwarteter oder doppelter Eintrag: $schluessel"
            }
            [void]$originale.Remove($schluessel)
            $strom = $eintrag.Open()
            try { $hashZip = $sha.ComputeHash($strom) } finally { $strom.Dispose() }
            $strom = [System.IO.File]::OpenRead($original)
            try { $hashOriginal = $sha.ComputeHash($strom) } finally { $strom.Dispose() }
            if ([System.BitConverter]::ToString($hashZip) -ne [System.BitConverter]::ToString($hashOriginal)) {
                throw "Der Inhalt weicht vom Original ab: $schluessel"
            }
        }
        if ($originale.Count -gt 0) {
            throw "In der ZIP-Datei fehlen $($originale.Count) Dateien."
        }
    } catch {
        Write-Host "Fehler: Die ZIP-Datei ist fehlerhaft. $($_.Exception.Message)" -ForegroundColor Red
        return $false
    } finally {
        if ($archiv) { $archiv.Dispose() }
        $sha.Dispose()
    }
    $script:zipGeprueft = $true

    # --- Verschieben ---
    # Liegen Temp- und Zielordner auf verschiedenen Laufwerken, wird aus dem Verschieben
    # ein Kopieren. Damit ein Cloud-Sync-Client nie eine halbe Datei unter dem endgültigen
    # Namen sieht, wird zuerst unter einem Zwischennamen (.partial) in den Zielordner
    # verschoben und erst dort – im selben Ordner, also in einem Schritt – umbenannt.
    Write-Host "Verschiebe nach $zielZip ..."
    try {
        Move-Item -LiteralPath $tmpZip -Destination $partial -ErrorAction Stop
    } catch {
        Write-Host "Fehler beim Verschieben in den Zielordner: $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path -LiteralPath $tmpZip) {
            # Halb kopierten Zwischennamen entfernen; die ZIP-Datei im Temp-Bereich ist vollständig.
            if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
            Write-Host "Die fertige ZIP-Datei liegt noch hier: $tmpZip" -ForegroundColor Yellow
        } else {
            Write-Host "Die fertige ZIP-Datei liegt hier: $partial" -ForegroundColor Yellow
        }
        Write-Host "Mögliche Ursache: Der Ransomware-Schutz von Windows (überwachter Ordnerzugriff) blockiert PowerShell."
        return $false
    }
    try {
        Rename-Item -LiteralPath $partial -NewName (Split-Path -Leaf $zielZip) -ErrorAction Stop
    } catch {
        Write-Host "Fehler beim Umbenennen im Zielordner: $($_.Exception.Message)" -ForegroundColor Red
        # Die fertige ZIP-Datei nicht löschen: zurück in den Temp-Bereich, sonst liegen lassen.
        try {
            Move-Item -LiteralPath $partial -Destination $tmpZip -ErrorAction Stop
            Write-Host "Die fertige ZIP-Datei liegt noch hier: $tmpZip" -ForegroundColor Yellow
        } catch {
            Write-Host "Die fertige ZIP-Datei liegt hier: $partial" -ForegroundColor Yellow
        }
        return $false
    }
    return $true
}

# --- Einen Release laden ---
# Legt Release-Notizen.md und, falls vorhanden, die angehängten Dateien im
# Unterordner "Dateien" ab (eigener Ordner, damit sich Namen nicht überschneiden).
# Rückgabe: Anzahl der angehängten Dateien, -1 = Fehler.
function Save-Release($repo, $tag, $ordner) {
    # gh gibt die Felder Base64-kodiert aus, eines je Zeile: PowerShell liest Ausgaben von
    # Programmen je nach Zeichensatz der Konsole und würde Umlaute sonst verfälschen.
    # Der Ausdruck enthält keine Anführungszeichen, weil Windows PowerShell 5.1 sie
    # beim Aufruf von Programmen verschluckt.
    $zeilen = @(& gh release view $tag --repo $repo --json "name,tagName,publishedAt,url,assets,body" `
        -q '[.name,.tagName,.publishedAt,.url,(.assets|length),.body]|.[]|@base64')
    if ($LASTEXITCODE -ne 0 -or $zeilen.Count -lt 6) { return -1 }
    try {
        $titel, $version, $datum, $url, $dateien, $text = $zeilen |
            ForEach-Object { [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_)) }
        if (-not $titel) { $titel = $version }
        New-Item -ItemType Directory -Path $ordner -Force -ErrorAction Stop | Out-Null
        $notizen = "# $titel`n`n- Tag: $version`n- Veröffentlicht: $datum`n- Adresse: $url`n`n$text`n"
        [System.IO.File]::WriteAllText((Join-Path $ordner "Release-Notizen.md"), $notizen)
    } catch {
        Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
        return -1
    }
    if ([int]$dateien -gt 0) {
        gh release download $tag --repo $repo --dir (Join-Path $ordner "Dateien") | Out-Host
        if ($LASTEXITCODE -ne 0) { return -1 }
    }
    return [int]$dateien
}

function Start-Backup {
    # --- Repo-Liste holen ---
    $listArgs = @("repo", "list")
    if ($Owner) { $listArgs += $Owner }
    $limit = 1000
    # Je Zeile: Repo, Tabulator, Tag des neuesten Releases (leer, wenn es keinen gibt)
    $listArgs += @("--limit", "$limit", "--json", "nameWithOwner,latestRelease",
        "-q", ".[]|[.nameWithOwner,.latestRelease.tagName]|@tsv")
    if ($NoForks) { $listArgs += "--source" }

    $liste = @(& gh @listArgs | Where-Object { $_ -and $_.Trim() })
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Fehler beim Abrufen der Repository-Liste." -ForegroundColor Red
        return 1
    }

    $repos = @($liste | ForEach-Object { ($_ -split "`t")[0] })
    $releases = @($liste | Where-Object { ($_ -split "`t")[1] })   # nur Repos mit Release

    $anzahl = $repos.Count
    if ($anzahl -eq 0) {
        Write-Host "Keine Repositories gefunden."
        return 0
    }
    Write-Host "Gefunden: $anzahl Repositories."
    if ($anzahl -ge $limit) {
        Write-Host "Warnung: Es wurden genau $limit Repositories gefunden. Möglicherweise gibt es mehr – `$limit im Skript erhöhen." -ForegroundColor Yellow
    }

    # --- Klonen ---
    # Geklont wird direkt mit Git; gh liefert nur die Zugangsdaten (Credential-Helper).
    # So spielt es keine Rolle, ob gh selbst Git findet.
    # core.longpaths: verhindert "Filename too long" bei tief verschachtelten Repos.
    $env:GIT_TERMINAL_PROMPT = "0"   # nie nach Passwort fragen, sondern Fehler melden
    $ok = 0
    $fehler = @()
    $hinweise = @()
    $i = 0
    foreach ($repo in $repos) {
        $i++
        $repoName = ($repo -split "/")[-1]
        Write-Host "[$i/$anzahl] $repo"
        $repoZiel = Join-Path $ziel $repoName
        # Bei Netzwerkaussetzern bis zu 3 Versuche mit kurzer Pause.
        $erfolg = $false
        foreach ($versuch in 1..3) {
            git -c credential.helper= -c "credential.https://github.com.helper=!gh auth git-credential" `
                clone --quiet --config core.longpaths=true "https://github.com/$repo.git" $repoZiel | Out-Host
            if ($LASTEXITCODE -eq 0) { $erfolg = $true; break }
            if (Test-Path -LiteralPath $repoZiel) { Remove-Item -LiteralPath $repoZiel -Recurse -Force }
            if ($versuch -lt 3) {
                Write-Host "  Versuch $versuch fehlgeschlagen, neuer Versuch in 5 Sekunden ..." -ForegroundColor Yellow
                Start-Sleep -Seconds 5
            }
        }
        if ($erfolg) {
            $ok++
            $bytes = (Get-ChildItem -LiteralPath $repoZiel -Recurse -Force -File | Measure-Object Length -Sum).Sum
            $groesse = "{0:N1} MB" -f ($bytes / 1MB)
            $zusatz = if ($versuch -gt 1) { ", im $versuch. Versuch" } else { "" }
            Write-Host "  ✓ gesichert ($groesse$zusatz)" -ForegroundColor Green
            # Submodule und Git LFS werden nicht eigens gesichert. Damit dort nicht still
            # Daten fehlen, gibt es einen Hinweis (ändert den Rückgabewert nicht).
            # Geprüft wird der Stand des Standard-Branches.
            if (Test-Path -LiteralPath (Join-Path $repoZiel ".gitmodules") -PathType Leaf) {
                Write-Host "  ⚠ Hinweis: nutzt Submodule – deren Inhalte sind nicht in der Sicherung, nur die Verweise darauf." -ForegroundColor Yellow
                $hinweise += "$repo (Submodule)"
            }
            $lfs = Get-ChildItem -LiteralPath $repoZiel -Recurse -Force -File -Filter ".gitattributes" -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName.Substring($repoZiel.Length) -notmatch '[\\/]\.git[\\/]' } |
                Where-Object { Select-String -LiteralPath $_.FullName -Pattern "filter=lfs" -SimpleMatch -Quiet } |
                Select-Object -First 1
            if ($lfs) {
                Write-Host "  ⚠ Hinweis: nutzt Git LFS – große Dateien sind möglicherweise nur als Verweise gesichert." -ForegroundColor Yellow
                $hinweise += "$repo (Git LFS)"
            }
        } else {
            $fehler += $repo
            Write-Host "  ✗ fehlgeschlagen nach 3 Versuchen" -ForegroundColor Red
        }
    }

    if ($ok -eq 0) {
        Write-Host "Fehler: Kein einziges Repository konnte geklont werden. Es wird keine ZIP-Datei erstellt." -ForegroundColor Red
        return 1
    }

    # --- Optional: .git-Ordner entfernen ---
    if ($NoGit) {
        Write-Host "Entferne .git-Ordner ..."
        try {
            Get-ChildItem -LiteralPath $ziel -Recurse -Force -Directory -Filter ".git" |
                Remove-Item -Recurse -Force -ErrorAction Stop
        } catch {
            Write-Host "Fehler beim Entfernen der .git-Ordner: $($_.Exception.Message)" -ForegroundColor Red
            return 1
        }
    }

    # --- ZIP-Datei mit den Repos ---
    if (-not (Save-Zip $ziel $zip "$tmp.zip")) { return 1 }
    # Die Klone werden nicht mehr gebraucht: Platz für die Release-Dateien schaffen.
    Remove-Item -LiteralPath $ziel -Recurse -Force -ErrorAction SilentlyContinue

    # --- Neueste Releases ---
    # Läuft erst, wenn die ZIP-Datei mit den Repos fertig im Zielordner liegt. Ein Fehler
    # oder Abbruch bei den (oft großen) Release-Dateien kann ihr also nicht mehr schaden.
    # Der Quellcode zum Release steckt bereits als Tag in der Git-Historie.
    $relOk = 0
    $relZipFertig = $false
    if (-not $NoReleases) {
        if ($releases.Count -eq 0) {
            Write-Host "Keine Releases gefunden, es wird keine ZIP-Datei mit Releases erstellt."
        } else {
            Write-Host ""
            Write-Host "Lade die neuesten Releases von $($releases.Count) Repositories ..."
            $relOrdner = Join-Path $tmp "$name-releases"
            New-Item -ItemType Directory -Path $relOrdner -Force | Out-Null
            $i = 0
            foreach ($eintrag in $releases) {
                $i++
                $repo, $tag = $eintrag -split "`t"
                $relZiel = Join-Path $relOrdner ($repo -split "/")[-1]
                Write-Host "[$i/$($releases.Count)] $repo $tag"
                foreach ($versuch in 1..3) {
                    $dateien = Save-Release $repo $tag $relZiel
                    if ($dateien -ge 0) { break }
                    if (Test-Path -LiteralPath $relZiel) { Remove-Item -LiteralPath $relZiel -Recurse -Force }
                    if ($versuch -lt 3) {
                        Write-Host "  Versuch $versuch fehlgeschlagen, neuer Versuch in 5 Sekunden ..." -ForegroundColor Yellow
                        Start-Sleep -Seconds 5
                    }
                }
                if ($dateien -ge 0) {
                    $relOk++
                    $bytes = (Get-ChildItem -LiteralPath $relZiel -Recurse -Force -File | Measure-Object Length -Sum).Sum
                    $groesse = "{0:N1} MB" -f ($bytes / 1MB)
                    $zusatz = if ($versuch -gt 1) { ", im $versuch. Versuch" } else { "" }
                    Write-Host "  ✓ gesichert (Dateien: $dateien, $groesse$zusatz)" -ForegroundColor Green
                } else {
                    $fehler += "$repo (Release $tag)"
                    Write-Host "  ✗ fehlgeschlagen nach 3 Versuchen" -ForegroundColor Red
                }
            }
            if ($relOk -gt 0) {
                $relZipFertig = Save-Zip $relOrdner $releaseZip "$tmp-releases.zip"
                if (-not $relZipFertig) { $fehler += "ZIP-Datei mit den Releases" }
            }
        }
    }

    # --- Zusammenfassung ---
    $groesse = "{0:N1} MB" -f ((Get-Item $zip).Length / 1MB)
    Write-Host ""
    Write-Host "Fertig: $ok von $anzahl Repositories gesichert in $zip ($groesse)" -ForegroundColor Green
    if ($relZipFertig) {
        $groesse = "{0:N1} MB" -f ((Get-Item -LiteralPath $releaseZip).Length / 1MB)
        Write-Host "Releases: $relOk von $($releases.Count) gesichert in $releaseZip ($groesse)" -ForegroundColor Green
    }
    if ($hinweise.Count -gt 0) {
        Write-Host "Hinweis – möglicherweise unvollständig (Submodule/Git LFS werden nicht eigens gesichert):" -ForegroundColor Yellow
        $hinweise | ForEach-Object { Write-Host "  - $_" }
    }
    if ($fehler.Count -gt 0) {
        Write-Host "Fehlgeschlagen:" -ForegroundColor Yellow
        $fehler | ForEach-Object { Write-Host "  - $_" }
        return 2
    }
    return 0
}

$exitCode = 1
try {
    $exitCode = [int](Start-Backup | Select-Object -Last 1)
}
finally {
    # Temp-Ordner immer aufräumen – auch bei Fehlern oder Abbruch mit Strg+C.
    if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    # Eine halbe oder ungeprüfte ZIP-Datei (Abbruch beim Erstellen oder Prüfen) wird
    # gelöscht. Eine fertige, geprüfte ZIP-Datei bleibt dagegen liegen, wenn das
    # Verschieben scheitert – der Pfad wird dann angezeigt.
    if (-not $zipGeprueft -and (Test-Path -LiteralPath $tmpZip)) {
        Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
    }
    # Ein halb kopierter Zwischenname im Zielordner wird nur entfernt, solange die
    # ZIP-Datei im Temp-Bereich noch vollständig vorhanden ist.
    if ((Test-Path -LiteralPath $partial) -and (Test-Path -LiteralPath $tmpZip)) {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
