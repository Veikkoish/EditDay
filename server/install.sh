#!/usr/bin/env bash
# Puts the EditDay inbox server on this Linux machine (Debian, Ubuntu or another one with systemd and Python 3.9). Run it again to update.
#
#   sudo ./install.sh                                  install or update
#   sudo ./install.sh --backup /mnt/disk               also a daily backup to /mnt/disk/editday-inbox
#   sudo ./install.sh --restore /mnt/disk/editday-inbox   on a new machine: start from a backup (--snapshot <name>: not the last one)
#   sudo ./install.sh --uninstall                      takes the program away; the media stays
#
# It downloads nothing, opens no port, and changes nothing in Tailscale or the firewall. It says what is left to do.
set -euo pipefail

NAME=editday-inbox
CODE=/opt/$NAME
DATA=/var/lib/$NAME
UNITS=/etc/systemd/system
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fail() { echo "error: $*" >&2; exit 1; }
say() { echo "- $*"; }

backup="" restore="" snapshot="" uninstall=""
while [ $# -gt 0 ]; do
  case "$1" in
    --backup) backup="${2:-}"; [ -n "$backup" ] || fail "--backup needs a folder"; shift 2 ;;
    --restore) restore="${2:-}"; [ -n "$restore" ] || fail "--restore needs a folder"; shift 2 ;;
    --snapshot) snapshot="${2:-}"; [ -n "$snapshot" ] || fail "--snapshot needs a name"; shift 2 ;;
    --uninstall) uninstall=yes; shift ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
done

[ "$(id -u)" = 0 ] || fail "run it with sudo"
[ -d /run/systemd/system ] || fail "this machine does not run systemd"

if [ -n "$uninstall" ]; then
  systemctl disable --now $NAME.service $NAME-backup.timer 2>/dev/null || true
  rm -f "$UNITS/$NAME.service" "$UNITS/$NAME-backup.service" "$UNITS/$NAME-backup.timer" "/usr/local/bin/$NAME"
  rm -rf "${CODE:?}" "${CODE:?}.new" "${CODE:?}.old" "${CODE:?}.units"
  systemctl daemon-reload
  say "the program is gone; the media is still in $DATA, and backups are where they were"
  exit 0
fi

command -v python3 >/dev/null || fail "Python is missing: apt install python3"
[ -x /usr/bin/python3 ] || fail "/usr/bin/python3 is missing"
/usr/bin/python3 -c 'import sys, sqlite3; sys.exit(sys.version_info < (3, 9))' || fail "Python 3.9 or newer with sqlite3 is needed"
[ -f "$HERE/editday_inbox/__main__.py" ] || fail "run it from the server folder of EditDay"
# The folder goes into a systemd file, so only plain names.
if [ -n "$backup" ]; then
  [[ "$backup" =~ ^/[A-Za-z0-9._/-]+$ && "$backup" != *..* ]] || fail "the backup folder must be a whole path of letters, digits, dots and dashes"
  [ -d "$backup" ] || fail "$backup is not there; is the backup disk connected?"
  mountpoint -q "$backup" || [ "$(stat -c %d "$backup")" != "$(stat -c %d /var/lib)" ] ||
    fail "$backup is on the same disk as the media; a backup belongs on another one"
  # What follows is done by root. If somebody else could change these folders, a link put there would hand them any folder of this machine.
  [ "$(realpath -e "$backup")" = "${backup%/}" ] || fail "the backup folder must be given without links: $(realpath -e "$backup")"
  folder="${backup%/}"
  while [ -n "$folder" ]; do
    [ "$(stat -c %u "$folder")" = 0 ] && [ $((0$(stat -c %a "$folder") & 022)) = 0 ] ||
      fail "$folder must belong to root and be writable by nobody else: sudo chown root:root $folder && sudo chmod go-w $folder"
    folder="${folder%/*}"
  done
  backup="${backup%/}"
  [ ! -L "$backup/$NAME" ] && { [ ! -e "$backup/$NAME" ] || [ -d "$backup/$NAME" ]; } || fail "$backup/$NAME is not a folder; look at what it is"
fi
if [ -n "$restore" ]; then
  [ -z "$(ls -A "$DATA" 2>/dev/null | grep -vx 'lost+found')" ] || fail "$DATA has a server in it already; nothing was restored (move the whole folder away first)"
  restore="$(realpath -e "$restore")" || fail "the backup folder is not there"
fi

if ! id -u $NAME >/dev/null 2>&1; then
  useradd --system --user-group --home-dir "$DATA" --no-create-home --shell /usr/sbin/nologin $NAME
  say "made the user $NAME, which nobody can log in as"
fi

# Root owns the code, so the server cannot change itself. The old version stays until the new one is whole.
# An update that was cut off by a power cut: the old version is still the one to have.
[ -d "$CODE" ] || [ ! -d "$CODE.old" ] || mv "$CODE.old" "$CODE"
rm -rf "${CODE:?}.new"
install -d -m 0755 "$CODE.new" "$CODE.new/editday_inbox"
install -m 0644 "$HERE"/editday_inbox/*.py "$CODE.new/editday_inbox/"
install -m 0644 "$HERE/README.md" "$CODE.new/"
(cd "$CODE.new" && /usr/bin/python3 -B -m editday_inbox --help >/dev/null) || fail "the new version does not start; nothing was changed"

if [ -n "$backup" ]; then
  # Before anything is stopped: some disks (exFAT, NTFS) cannot give a folder to a user.
  [ -d "$backup/$NAME" ] || mkdir -m 0700 "$backup/$NAME"
  { chown -R -h $NAME:$NAME "$backup/$NAME" && chmod 0700 "$backup/$NAME"; } 2>/dev/null ||
    fail "this disk cannot keep who a file belongs to; format it as ext4"
fi

# An update renews the backup's unit too, for the disk that was given then.
if [ -z "$backup" ] && [ -f "$UNITS/$NAME-backup.service" ]; then
  kept="$(sed -n 's|^RequiresMountsFor=\(/[A-Za-z0-9._/-]*\)$|\1|p' "$UNITS/$NAME-backup.service")"
fi

ours="$NAME.service $NAME-backup.service $NAME-backup.timer"
if [ -d "$CODE" ]; then
  # Kept before anything is stopped; without room for this, nothing is changed.
  rm -rf "${CODE:?}.units"
  mkdir "$CODE.units"
  for unit in $ours; do [ ! -f "$UNITS/$unit" ] || cp "$UNITS/$unit" "$CODE.units/"; done
fi

answers() {
  for _ in $(seq 1 50); do
    if /usr/bin/python3 -c 'import socket; socket.create_connection(("127.0.0.1", 8790), 1)' 2>/dev/null &&
      systemctl is-active --quiet $NAME.service; then return 0; fi
    sleep 0.1
  done
  return 1
}

running="" finished=""
# Until the new server answers, the old one is kept whole and comes back if anything goes wrong. No step in here may keep the next from its turn.
again() {
  local status=$? unit
  [ -z "$finished" ] || return 0
  set +e
  systemctl stop $NAME.service 2>/dev/null
  if [ -d "$CODE.old" ]; then
    rm -rf "${CODE:?}"
    mv "$CODE.old" "$CODE"
    for unit in $ours; do
      if [ -s "$CODE.units/$unit" ]; then cp "$CODE.units/$unit" "$UNITS/$unit"; else rm -f "${UNITS:?}/${unit:?}"; fi
    done
  fi
  systemctl daemon-reload
  systemctl reset-failed $NAME.service 2>/dev/null
  if [ -n "$running" ]; then
    if [ -n "$restore" ] && [ -z "$(ls -A "$DATA" 2>/dev/null | grep -vx 'lost+found')" ]; then
      echo "The server is stopped, so that $DATA stays empty for the next try." >&2
    elif systemctl start $NAME.service && sleep 1 && answers; then
      echo "The version that was there before runs again." >&2
    else
      echo "The version that was there before does not run either: journalctl -u $NAME" >&2
    fi
  elif [ ! -d "$CODE.units" ]; then
    systemctl disable --now $NAME.service 2>/dev/null  # a first install that failed does not go on trying
  fi
  rm -rf "${CODE:?}.units"
  exit "$status"
}
trap again EXIT
if systemctl is-active --quiet $NAME.service; then running=yes; systemctl stop $NAME.service; fi
if [ -n "$restore" ]; then
  # As root, because the files in the backup belong to the user of the old machine. Only read there, and written to an empty folder of root's.
  install -d -m 0700 -o root -g root "$DATA"
  (cd "$CODE.new" && /usr/bin/python3 -B -m editday_inbox --data "$DATA" restore "$restore" ${snapshot:+--snapshot "$snapshot"})
  chown -R -h $NAME:$NAME "$DATA"
fi
if [ -d "$CODE" ]; then
  rm -rf "${CODE:?}.old"
  mv "$CODE" "$CODE.old"
fi
mv "$CODE.new" "$CODE"
install -d -m 0700 -o $NAME -g $NAME "$DATA"

cat >/usr/local/bin/$NAME <<WRAPPER
#!/bin/sh
# The owner's commands, as the user of the server: files made by root would lock the server out.
if [ "\$(id -u)" != 0 ]; then exec sudo "\$0" "\$@"; fi
cd $CODE && exec runuser -u $NAME -- /usr/bin/python3 -B -m editday_inbox --data $DATA "\$@"
WRAPPER
chmod 0755 /usr/local/bin/$NAME

install -m 0644 "$HERE/systemd/$NAME.service" "$UNITS/"
[ -z "$backup" ] || kept="$backup/$NAME"
if [ -n "${kept:-}" ]; then
  sed "s|BACKUP|$kept|g" "$HERE/systemd/$NAME-backup.service" >"$UNITS/$NAME-backup.service"
  chmod 0644 "$UNITS/$NAME-backup.service"
  install -m 0644 "$HERE/systemd/$NAME-backup.timer" "$UNITS/"
fi
systemctl daemon-reload
systemctl enable --quiet $NAME.service
systemctl restart $NAME.service

answers || fail "the server did not start: journalctl -u $NAME"
finished=yes
rm -rf "${CODE:?}.old" "${CODE:?}.units"
if [ -n "$backup" ]; then systemctl enable --quiet --now $NAME-backup.timer; say "a backup is made every day to $backup/$NAME"; fi
say "the server runs, on this machine only"
echo
echo "How it looks ($NAME doctor):"
$NAME doctor || true
echo
echo "Then: $NAME pair phone, and $NAME pair mac"
