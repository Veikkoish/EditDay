# Threat model of the EditDay inbox server
Approved by the owner on 2026-12-24. **Changed after the approval** below lists what is new since then and still wants a look.
The code is public. Nothing here depends on anybody not knowing how it works: the only secrets are the devices' tokens (256 random bits)
and the pairing codes, both made on your own machine.

**For one owner, inside a private network.** This is not a server for the open internet or for several people; that needs accounts, limits per
person and another threat model.

What matters: private footage, project names, the devices' tokens, the Mac itself.

| Threat | What stops or limits it | What is left |
|---|---|---|
| Someone on the internet | no public port; loopback only behind the private network | mistakes in setup: port scan before use |
| Tailscale account taken over, or another device in the network | a token per device, pairing only from the server's terminal | they can knock and void a pairing code |
| Lost phone | `revoke`, also from the Mac; a phone cannot download or delete finished media; Keychain, this device only | project names and what is still queued on it |
| Lost or stolen Mac | FileVault, `revoke` | that Mac could download everything, and shut out other devices, until revoked |
| Stolen server or disk, or backup disk | full-disk encryption on all of them | the server itself can read the footage: accepted, not end to end |
| Another program on the server | own user, folders 0700, hardened units, still needs a token | root sees all |
| Taken-over server sends bad files to the Mac | names cleaned on the Mac, only photo, video and sound types, size and hash checked, nothing run; its numbers and words are checked before they are used or shown | a flaw in Apple's or ffmpeg's decoders |
| Hostile names or requests | names never become paths on the server; sizes, time and connections capped | slowing the server down |
| A false invitation (somebody else's QR code or line) | no link opens the app; the phone and the Mac show the server's name and ask | saying yes to a stranger's server |
| Broken or partial transfer, power cut | hash per part and per file, synced before "received" | a dying disk: backups |
| Leaks in logs or git | logs hold device, action and size, never names or tokens; tokens only in `secrets/` (0600) or Keychain | |
| Loss of the only copy | server keeps files until removed by hand, a daily backup on another disk, both read again over a month; Photos on the phone keeps its own | server and backup in one house: fire, theft. What was shared from another app than Photos may have no other copy: the app deletes its own when the server has it |
| Someone changes the backup disk | links on it are not followed; a restore or check only reads it: checked rows go into a new database, no devices, settings or triggers; files must match their hash | they can take media out of the lists, or add their own |

## Changed after the approval
Made while finishing it on 2026-12-24. Each widens or moves trust a little.
1. **A Mac may list the devices and shut them out.** Before, only the server's terminal could. A stolen Mac could shut the others out, but it
   cannot let anybody in: codes are still made on the server only.
2. **A phone may take back its own unfinished upload**, so its room is free again. Finished media still cannot be deleted by any device.
3. **A phone hears which of its files the Mac has**, to show "On your Mac". Only its owner's, and only ids it already knows.
4. **Any device may sign itself out.**
5. **Every device may ask how much room is free and when the last backup was.**
6. **Backups:** a second copy of everything, readable by whoever has that disk. Media you remove from the server stays there. A good copy on that
   disk may replace a damaged file on the server.
7. **Restoring shuts out every device**, since a backup may be older than a `revoke`.
8. **The code is also shown as a QR code**, which a camera behind you can read. It works once, for ten minutes, and `editday-inbox devices` shows
   who used it.
9. **The Mac fetches by itself** while EditDay is open (can be switched off): a paired phone can make projects, put clips on the timeline of the
   projects it asked for, and bring files to Apple's and ffmpeg's decoders without a click. The number of projects over time is not limited.
10. **The server finishes files by itself**, and the Mac still gets finished media of a phone that was shut out afterwards.
11. **Project names are in the phone's notifications**, so perhaps on its lock screen (Settings, Notifications, Show Previews).
12. **iOS keeps the token inside the requests it carries out while the app sleeps**, so it is not only in the Keychain.

## Reviewed
2026-12-24, by a second AI agent with a running server and a throwaway Linux machine, not by a person. It found no way in for a stranger. What it
found in restore, backup, installer and clients is fixed, each with a test (`tests/test_review.py`, `tests/test_backup.py`, `tests/linux/machine.sh`).
Another agent then tried to break the fixes and found more in the backup code, fixed and tested the same way.

## Before real footage
Full-disk encryption on the server and the backup disk; a port scan from home and from outside; `revoke` tried; a backup restored once.
Found something? Do not open a public issue with details; write to the owner of the repository first.
