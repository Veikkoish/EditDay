#!/bin/bash
# usage: machine.sh <container>; runs inside it. Prints one line per check.
set -u
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fi; }
has() { if grep -q -- "$3" <<<"$2"; then echo "ok   $1"; else echo "FAIL $1: [$2] lacks [$3]"; fi; }
cd /src
. /etc/os-release; echo "== $PRETTY_NAME python $(python3 -V)"
has "refuses without root" "$(runuser -u tester -- ./install.sh 2>&1)" "run it with sudo"
has "refuses a backup on the same disk" "$(./install.sh --backup /mnt 2>&1)" "same disk"
has "refuses a strange backup path" "$(./install.sh --backup '/mnt/a b' 2>&1)" "whole path"
mkdir -p /backup && mount -t tmpfs -o mode=755 tmpfs /backup
mkdir -p /victim && chmod 755 /victim && ln -s /victim /backup/editday-inbox
has "refuses a planted link" "$(./install.sh --backup /backup 2>&1)" "is not a folder"
rm /backup/editday-inbox; chown tester /backup
has "refuses a disk that belongs to somebody" "$(./install.sh --backup /backup 2>&1)" "must belong to root"
chown root /backup; chmod 777 /backup; has "refuses a disk open to all" "$(./install.sh --backup /backup 2>&1)" "must belong to root"; chmod 755 /backup
ln -s /backup /linked; has "refuses a path with a link" "$(./install.sh --backup /linked 2>&1)" "without links"; rm /linked
ok "and touched nothing" "$(stat -c %U:%a /victim)" root:755
out=$(./install.sh --backup /backup 2>&1); has "installs" "$out" "the server runs, on this machine only"; echo "$out" | sed 's/^/     | /'
ok "active" "$(systemctl is-active editday-inbox)" active
ok "listens only here" "$(ss -Hltn 'sport = :8790' | awk '{print $4}' | tr '\n' ' ')" "127.0.0.1:8790 "
ok "code is root's" "$(stat -c %U:%a /opt/editday-inbox/editday_inbox/web.py)" root:644
ok "data is closed" "$(stat -c %U:%a /var/lib/editday-inbox)" editday-inbox:700
has "tester cannot look in" "$(runuser -u tester -- ls /var/lib/editday-inbox 2>&1)" "Permission denied"
editday-inbox address https://box.example >/dev/null
cat > /root/flow.py <<'P'
import http.client,json,hashlib,os,sys,uuid,subprocess,time
def ask(m,p,b=None,t=None,h={}):
    c=http.client.HTTPConnection("127.0.0.1",8790,timeout=30); H=dict(h)
    if t: H["Authorization"]="Bearer "+t
    c.request(m,p,b if isinstance(b,bytes) else json.dumps(b or {}).encode() if m!="GET" else None,H); r=c.getresponse(); d=r.read()
    return r.status,d
def pair(role):
    code=subprocess.run(["editday-inbox","pair",role],capture_output=True,text=True).stdout[:11]
    return json.loads(ask("POST","/v1/pair",{"code":code,"name":role})[1])["token"]
sha=lambda d:hashlib.sha256(d).hexdigest()
step=sys.argv[1]
if step=="send":
    phone,mac=pair("phone"),pair("mac")
    data=os.urandom(20<<20); key=str(uuid.uuid4()); w=str(uuid.uuid4())
    ask("PUT",f"/v1/wanted/{w}",{"title":"Mug"},phone)
    a=json.loads(ask("PUT",f"/v1/items/{key}",{"name":"a.mov","kind":"video","size":len(data),"sha256":sha(data),"wanted":w},phone)[1])
    for n in a["missing"]:
        q=data[n<<23:(n+1)<<23]; assert ask("PUT",f"/v1/items/{key}/parts/{n}",q,phone,{"X-Part-SHA256":sha(q)})[0]==200
    for _ in range(100):
        if json.loads(ask("GET","/v1/items",t=mac)[1])["items"]: break
        time.sleep(.1)
    json.dump({"mac":mac,"phone":phone,"key":key,"sha":sha(data)},open("/root/state","w")); print("sent")
else:
    s=json.load(open("/root/state")); st,_=ask("GET","/v1/projects",t=s["phone"]); print("old phone",st)
    t=s["mac"] if step=="fetch" else pair("mac")
    st,d=ask("GET",f"/v1/items/{s['key']}/file",t=t); print("file",st,sha(d)==s["sha"])
P
ok "sends in the hardened unit" "$(python3 /root/flow.py send)" sent
ok "fetches" "$(python3 /root/flow.py fetch | tr '\n' ' ')" "old phone 200 file 200 True "
systemctl start editday-inbox-backup.service; ok "backup unit" "$(systemctl show -p Result --value editday-inbox-backup.service)" success
ok "timer waits" "$(systemctl is-active editday-inbox-backup.timer)" active
has "backup is whole" "$(editday-inbox check-backup /backup/editday-inbox 2>&1)" "is whole, 1 files"
has "doctor" "$(editday-inbox doctor)" "last backup 0 days ago"
systemctl kill -s KILL editday-inbox; sleep 3; ok "comes back after a crash" "$(systemctl is-active editday-inbox)" active
out=$(./install.sh 2>&1); has "updates" "$out" "the server runs"; ok "still paired" "$(python3 /root/flow.py fetch | tr '\n' ' ')" "old phone 200 file 200 True "
ok "no wrong owners" "$(find /var/lib/editday-inbox ! -user editday-inbox | wc -l)" 0
systemctl restart editday-inbox-backup.timer
has "restore refuses a used machine" "$(./install.sh --restore /backup/editday-inbox 2>&1)" "nothing was restored"; ok "and still runs" "$(systemctl is-active editday-inbox)" active
cp -a /src/. /broken; rm /broken/systemd/editday-inbox.service
out=$(/broken/install.sh 2>&1); has "a failed update says so" "$out" "runs again"; ok "and leaves the server running" "$(systemctl is-active editday-inbox)" active
systemctl disable --now editday-inbox-backup.timer 2>/dev/null; cp /etc/systemd/system/editday-inbox-backup.* /root/; rm /etc/systemd/system/editday-inbox-backup.*; systemctl daemon-reload
cp /src/systemd/* /broken/systemd/; sed -i 's/^def serve(.*/&\n    sys.exit("broken")/' /broken/editday_inbox/__main__.py
out=$(/broken/install.sh 2>&1); has "a new version that does not serve is said" "$out" "did not start"; has "and the old one comes back" "$out" "before runs again"
sleep 1; ok "it serves" "$(python3 /root/flow.py fetch | tr '\n' ' ')" "old phone 200 file 200 True "
has "with its own code" "$(grep -c broken /opt/editday-inbox/editday_inbox/__main__.py; ls /opt)" "^0"
out=$(/broken/install.sh --backup /backup 2>&1); ok "a failed update with a first backup leaves no timer" "$(grep -c 'every day' <<<"$out"; systemctl is-active editday-inbox-backup.timer; ls /etc/systemd/system | grep -c backup)" "$(printf '0\ninactive\n0')"
cp /root/editday-inbox-backup.* /etc/systemd/system/; systemctl daemon-reload; systemctl enable --now --quiet editday-inbox-backup.timer
mv /var/lib/editday-inbox /var/lib/away; out=$(./install.sh --restore /backup/editday-inbox --snapshot inbox-19990101-000000.sqlite3 2>&1)
has "a failed restore says the server is stopped" "$out" "stays empty"; ok "and the folder stays empty" "$(ls -A /var/lib/editday-inbox | wc -l)" 0
rmdir /var/lib/editday-inbox; mv /var/lib/away /var/lib/editday-inbox; systemctl start editday-inbox; sleep 1
sed -i 's/sys.exit("broken")/store.db.execute("PRAGMA user_version=99"); sys.exit("broken")/' /broken/editday_inbox/__main__.py
version() { runuser -u editday-inbox -- python3 -c "import sqlite3; db=sqlite3.connect('/var/lib/editday-inbox/inbox.sqlite3'); db.execute('PRAGMA user_version=2'); db.close()"; }
has "says so when the old one does not run either" "$(/broken/install.sh 2>&1)" "does not run either"
systemctl stop editday-inbox; version
/broken/install.sh >/dev/null 2>&1; ok "a stopped server gets its code back too" "$(grep -c broken /opt/editday-inbox/editday_inbox/__main__.py)" 0; version
mv /opt/editday-inbox /opt/editday-inbox.old; echo 'import nothing_like_this' > /broken/editday_inbox/web.py
has "after a power cut" "$(/broken/install.sh 2>&1)" "nothing was changed"; ok "the only code is still there" "$(ls /opt/editday-inbox/editday_inbox/web.py)" /opt/editday-inbox/editday_inbox/web.py
systemctl start editday-inbox; mkdir /small; mount -t tmpfs -o size=2m tmpfs /small; cp -a /opt/editday-inbox /small/; mount --bind /small /opt; dd if=/dev/zero of=/opt/fill bs=1k 2>/dev/null
./install.sh >/dev/null 2>&1; ok "no room for the program: the unit is whole and the server runs" "$(test -s /etc/systemd/system/editday-inbox.service && systemctl is-active editday-inbox)" active; umount /opt; umount /small
sed -i '/ProtectClock/d' /etc/systemd/system/editday-inbox-backup.service; ./install.sh >/dev/null 2>&1
has "an update renews the backup too" "$(cat /etc/systemd/system/editday-inbox-backup.service)" "ProtectClock"
systemctl start editday-inbox-backup.service; ok "which still works" "$(systemctl show -p Result --value editday-inbox-backup.service)" success
ok "nothing old is left" "$(ls /opt)" editday-inbox
out=$(./install.sh --uninstall); has "uninstall keeps the media" "$out" "still in"; ok "media there" "$(find /var/lib/editday-inbox/blobs -type f | wc -l)" 1
ok "gone" "$(systemctl is-active editday-inbox; ls /opt | wc -l)" "$(printf 'inactive\n0')"
mv /var/lib/editday-inbox /var/lib/old; userdel editday-inbox; useradd --system filler
has "a wrong snapshot restores nothing" "$(./install.sh --restore /backup/editday-inbox --snapshot inbox-19990101-000000.sqlite3 2>&1)" "is not in"
ok "and leaves the folder empty" "$(ls -A /var/lib/editday-inbox | wc -l)" 0
mkdir -p /var/lib/editday-inbox/lost+found
out=$(./install.sh --restore /backup/editday-inbox 2>&1); has "restores on a new machine" "$out" "restored inbox-"
ok "old tokens are dead, the file is whole" "$(python3 /root/flow.py again | tr '\n' ' ')" "old phone 401 file 200 True "
has "exposure" "$(systemd-analyze security editday-inbox --no-pager | tail -1)" "OK"; systemd-analyze security editday-inbox --no-pager | tail -1
