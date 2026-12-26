# EditDay inbox server
Takes photos and videos from the phone and keeps them for EditDay on the Mac. Python 3.9 or newer, nothing to install (ADR 0037).

**Not for real footage yet.** It has only been tested on a Mac, talking to itself. First: the threat model approved, Linux with
full-disk encryption, a port scan and a tried restore from backup.

```
python3 -m editday_inbox --data <folder> serve            # 127.0.0.1:8790, refuses any other address
python3 -m editday_inbox --data <folder> pair phone|mac   # a code for one device, ten minutes, shown once
python3 -m editday_inbox --data <folder> devices          # who is let in, last seen
python3 -m editday_inbox --data <folder> revoke <device>  # out at once
python3 -m editday_inbox --data <folder> items            # what is kept
python3 -m editday_inbox --data <folder> remove <item>…   # deletes for good; nothing else ever deletes
```
Other devices reach it only through the private network: `tailscale serve --bg 8790` gives HTTPS in front of it. Never `tailscale funnel`,
never a port in the router. `editday-inbox.service` is a systemd example, not tried yet.

**Backup:** the data folder holds everything. Stop the server, copy the folder, start it again.

**Tests:** `python3 -B -m unittest discover -s tests -t .` in this folder. `tests/messages.json` is also read by the Swift tests.
