<#
.SYNOPSIS
Sichert alle GitHub-Repositories in eine ZIP-Datei (Windows / PowerShell).

.DESCRIPTION
Gesichert wird der Code mit allen Branches und Tags.
Issues, Pull Requests, Wikis und Release-Dateien sind NICHT enthalten.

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
#>

param(
    [string]$Owner = "",
    [switch]$NoForks,
    [switch]$NoGit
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

if (Test-Path $zip) {
    Write-Host "Fehler: '$zip' existiert bereits." -ForegroundColor Red
    exit 1
}

# --- Temporärer Arbeitsordner ---
# Geklont wird in den Temp-Ordner, nicht in den Zielordner.
# So muss z. B. ein Cloud-Sync-Client nicht tausende Einzeldateien synchronisieren,
# sondern nur am Ende die fertige ZIP-Datei.
$tmp  = Join-Path ([System.IO.Path]::GetTempPath()) ("github-backup-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$ziel = Join-Path $tmp $name
New-Item -ItemType Directory -Path $ziel -Force | Out-Null

function Start-Backup {
    # --- Repo-Liste holen ---
    $listArgs = @("repo", "list")
    if ($Owner) { $listArgs += $Owner }
    $limit = 1000
    $listArgs += @("--limit", "$limit", "--json", "nameWithOwner", "-q", ".[].nameWithOwner")
    if ($NoForks) { $listArgs += "--source" }

    $repos = @(& gh @listArgs | Where-Object { $_ -and $_.Trim() })
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Fehler beim Abrufen der Repository-Liste." -ForegroundColor Red
        return 1
    }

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

    # --- Zippen ---
    # ZipFile statt Compress-Archive, weil Compress-Archive versteckte Ordner wie .git auslässt.
    # Die ZIP-Datei entsteht zuerst neben dem Temp-Ordner (eindeutiger Name) und wird
    # danach in den Zielordner verschoben. So stört z. B. ein Cloud-Sync-Client nicht,
    # während die Datei noch geschrieben wird.
    $tmpZip = "$tmp.zip"
    Write-Host "Erstelle ZIP-Datei ..."
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::CreateFromDirectory(
            $ziel, $tmpZip, [System.IO.Compression.CompressionLevel]::Optimal, $true)
    } catch {
        Write-Host "Fehler beim Erstellen der ZIP-Datei: $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
        return 1
    }

    # --- ZIP-Datei prüfen: lesbar und alle Dateien enthalten? ---
    Write-Host "Prüfe ZIP-Datei ..."
    try {
        $dateienOrdner = @(Get-ChildItem -LiteralPath $ziel -Recurse -Force -File).Count
        $archiv = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
        try {
            $dateienZip = @($archiv.Entries | Where-Object { $_.Name -ne "" }).Count
        } finally {
            $archiv.Dispose()
        }
        if ($dateienZip -ne $dateienOrdner) {
            throw "Die ZIP-Datei enthält $dateienZip statt $dateienOrdner Dateien."
        }
    } catch {
        Write-Host "Fehler: Die ZIP-Datei ist fehlerhaft. $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
        return 1
    }

    Write-Host "Verschiebe nach $zip ..."
    try {
        Move-Item -LiteralPath $tmpZip -Destination $zip -ErrorAction Stop
    } catch {
        Write-Host "Fehler beim Verschieben in den Zielordner: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Die fertige ZIP-Datei liegt noch hier: $tmpZip" -ForegroundColor Yellow
        Write-Host "Mögliche Ursache: Der Ransomware-Schutz von Windows (überwachter Ordnerzugriff) blockiert PowerShell."
        return 1
    }

    # --- Zusammenfassung ---
    $groesse = "{0:N1} MB" -f ((Get-Item $zip).Length / 1MB)
    Write-Host ""
    Write-Host "Fertig: $ok von $anzahl Repositories gesichert in $zip ($groesse)" -ForegroundColor Green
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
}
exit $exitCode
