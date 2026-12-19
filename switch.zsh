# Switch-SD – ein Lotus-Plugin: Spiele auf die SD-Karte der Switch, auch über 4 GB.
#   lotus switch · /switch           die Karte auf einen Blick, dann Spiele hineinziehen
#   /switch <Spiel|Ordner> …         Spiele auf die Karte: kopieren, über 4 GB teilen, vergleichen, auswerfen
#   /switch archivbit                das Archiv-Bit an geteilten Spielen setzen (statt Hekates „Fix Archive Bit“)
#   /switch hilfe
# Die Spiele kommen in den Ordner „Spiele“ der Karte. Auf FAT32 hat eine Datei höchstens 4 GB: ein grösseres Spiel
# wird ein Ordner mit seinem Namen und den Teilen 00, 01, … von je 0xFFFF0000 Bytes. Mit dem Archiv-Bit am Ordner sieht
# die Switch ihn als eine Datei. archivbit.py setzt es direkt auf der Karte (ein Byte je Spiel; die Karte ist dafür
# abgemeldet, der Mac fragt nach dem Passwort). Sonst macht es Hekate auf der Switch:
# Tools → Arch bit • RCM Touch • Pkg1/2 → Fix Archive Bit.
# kopie.py kopiert und vergleicht danach Byte für Byte. Dazwischen wird die Karte ab- und wieder angemeldet, damit der
# Vergleich wirklich von der Karte liest und nicht aus dem Speicher des Macs. Währenddessen blüht der Lotus (Lotus'
# Fortschrittsanzeige, lib/bg/progress.zsh).
# Einstellungen: $LOTUS_PLUGIN_DATA/settings, KEY=value – KARTE=<Name der Karte> (sonst die Karte mit dem Ordner
# atmosphere, Nintendo oder bootloader), ORDNER=<Ordner für die Spiele> (sonst Spiele).
setopt extendedglob
zmodload zsh/datetime zsh/system 2>/dev/null
zmodload -F zsh/stat b:zstat 2>/dev/null

[[ $LOTUS_PLUGIN_DATA == /?* ]] || { print -u2 -r -- "switch läuft als Lotus-Plugin: lotus switch"; exit 1 }
if [[ ! -r $LOTUS_ROOT/lib/ui.zsh || ! -r $LOTUS_ROOT/lib/bg/progress.zsh ]]; then
  print -r -- "Dieses Plugin braucht Lotus 2.16 oder neuer."; exit 1
fi
source $LOTUS_ROOT/lib/core.zsh && source $LOTUS_ROOT/lib/ui.zsh && lotus_load 2>/dev/null
source $LOTUS_ROOT/lib/bg/progress.zsh            # der blühende Lotus
LOTUS_L[bg_done]=Fertig LOTUS_L[bg_ctrl_c]="ctrl-c stoppt"
LOTUS_LOG_COMP=switch
[[ -d $LOTUS_PWD ]] && cd -- $LOTUS_PWD           # getippte Pfade gelten dort, wo der Befehl kam

typeset -gi FAT_MAX=4294967295 TEIL=4294901760    # 0xFFFF0000: so teilt die Switch selbst
typeset -g PY=${commands[python3]:-/usr/bin/python3} HIER=$LOTUS_PLUGIN_DIR PLIST=
typeset -g KARTE= KNAME= KDEV= KDISK= KFS= KFSNAME= SW_ERR= SW_LAST=
typeset -gi KFREI=0 KGROSS=0 SW_STOP=0 KOPF=0
typeset -ga SPIELE=()
typeset -gA cfg=()
k=$'\e[1;'"$LOTUS_C[key]m" a=$'\e['"$LOTUS_C[accent]m" d=$'\e['"$LOTUS_C[dim]m" r=$'\e[1;38;5;203m' x=$'\e[0m'

# Einstellungen: KEY=value, Zeile für Zeile gelesen, nie ausgeführt
if [[ -r $LOTUS_PLUGIN_DATA/settings ]]; then
  for line in "${(@f)$(<$LOTUS_PLUGIN_DATA/settings)}"; do
    [[ $line == [A-Z][A-Z0-9_]#=* ]] && cfg[${line%%=*}]=${line#*=}
  done
fi
typeset -g ORDNER=${cfg[ORDNER]:-Spiele}
[[ $ORDNER == [^./][^/]# ]] || ORDNER=Spiele

gb() { if (( $1 >= 1e9 )); then printf '%.2f GB' $(( $1 / 1e9 )); else printf '%.0f MB' $(( $1 / 1e6 )); fi }
pl() { plutil -extract $1 raw -o - - <<< $PLIST 2>/dev/null }      # ein Wert aus diskutil info

kopf() { (( KOPF )) || ui_header Switch "$KNAME"; KOPF=1 }

# ── Die Karte ─────────────────────────────────────────────────

# Alles über die Karte an <Ort> (Ordner oder /dev/…) → KARTE KNAME KDEV KDISK KFS KFSNAME KFREI KGROSS
karte_info() {
  PLIST=$(diskutil info -plist "$1" 2>/dev/null) || return 1
  KDEV=$(pl DeviceIdentifier) KDISK=$(pl ParentWholeDisk) KFS=$(pl FilesystemType) KFSNAME=$(pl FilesystemName)
  KARTE=$(pl MountPoint) KNAME=$(pl VolumeName)
  [[ -n $KDEV && -n $KDISK ]] || return 1
  KFREI=0 KGROSS=0
  if [[ -n $KARTE ]]; then
    local -a df=(${=$(df -k "$KARTE" 2>/dev/null | awk 'NR==2 {print $2, $4}')})
    KGROSS=$(( ${df[1]:-0} * 1024 )) KFREI=$(( ${df[2]:-0} * 1024 ))
  fi
  return 0
}

# Die Karte der Switch: die mit atmosphere, Nintendo oder bootloader – oder die aus den Einstellungen
karte_finden() {
  local v
  local -a da=()
  if [[ -n $cfg[KARTE] ]]; then
    [[ -d /Volumes/$cfg[KARTE] ]] && da=(/Volumes/$cfg[KARTE])
  else
    for v in /Volumes/*(N/); do
      [[ -d $v/atmosphere || -d $v/Nintendo || -d $v/bootloader ]] && da+=($v)
    done
  fi
  if (( ! ${#da} )); then
    ui_error "Keine Switch-Karte gefunden" "${cfg[KARTE]:+Gesucht: $cfg[KARTE]}" \
      "Die Karte in den Mac stecken. Oder ohne sie herauszunehmen: die Switch mit gedrückter VOL− einschalten," \
      "in Hekate Tools → USB Tools → SD Card wählen und die Switch per USB-Kabel anschliessen."
    return 1
  fi
  if (( ${#da} > 1 )); then
    local -a namen=(${da:t})
    if ! ui_has_tty; then
      ui_error "Mehrere Switch-Karten" "${(j:, :)namen}" "Eine festlegen: KARTE=<Name> in ${LOTUS_PLUGIN_DATA/#$HOME/~}/settings"
      return 1
    fi
    ui_choose "Welche Karte?" $namen || return 1
    da=($da[REPLY])
  fi
  karte_info $da[1] || { ui_error "Die Karte lässt sich nicht lesen" "$da[1]"; return 1 }
}

# Heisst die Karte wie ein Ordner auf ihr (SWITCH wie switch), findet die Switch den Ordner nicht mehr
name_warnung() {
  [[ ${#KNAME} -le 8 && $KNAME != *[[:space:].]* && -e $KARTE/$KNAME ]] || return 0
  ui_warn "Die Karte heisst „$KNAME“ wie ein Ordner auf ihr – dann findet die Switch ihn nicht („No applications could be found“)."
  ui_dim "    Umbenennen, zum Beispiel: diskutil rename \"$KARTE\" \"SWITCH SD\""
}

uebersicht() {
  kopf
  ui_kv Karte "${KFSNAME:-$KFS} · $(gb $KFREI) frei von $(gb $KGROSS)"
  local s v
  local -a teile st liste=()
  local -i summe max=$(( ${COLUMNS:-80} - 26 ))
  (( max < 20 )) && max=20
  for s in $KARTE/$ORDNER/*(N); do
    [[ ${s:t} == ._* ]] && continue
    if [[ -d $s ]]; then
      teile=($s/<->(N.))
      (( ${#teile} )) || continue
      summe=0
      for v in $teile; do zstat -A st +size -- $v 2>/dev/null && (( summe += st[1] )); done
      liste+=("${s:t}|$(gb $summe) · geteilt in ${#teile} Teile")
    elif [[ -f $s ]]; then
      zstat -A st +size -- $s 2>/dev/null || continue
      liste+=("${s:t}|$(gb $st[1])")
    fi
  done
  if (( ${#liste} )); then
    ui_kv Spiele "${#liste} im Ordner $ORDNER"
    for s in $liste; do
      v=${s%%|*}; (( ${#v} > max )) && v="${v[1,max-1]}…"
      print -r -- "                $v  ${d}${s#*|}${x}"
    done
  else
    ui_kv Spiele "noch keine im Ordner $ORDNER"
  fi
  local -a sich=($KARTE/JKSV/*/*(N/))
  (( ${#sich} )) && ui_kv Sicherungen "${#sich} von JKSV"
  name_warnung
}

# Ablagefeld: Spiele hineinziehen → reply (Pfade)
fragen() {
  local -i W=${COLUMNS:-80}
  (( W > 20 )) || W=80
  print
  if (( W >= 44 )); then ui_drop_zone $(( W - 8 > 60 ? 60 : W - 8 )) "Spiele hierher ziehen" "NSP · über 4 GB wird geteilt · Ordner gehen auch"
  else ui_text "Spiele in dieses Fenster ziehen"; fi
  ui_dim "  Ziehen, dann ⏎ · oder einen Pfad tippen · nur ⏎ beendet"
  ui_blank
  print -rn -- "    ${a}›${x} "
  local line
  read -r line < /dev/tty || return 1
  [[ -z ${line//[[:space:]]/} || $line == $'\e'* ]] && return 1
  reply=(${(Q)${(z)line}})        # wie die Shell trennen, ohne etwas auszuführen
  (( ${#reply} ))
}

# Pfade → SPIELE. Ein Ordner gibt seine Switch-Spiele her (eine Ebene tief).
sammeln() {
  local p
  SPIELE=()
  for p in "$@"; do
    ui_clean_path "$p"; p=$REPLY
    if [[ -d $p ]]; then
      local -a drin=($p/*.(#i)(nsp|nsz|xci|xcz)(N.))
      (( ${#drin} )) || ui_warn "Keine Spiele in ${p:t}"
      SPIELE+=($drin)
    elif [[ -f $p ]]; then
      SPIELE+=($p)
    else
      ui_warn "Nicht gefunden: ${p:t}"
    fi
  done
}

# ── Kopieren und vergleichen ──────────────────────────────────

# kopie.py auf einem Spiel, mit Fortschritt im Lotus. Status wie kopie.py, SW_ERR: was schiefging
helfer() {   # <modus> <quelle> <ziel> <teil> <bytes davor> <bytes gesamt>
  local line fd
  local -i more rc=1 pid=0 davor=$5 gesamt=$6
  SW_ERR= SW_LAST= _BG_BUF=
  # $! sieht eine Prozess-Ersetzung nicht: die Nummer des Helfers kommt als erste Zeile
  exec {fd}< <($PY -I $HIER/kopie.py $1 $2 $3 $4 </dev/null 2>&1 & print -r -- "SW-PID $!"; wait $!; print -r -- "SW-EXIT $?")
  while :; do
    bg_read_lines $fd 0.08; more=$?
    for line in $reply; do
      case $line in
        SW-PID\ <->)  pid=${line#* } ;;
        SW-EXIT\ <->) rc=${line#* } ;;
        fort\ <->)    bg_ui_progress $(( davor + ${line#* } )) $gesamt ;;
        teil\ *)      bg_ui_note "Teil ${${=line}[2]} fertig" ;;
        fehler\ *)    SW_ERR=${line#fehler } ;;
        ?*)           SW_LAST=$line ;;
      esac
    done
    bg_ui_frame
    (( more == 0 && ! SW_STOP )) || break
  done
  (( SW_STOP && pid )) && kill -TERM $pid 2>/dev/null
  exec {fd}<&-
  (( SW_STOP )) && { SW_ERR=gestoppt; return 1 }
  (( rc == 0 )) || SW_ERR=${SW_ERR:-${SW_LAST:-unbekannter Fehler}}
  return rc
}

# Eine halbe Kopie wieder weg – nur was dieses Plugin eben im Spiele-Ordner angelegt hat
aufraeumen() { [[ -n $KARTE && $1 == $KARTE/$ORDNER/?* ]] && rm -rf -- $1 }

# Die Karte ab- und wieder anmelden, die Bilder (Fortschritt) laufen weiter. → KARTE (vielleicht ein neuer Ort)
neu_einlesen() {
  ( diskutil unmount /dev/$KDEV && diskutil mount /dev/$KDEV ) >/dev/null 2>&1 &
  local -i pid=$! rc
  while kill -0 $pid 2>/dev/null; do bg_ui_frame; bg_ui_tick 8; done
  wait $pid; rc=$?
  karte_info /dev/$KDEV
  [[ -n $KARTE ]] || return 1
  return rc
}

spiele_kopieren() {
  kopf
  sammeln "$@"
  (( ${#SPIELE} )) || { ui_error "Kein Spiel zum Kopieren" "" "NSP-Dateien hierher ziehen, oder: lotus switch <Spiel>"; return 1 }
  local f name
  local -a q=() z=() t=() g=() st=() zustand=()
  local -i summe=0 i n
  for f in $SPIELE; do
    name=${${f:t}//[\\:*?\"<>|]/_}                # Zeichen, die FAT32 nicht kennt
    if [[ -e $KARTE/$ORDNER/$name ]]; then ui_info "Schon auf der Karte: $name"; continue; fi
    (( ${q[(Ie)$f]} )) && continue
    (( ${z[(Ie)$KARTE/$ORDNER/$name]} )) && { ui_warn "Zweimal derselbe Name, nur das erste kommt mit: $name"; continue }
    zstat -A st +size -- $f 2>/dev/null || { ui_warn "Nicht lesbar: $name"; continue }
    [[ ${(L)f:e} == nsp ]] || ui_warn "$name: Goldleaf installiert nur NSP-Dateien."
    q+=($f) z+=($KARTE/$ORDNER/$name) g+=($st[1]) zustand+=(neu)
    if (( st[1] > FAT_MAX )) && [[ $KFS == msdos ]]; then t+=($TEIL); else t+=(0); fi
    (( summe += st[1] ))
  done
  n=${#q}
  (( n )) || return 0
  if (( summe + n * 1048576 > KFREI )); then
    ui_error "Zu wenig Platz auf der Karte" "Die Spiele brauchen $(gb $summe), frei sind $(gb $KFREI)."
    return 1
  fi
  mkdir -p -- $KARTE/$ORDNER 2>/dev/null || { ui_error "Kann nicht auf die Karte schreiben" "$KARTE"; return 1 }

  SW_STOP=0 BG_CANCEL=0
  TRAPINT() { SW_STOP=1; return 0 }               # ctrl-c: sauber aufhören, die halbe Kopie geht wieder
  _bg_cancel() { SW_STOP=1; BG_CANCEL=0 }         # das fragt Lotus' Fortschrittsanzeige
  bg_ui_begin Switch "kopie|Auf die Karte kopieren|Kopieren" "neu|Karte neu einlesen|Einlesen" "pruef|Mit dem Original vergleichen|Vergleichen"
  bg_ui_info karte "$KNAME"
  bg_ui_info menge "$n Spiel${${n:#1}:+e} · $(gb $summe)"
  local -i fertig=0 kopiert=0
  bg_ui_stage kopie
  for (( i = 1; i <= n; i++ )); do
    (( SW_STOP )) && break
    bg_ui_sub "$i / $n · ${z[i]:t}"
    bg_ui_note ""
    helfer kopieren $q[i] $z[i] $t[i] $fertig $summe
    case $? in
      0) zustand[i]=kopiert; (( kopiert += g[i] )); xattr -cr -- $z[i] 2>/dev/null ;;
      3) zustand[i]="fehler|gab es auf der Karte schon – nichts geändert" ;;      # nie etwas Fremdes wegräumen
      *) if (( SW_STOP )); then zustand[i]="stopp|beim Kopieren gestoppt – nichts davon blieb auf der Karte"
         else zustand[i]="fehler|beim Kopieren: $SW_ERR – nichts davon blieb auf der Karte"; fi
         aufraeumen $z[i] ;;
    esac
    (( fertig += g[i] ))
  done
  find $KARTE/$ORDNER -name '._*' -delete 2>/dev/null
  sync
  local einlesen=ok
  if (( ! SW_STOP && kopiert )); then
    bg_ui_stage neu
    bg_ui_sub ""
    bg_ui_note "damit der Vergleich wirklich von der Karte liest"
    neu_einlesen || einlesen=nein
    for (( i = 1; i <= n; i++ )); do z[i]=$KARTE/$ORDNER/${z[i]:t}; done
    if [[ -z $KARTE ]]; then
      for (( i = 1; i <= n; i++ )); do [[ $zustand[i] == kopiert ]] && zustand[i]="fehler|kopiert, aber nicht verglichen: die Karte kam nach dem Einlesen nicht wieder"; done
    else
      bg_ui_stage pruef
      fertig=0
      for (( i = 1; i <= n; i++ )); do
        [[ $zustand[i] == kopiert ]] || continue
        (( SW_STOP )) && break
        bg_ui_sub "$i / $n · ${z[i]:t}"
        bg_ui_note ""
        if helfer pruefen $q[i] $z[i] $t[i] $fertig $kopiert; then
          zustand[i]=gut
          lotus_log INFO switch "Auf der Karte: ${z[i]:t} (${g[i]} Bytes${${t[i]:#0}:+, geteilt})"
        else
          (( SW_STOP )) && break
          zustand[i]="fehler|beim Vergleich: $SW_ERR – die Kopie ist wieder weg"; aufraeumen $z[i]
        fi
        (( fertig += g[i] ))
      done
    fi
  fi
  local -i gut=${#${(M)zustand:#gut}} geteilt=0
  (( SW_STOP || gut < n )) || bg_ui_complete
  bg_ui_end
  unfunction TRAPINT 2>/dev/null

  # Was geschah
  for (( i = 1; i <= n; i++ )); do
    case $zustand[i] in
      gut)
        ui_success ${z[i]:t}
        if (( t[i] )); then
          (( geteilt++ ))
          ui_dim "    $(gb $g[i]) · geteilt in $(( (g[i] + t[i] - 1) / t[i] )) Teile · gleich wie das Original"
        else
          ui_dim "    $(gb $g[i]) · gleich wie das Original"
        fi ;;
      fehler\|*)
        print -r -- "  ${r}✗${x} ${z[i]:t}"
        ui_dim "    ${zustand[i]#fehler|}" ;;
      stopp\|*)
        print -r -- "  ${d}–${x} ${z[i]:t}"
        ui_dim "    ${zustand[i]#stopp|}" ;;
      kopiert)
        print -r -- "  ${d}–${x} ${z[i]:t}"
        ui_dim "    kopiert, aber nicht verglichen (gestoppt)"
        (( t[i] )) && ui_dim "    ein geteiltes Spiel: das Archiv-Bit setzt dann lotus switch archivbit" ;;
      *)
        print -r -- "  ${d}–${x} ${z[i]:t}"
        ui_dim "    nicht kopiert (gestoppt)" ;;
    esac
  done
  [[ $einlesen == ok ]] || ui_dim "  Die Karte liess sich nicht neu einlesen – verglichen wurde trotzdem."
  if (( SW_STOP )); then print; ui_info "Gestoppt. Die Karte steckt noch – im Finder auswerfen oder noch einmal: lotus switch"; return 1; fi
  (( gut )) || return 1

  # Geteilte Spiele brauchen das Archiv-Bit, dann die Karte raus
  local -i hekate=0
  if (( geteilt )); then
    print
    ui_info "Geteilte Spiele brauchen noch das Archiv-Bit – sonst zeigt Goldleaf zwei Stücke."
    if ui_confirm "Gleich hier setzen? Der Mac fragt dafür nach deinem Passwort." y; then
      archivbit_setzen || hekate=1
    else
      hekate=1
    fi
  fi
  print
  auswerfen
  weiter $hekate
  (( gut == n ))
}

# ── Archiv-Bit, Auswerfen ─────────────────────────────────────

# Das Archiv-Bit an den geteilten Spielen setzen (archivbit.py). Die Karte wird dafür abgemeldet und bleibt es, danach
# kommt das Auswerfen. Status 0: alle geteilten Spiele haben es.
archivbit_setzen() {
  [[ $KFS == msdos ]] || { ui_info "Die Karte ist nicht FAT32 – sie braucht kein Archiv-Bit."; return 0 }
  # nur eine Karte, die man auswerfen kann – nie die Platte des Macs
  local system=$(diskutil info -plist / 2>/dev/null | plutil -extract ParentWholeDisk raw -o - - 2>/dev/null)
  if [[ $KDISK == $system || ( $(pl RemovableMediaOrExternalDevice) != true && $(pl Ejectable) != true ) ]]; then
    ui_error "Das sieht nicht nach einer SD-Karte aus" "/dev/$KDEV" "Dann setzt Hekate das Archiv-Bit: Tools → Arch bit • RCM Touch • Pkg1/2 → Fix Archive Bit"
    return 1
  fi
  [[ -n $KARTE && -d $KARTE/$ORDNER ]] && find $KARTE/$ORDNER -name '._*' -delete 2>/dev/null
  sync
  if ! diskutil unmount /dev/$KDEV >/dev/null 2>&1; then
    ui_error "Die Karte lässt sich nicht abmelden" "Ein Programm hat noch eine Datei auf ihr offen." "Das Programm schliessen, dann noch einmal: lotus switch archivbit"
    return 1
  fi
  local raw=/dev/r$KDEV out line
  local -a vor=() w=() gesetzt=() schon=() probleme=() offen=()
  [[ -r $raw && -w $raw ]] || vor=(sudo -p "  Mac-Passwort (erscheint beim Tippen nicht): ")
  out=$($vor $PY -I $HIER/archivbit.py $raw $ORDNER --schreiben)
  local -i rc=$?
  for line in "${(@f)out}"; do
    w=("${(@ps:\t:)line}")
    case $w[1] in
      spiel)         [[ $w[3] == gesetzt ]] && schon+=($w[2]) ;;
      gesetzt)       gesetzt+=($w[2]) ;;
      uebersprungen) probleme+=("$w[2]: $w[3]") ;;
      fehler)        probleme+=("$w[2]") ;;
    esac
  done
  for line in $gesetzt; do ui_success "Archiv-Bit gesetzt: $line"; done
  (( ${#schon} )) && ui_dim "  Hatten es schon: ${(j:, :)schon}"
  for line in $probleme; do ui_warn $line; done
  if (( rc )) && (( ! ${#gesetzt} )); then
    ui_warn "Das Archiv-Bit ist nicht gesetzt."
    return 1
  fi
  # zur Kontrolle noch einmal lesen, ohne zu schreiben
  out=$($vor $PY -I $HIER/archivbit.py $raw $ORDNER)
  for line in "${(@f)out}"; do
    w=("${(@ps:\t:)line}")
    [[ $w[1] == spiel && $w[3] == offen ]] && offen+=($w[2])
  done
  (( ${#offen} )) && { ui_warn "Noch ohne Archiv-Bit: ${(j:, :)offen}"; return 1 }
  (( ${#gesetzt} + ${#schon} )) || ui_info "Auf der Karte ist kein geteiltes Spiel."
  return 0
}

auswerfen() {
  [[ -n $KARTE && -d $KARTE/$ORDNER ]] && find $KARTE/$ORDNER -name '._*' -delete 2>/dev/null
  sync
  if diskutil eject /dev/$KDISK >/dev/null 2>&1; then
    ui_success "Karte ausgeworfen – sie kann in die Switch."
    ui_dim "    Über Hekate per USB verbunden? Dann dort auf Close tippen."
  else
    ui_warn "Die Karte liess sich nicht auswerfen – bitte im Finder auswerfen, bevor du sie herausziehst."
  fi
}

weiter() {   # <1: Hekate braucht es noch>
  print
  if (( $1 )); then
    print -r -- "    ${d}Auf der Switch${x}  zuerst Hekate: Tools → Arch bit • RCM Touch • Pkg1/2 → Fix Archive Bit"
    print -r -- "                    dann Goldleaf: Explore content → SD card → $ORDNER → Spiel → Install"
  else
    print -r -- "    ${d}Auf der Switch${x}  Goldleaf: Explore content → SD card → $ORDNER → Spiel → Install"
  fi
  print
}

hilfe() {
  ui_header Switch "Spiele auf die SD-Karte der Switch"
  print -r -- "  lotus switch                 die Karte auf einen Blick, dann Spiele hineinziehen
  lotus switch <Spiel> …       Spiele auf die Karte: kopieren, über 4 GB teilen, vergleichen, auswerfen
  lotus switch archivbit       das Archiv-Bit an geteilten Spielen setzen (statt Hekate)
  lotus switch hilfe           diese Hilfe"
  print
  ui_dim "  In einer Lotus-Shell geht auch /switch. Ein Ordner gibt seine Spiele her. Die Spiele kommen in den Ordner $ORDNER."
  print
}

# ── Los ───────────────────────────────────────────────────────

trap '[[ -t 1 ]] && print -n "\e[?25h"' EXIT
case ${(L)1} in
  hilfe|help|-h|--help)
    hilfe ;;
  archivbit|archiv-bit|archive-bit)
    karte_finden || exit 1
    kopf
    archivbit_setzen; rc=$?
    print
    auswerfen
    weiter $(( rc ? 1 : 0 ))
    exit $rc ;;
  '')
    karte_finden || exit 1
    uebersicht
    ui_has_tty && [[ -t 1 ]] || { print; ui_dim "  Spiele kopieren: lotus switch <Spiel> · alles: lotus switch hilfe"; print; exit 0 }
    fragen || { print; exit 0 }
    spiele_kopieren "${reply[@]}" ;;
  *)
    karte_finden || exit 1
    spiele_kopieren "$@" ;;
esac
