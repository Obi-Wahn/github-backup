#!/usr/bin/env bash
# github-backup.sh – Sichert alle GitHub-Repositories in eine ZIP-Datei
# und die Dateien der jeweils neuesten Releases in eine zweite.
#
# Nutzung:
#   ./github-backup.sh                 # alle eigenen Repos (inkl. Forks)
#   ./github-backup.sh --no-forks      # ohne Forks
#   ./github-backup.sh --owner ORG     # Repos einer Organisation/eines anderen Nutzers
#   ./github-backup.sh --no-git        # nur Dateien, ohne .git-Ordner (keine Historie)
#   ./github-backup.sh --no-releases   # ohne die zweite ZIP-Datei mit den Releases
#
# Voraussetzungen: gh (GitHub CLI), git, zip
#   sudo dnf install gh git zip
#   gh auth login
#
# Ergebnis im aktuellen Ordner:
#   github-backup-JJJJ-MM-TT_HHMM.zip            Repos (Code, alle Branches und Tags)
#   github-backup-JJJJ-MM-TT_HHMM-releases.zip   neuester Release je Repo (Dateien und
#                                                Notizen); nur, wenn es Releases gibt
#
# Hinweis: Issues, Pull Requests, Wikis, ältere Releases sowie Entwürfe und
# Vorabversionen (Pre-Releases) sind NICHT enthalten.
# Inhalte von Submodulen und Git-LFS-Dateien werden nicht eigens gesichert;
# Repos, die so etwas nutzen, werden mit einem Hinweis angezeigt.
#
# Rückgabewerte: 0 = alles gesichert, 1 = Fehler (keine ZIP-Datei),
#                2 = Repos-ZIP erstellt, aber einzelne Repos oder Releases fehlgeschlagen

set -euo pipefail

# Zeigt den Kommentarblock am Anfang dieser Datei als Hilfe an
# (bis zur ersten Zeile, die kein Kommentar ist).
zeige_hilfe() {
  local zeile
  while IFS= read -r zeile; do
    [[ $zeile == '#!'* ]] && continue
    [[ $zeile == '#'* ]] || break
    zeile="${zeile#\#}"
    printf '%s\n' "${zeile# }"
  done < "$0"
}

OWNER=""
NO_FORKS=false
NO_GIT=false
NO_RELEASES=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --owner)
      [[ $# -ge 2 ]] || { echo "Fehler: --owner braucht einen Namen." >&2; exit 1; }
      OWNER="$2"; shift 2 ;;
    --no-forks) NO_FORKS=true; shift ;;
    --no-git)   NO_GIT=true; shift ;;
    --no-releases) NO_RELEASES=true; shift ;;
    -h|--help)  zeige_hilfe; exit 0 ;;
    *) echo "Unbekannte Option: $1" >&2; exit 1 ;;
  esac
done

# --- Voraussetzungen prüfen ---
for cmd in gh git zip; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Fehler: '$cmd' ist nicht installiert. Installieren mit: sudo dnf install $cmd" >&2
    exit 1
  fi
done

if ! gh auth status >/dev/null 2>&1; then
  echo "Du bist bei GitHub nicht angemeldet. Starte jetzt 'gh auth login' ..."
  gh auth login
fi

# --- Namen festlegen (mit Uhrzeit, damit mehrere Läufe pro Tag möglich sind) ---
STEMPEL="$(date +%Y-%m-%d_%H%M)"
NAME="github-backup-$STEMPEL"
ZIP="$PWD/$NAME.zip"
RELEASE_ZIP="$PWD/$NAME-releases.zip"

for datei in "$ZIP" "$RELEASE_ZIP"; do
  if [[ -e "$datei" ]]; then
    echo "Fehler: '$datei' existiert bereits." >&2
    exit 1
  fi
done

# --- Temporärer Arbeitsordner ---
# Standard: /var/tmp (auf der Festplatte; /tmp liegt bei vielen Distributionen im RAM).
# Über die Umgebungsvariable TMPDIR lässt sich ein anderer Ort wählen.
# Wird am Ende oder bei Abbruch (Strg+C, Fehler) automatisch gelöscht.
TMP="$(mktemp -d -p "${TMPDIR:-/var/tmp}" github-backup.XXXXXX)"
# Die folgenden drei Werte gelten für die ZIP-Datei, die gerade in Arbeit ist (erst die
# Repos, dann die Releases); erstelle_zip setzt sie jeweils neu.
# Die ZIP-Datei entsteht neben dem Temp-Ordner, damit sie bei einem gescheiterten
# Verschieben nicht mit dem Temp-Ordner gelöscht wird.
TMPZIP="$TMP.zip"
# Zwischenname im Zielordner, siehe "Verschieben" in erstelle_zip.
PARTIAL="$ZIP.partial"
ZIP_GEPRUEFT=false

aufraeumen() {
  rm -rf "$TMP"
  # Eine halbe oder ungeprüfte ZIP-Datei (Abbruch beim Erstellen oder Prüfen) wird
  # gelöscht. Eine fertige, geprüfte ZIP-Datei bleibt dagegen liegen, wenn das
  # Verschieben scheitert – der Pfad wird dann angezeigt.
  if ! $ZIP_GEPRUEFT; then
    rm -f "$TMPZIP"
  fi
  # Ein halb kopierter Zwischenname im Zielordner wird nur entfernt, solange die
  # ZIP-Datei im Temp-Bereich noch vollständig vorhanden ist.
  if [[ -e "$PARTIAL" && -e "$TMPZIP" ]]; then
    rm -f "$PARTIAL"
  fi
}
trap aufraeumen EXIT
ZIEL="$TMP/$NAME"
mkdir "$ZIEL"

# --- Zippen, prüfen, verschieben ---
# Aufruf: erstelle_zip ORDNER ZIELDATEI TEMPDATEI
# Packt einen Ordner aus dem Temp-Ordner, prüft die ZIP-Datei und legt sie im
# Zielordner ab. Rückgabe 0 = fertig abgelegt, 1 = Fehler (Meldung ist ausgegeben).
erstelle_zip() {
  local ordner="$1" ziel_zip="$2"
  TMPZIP="$3"
  PARTIAL="$ziel_zip.partial"
  ZIP_GEPRUEFT=false

  # -y speichert symbolische Links als Links, statt ihnen zu folgen.
  # Die ZIP-Datei entsteht zuerst neben dem Temp-Ordner (eindeutiger Name) und wird
  # danach in den Zielordner verschoben. So stört z. B. ein Cloud-Sync-Client nicht,
  # während die Datei noch geschrieben wird.
  echo "Erstelle ZIP-Datei ..."
  if ! ( cd "$TMP" && zip -ryq "$TMPZIP" "$ordner" ); then
    echo "Fehler beim Erstellen der ZIP-Datei." >&2
    return 1
  fi

  # Prüfsummen aller Einträge prüfen
  if command -v unzip >/dev/null 2>&1; then
    echo "Prüfe ZIP-Datei ..."
    if ! unzip -tqq "$TMPZIP" >/dev/null; then
      echo "Fehler: Die ZIP-Datei ist beschädigt." >&2
      return 1
    fi
  else
    echo "Hinweis: 'unzip' fehlt, die ZIP-Datei wird nicht geprüft (sudo dnf install unzip)."
  fi
  ZIP_GEPRUEFT=true

  # Liegen Temp- und Zielordner auf verschiedenen Dateisystemen, wird aus dem
  # Verschieben ein Kopieren. Damit ein Cloud-Sync-Client nie eine halbe Datei unter
  # dem endgültigen Namen sieht, wird zuerst unter einem Zwischennamen (.partial) in
  # den Zielordner verschoben und erst dort – im selben Ordner, also in einem
  # Schritt – auf den endgültigen Namen umbenannt.
  echo "Verschiebe nach $ziel_zip ..."
  if ! mv "$TMPZIP" "$PARTIAL"; then
    if [[ -e "$TMPZIP" ]]; then rm -f "$PARTIAL"; fi
    echo "Fehler beim Verschieben in den Zielordner." >&2
    if [[ -e "$TMPZIP" ]]; then
      echo "Die fertige ZIP-Datei liegt noch hier: $TMPZIP" >&2
    else
      echo "Die fertige ZIP-Datei liegt hier: $PARTIAL" >&2
    fi
    return 1
  fi
  if ! mv "$PARTIAL" "$ziel_zip"; then
    echo "Fehler beim Umbenennen im Zielordner." >&2
    # Die fertige ZIP-Datei nicht löschen: zurück in den Temp-Bereich, sonst liegen lassen.
    if mv "$PARTIAL" "$TMPZIP" 2>/dev/null; then
      echo "Die fertige ZIP-Datei liegt noch hier: $TMPZIP" >&2
    else
      echo "Die fertige ZIP-Datei liegt hier: $PARTIAL" >&2
    fi
    return 1
  fi
  return 0
}

# --- Einen Release laden ---
# Aufruf: lade_release REPO TAG ORDNER
# Legt Release-Notizen.md und, falls vorhanden, die angehängten Dateien im
# Unterordner "Dateien" ab (eigener Ordner, damit sich Namen nicht überschneiden).
# Setzt REL_DATEIEN auf die Anzahl der angehängten Dateien.
lade_release() {
  local repo="$1" tag="$2" ordner="$3" daten titel version datum url text
  daten="$(gh release view "$tag" --repo "$repo" --json name,tagName,publishedAt,url,assets,body \
    -q '.name,.tagName,.publishedAt,.url,(.assets|length),.body')" || return 1
  {
    IFS= read -r titel
    IFS= read -r version
    IFS= read -r datum
    IFS= read -r url
    IFS= read -r REL_DATEIEN
    text="$(cat)"
  } <<< "$daten"
  mkdir -p "$ordner" || return 1
  printf '# %s\n\n- Tag: %s\n- Veröffentlicht: %s\n- Adresse: %s\n\n%s\n' \
    "${titel:-$version}" "$version" "$datum" "$url" "$text" > "$ordner/Release-Notizen.md" || return 1
  if [[ $REL_DATEIEN -gt 0 ]]; then
    gh release download "$tag" --repo "$repo" --dir "$ordner/Dateien" || return 1
  fi
}

# --- Repo-Liste holen (Fehler hier bricht das Skript ab) ---
LIMIT=1000
# Je Zeile: Repo, Tabulator, Tag des neuesten Releases (leer, wenn es keinen gibt)
LIST_ARGS=(--limit "$LIMIT" --json nameWithOwner,latestRelease
           -q '.[]|[.nameWithOwner,.latestRelease.tagName]|@tsv')
if $NO_FORKS; then LIST_ARGS+=(--source); fi

if [[ -n "$OWNER" ]]; then
  LISTE="$(gh repo list "$OWNER" "${LIST_ARGS[@]}")"
else
  LISTE="$(gh repo list "${LIST_ARGS[@]}")"
fi
REPOS=()
RELEASES=()   # nur Repos mit Release, Zeilen wie oben
while IFS= read -r zeile; do
  [[ -n "$zeile" ]] || continue
  REPOS+=("${zeile%%$'\t'*}")
  if [[ -n "${zeile#*$'\t'}" ]]; then RELEASES+=("$zeile"); fi
done <<< "$LISTE"

ANZAHL=${#REPOS[@]}
if [[ $ANZAHL -eq 0 ]]; then
  echo "Keine Repositories gefunden."
  exit 0
fi
echo "Gefunden: $ANZAHL Repositories."
if [[ $ANZAHL -ge $LIMIT ]]; then
  echo "Warnung: Es wurden genau $LIMIT Repositories gefunden. Möglicherweise gibt es mehr – LIMIT im Skript erhöhen." >&2
fi

# --- Klonen ---
export GIT_TERMINAL_PROMPT=0   # nie nach Passwort fragen, sondern Fehler melden
OK=0
FEHLER=()
HINWEISE=()
i=0
for repo in "${REPOS[@]}"; do
  i=$((i + 1))
  name="${repo##*/}"
  echo "[$i/$ANZAHL] $repo"
  # Geklont wird direkt mit Git; gh liefert nur die Zugangsdaten (Credential-Helper).
  # Bei Netzwerkaussetzern bis zu 3 Versuche mit kurzer Pause.
  erfolg=false
  for versuch in 1 2 3; do
    if git -c credential.helper= -c "credential.https://github.com.helper=!gh auth git-credential" \
         clone --quiet "https://github.com/$repo.git" "$ZIEL/$name"; then
      erfolg=true
      break
    fi
    rm -rf "$ZIEL/$name"
    if [[ $versuch -lt 3 ]]; then
      echo "  Versuch $versuch fehlgeschlagen, neuer Versuch in 5 Sekunden ..."
      sleep 5
    fi
  done
  if $erfolg; then
    OK=$((OK + 1))
    groesse="$(du -sh "$ZIEL/$name" | cut -f1)"
    if [[ $versuch -gt 1 ]]; then
      echo "  ✓ gesichert ($groesse, im $versuch. Versuch)"
    else
      echo "  ✓ gesichert ($groesse)"
    fi
    # Submodule und Git LFS werden nicht eigens gesichert. Damit dort nicht still
    # Daten fehlen, gibt es einen Hinweis (ändert den Rückgabewert nicht).
    # Geprüft wird der Stand des Standard-Branches.
    if [[ -f "$ZIEL/$name/.gitmodules" ]]; then
      echo "  ⚠ Hinweis: nutzt Submodule – deren Inhalte sind nicht in der Sicherung, nur die Verweise darauf."
      HINWEISE+=("$repo (Submodule)")
    fi
    if grep -rqs --include=.gitattributes --exclude-dir=.git 'filter=lfs' "$ZIEL/$name"; then
      echo "  ⚠ Hinweis: nutzt Git LFS – große Dateien sind möglicherweise nur als Verweise gesichert."
      HINWEISE+=("$repo (Git LFS)")
    fi
  else
    FEHLER+=("$repo")
    echo "  ✗ fehlgeschlagen nach 3 Versuchen"
  fi
done

if [[ $OK -eq 0 ]]; then
  echo "Fehler: Kein einziges Repository konnte geklont werden. Es wird keine ZIP-Datei erstellt." >&2
  exit 1
fi

# --- Optional: .git-Ordner entfernen ---
if $NO_GIT; then
  echo "Entferne .git-Ordner ..."
  find "$ZIEL" -name .git -prune -exec rm -rf {} +
fi

# --- ZIP-Datei mit den Repos ---
erstelle_zip "$NAME" "$ZIP" "$TMP.zip" || exit 1
ZIP_GROESSE="$(du -h "$ZIP" | cut -f1)"
# Die Klone werden nicht mehr gebraucht: Platz für die Release-Dateien schaffen.
rm -rf "$ZIEL"

# --- Neueste Releases ---
# Läuft erst, wenn die ZIP-Datei mit den Repos fertig im Zielordner liegt. Ein Fehler
# oder Abbruch bei den (oft großen) Release-Dateien kann ihr also nicht mehr schaden.
# Der Quellcode zum Release steckt bereits als Tag in der Git-Historie.
REL_OK=0
REL_ZIP_FERTIG=false
if ! $NO_RELEASES; then
  if [[ ${#RELEASES[@]} -eq 0 ]]; then
    echo "Keine Releases gefunden, es wird keine ZIP-Datei mit Releases erstellt."
  else
    echo
    echo "Lade die neuesten Releases von ${#RELEASES[@]} Repositories ..."
    mkdir "$TMP/$NAME-releases"
    i=0
    for eintrag in "${RELEASES[@]}"; do
      i=$((i + 1))
      repo="${eintrag%%$'\t'*}"
      tag="${eintrag#*$'\t'}"
      relziel="$TMP/$NAME-releases/${repo##*/}"
      echo "[$i/${#RELEASES[@]}] $repo $tag"
      erfolg=false
      for versuch in 1 2 3; do
        if lade_release "$repo" "$tag" "$relziel"; then
          erfolg=true
          break
        fi
        rm -rf "$relziel"
        if [[ $versuch -lt 3 ]]; then
          echo "  Versuch $versuch fehlgeschlagen, neuer Versuch in 5 Sekunden ..."
          sleep 5
        fi
      done
      if $erfolg; then
        REL_OK=$((REL_OK + 1))
        groesse="$(du -sh "$relziel" | cut -f1)"
        zusatz=""
        if [[ $versuch -gt 1 ]]; then zusatz=", im $versuch. Versuch"; fi
        echo "  ✓ gesichert (Dateien: $REL_DATEIEN, $groesse$zusatz)"
      else
        FEHLER+=("$repo (Release $tag)")
        echo "  ✗ fehlgeschlagen nach 3 Versuchen"
      fi
    done
    if [[ $REL_OK -gt 0 ]]; then
      if erstelle_zip "$NAME-releases" "$RELEASE_ZIP" "$TMP-releases.zip"; then
        REL_ZIP_FERTIG=true
      else
        FEHLER+=("ZIP-Datei mit den Releases")
      fi
    fi
  fi
fi

# --- Zusammenfassung ---
echo
echo "Fertig: $OK von $ANZAHL Repositories gesichert in $ZIP ($ZIP_GROESSE)"
if $REL_ZIP_FERTIG; then
  echo "Releases: $REL_OK von ${#RELEASES[@]} gesichert in $RELEASE_ZIP ($(du -h "$RELEASE_ZIP" | cut -f1))"
fi
if [[ ${#HINWEISE[@]} -gt 0 ]]; then
  echo "Hinweis – möglicherweise unvollständig (Submodule/Git LFS werden nicht eigens gesichert):"
  printf '  - %s\n' "${HINWEISE[@]}"
fi
if [[ ${#FEHLER[@]} -gt 0 ]]; then
  echo "Fehlgeschlagen:"
  printf '  - %s\n' "${FEHLER[@]}"
  exit 2
fi
