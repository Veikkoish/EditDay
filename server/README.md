# EditDay inbox server
Takes photos and videos from the phone and keeps them for EditDay on the Mac. Python 3.9 or newer, nothing to download (ADR 0037).
The threat model is in `SECURITY.md`. All of this is meant to hold with the code public: the only secrets are the devices' tokens and the
pairing codes, which are made on your machine.

**Before real footage:** full-disk encryption, a port scan from home and from outside, `revoke` tried, a backup restored once.

## A new server
1. Install Debian or Ubuntu **with full-disk encryption** (it is a choice in the installer). Give the machine a neutral name: names of
   HTTPS certificates are public.
2. Install Tailscale from tailscale.com, sign in with `sudo tailscale up`. In its admin console switch on MagicDNS and HTTPS certificates.
3. Format the backup disk as ext4 (encrypted) and mount it always at the same place: unlocked by a key file on the system disk (`/etc/crypttab`), mounted by
   `/etc/fstab`, both with `nofail`, so that the machine also starts without it. It must belong to root;
   a disk the desktop mounts by itself does not, and the installer refuses it.
   Copy this folder to the machine and run `sudo ./install.sh --backup /mnt/<another disk>`. Run it again to update.
4. `sudo tailscale serve --bg 8790` puts HTTPS in front, for your own devices only. Never `tailscale funnel`, never a port in the router.
5. `editday-inbox doctor` until nothing says PROBLEM.
6. `editday-inbox pair phone` shows a QR code for the phone; `editday-inbox pair mac` a line to paste on the Mac.

## Commands
```
editday-inbox pair phone|mac      a code for one device, ten minutes, shown once
editday-inbox devices             who is let in, last seen
editday-inbox revoke <device>     out at once
editday-inbox items               what is kept
editday-inbox remove <item>…      deletes for good
editday-inbox clean [--days 30]   deletes what the Mac has had for a while; asks first
editday-inbox backup <folder>     now, instead of waiting for the night
editday-inbox check-backup <f>    reads the whole backup again
editday-inbox address [https://…] only when it is not found by itself
editday-inbox doctor              checks the setup
```
Nothing is deleted by itself. `journalctl -u editday-inbox` has devices, actions and sizes, never names.

## Backup and restore
Every day, only what is new, to `<disk>/editday-inbox`; the last 14 lists of what there is are kept. Media you remove from the server stays in
the backup until you delete it there. The backup is as private as the server: keep that disk encrypted too.
Each backup reads a thirtieth of the files again on both disks; a bad one is replaced from the other side.

On a new machine: `sudo ./install.sh --restore /mnt/<disk>/editday-inbox`. Every device has to be paired again, because the backup may be
older than a `revoke`. Unfinished uploads go on from the phone. Files that are damaged in the backup are left out and named. If the last copy
does not open, add `--snapshot <name>` with an earlier one from that folder.

## Tests
`scripts/server-test.sh` in the repository. `server/tests/linux/run.sh` tries `install.sh` on throwaway Debian and Ubuntu machines in Docker.
`tests/messages.json` is also read by the Swift tests. To run it without installing: `python3 -m editday_inbox --data <folder> serve`.
