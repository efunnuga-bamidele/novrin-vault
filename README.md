# Novrin Vault

One encrypted place on your Mac for passports and IDs, contracts, certificates, insurance papers and recovery codes.

> **No outside security expert has checked this app yet.** It uses only Apple's own encryption, and its rules are written down for everybody to read. Still: keep your original papers, and keep a safe copy.

- **Drop PDFs and pictures in**, or fill in a simple form: ID card, passport, contract, certificate, insurance, recovery codes, note.
- **Find everything**, also words inside PDFs and pictures. Labels and favourites.
- **See your papers in the app.** Nothing is written to the disk unencrypted for that.
- **What runs out soon** in one list, with reminders that never say what it is.
- **Recovery codes** as a list. Tick off the used ones. A copied code leaves the clipboard by itself.
- **Opens with a password**, and with Touch ID if you switch it on. It locks by itself, on sleep, and when the screen locks.
- **A recovery sheet** to print, and a **safe copy** of everything as one encrypted file.

## If you lose the password

Without the password or the recovery sheet **nobody** can open the vault, also not the makers of the app. There is no other way in. Make the recovery sheet, and keep it away from the Mac.

## What it does not protect against

- **A harmful program on your Mac** while the vault is open. It can read everything you can read. No app can prevent that.
- **Somebody at your open Mac** before the vault locks.
- **A weak password.** Guessing is slow, not impossible. The app can suggest a good one.
- **The files you dropped in.** The vault holds copies. The originals still lie where they were, unprotected. The app never changes or deletes them.
- **What you export or print.** An exported file is not protected any more. macOS keeps a printed page on the disk for a while.
- **Screenshots, for certain.** The window asks macOS to keep it out of screenshots and screen sharing. Newer programs can ignore that, and a camera always can.
- **Losing the disk.** Make a safe copy and keep it somewhere else.

Somebody who has the files, but not the password, can see that it is a vault, how many files are in it, their rough sizes, and when they were written.

## Your vault is not lost by accident

- Every change is written to a new file first, checked, and then put in place. There are two copies of the most important file.
- Every changed or damaged byte is noticed. A damaged vault, or one from a newer version, is never overwritten.
- When you bring a safe copy back, the vault that was there is kept beside it, still encrypted, as `Vault before …`. To go back to it, quit the app and swap the two folders' names in `~/Library/Application Support/Novrin Vault`. Delete it when you are sure.
- You can read your vault without this app: `python3 tools/read-vault.py` is a small program for that, written only from the description of the format. Its output is not protected.

The rules and the file format are in [docs/design.md](docs/design.md).

## Keys

| Key | Does |
|---|---|
| ⌘N | something new |
| ⌘O | put files in |
| ⌘E | edit, done |
| ⌘F | search |
| ⌘L | lock now |
| ⌘1 to ⌘4, ⌘, | the pages, Settings |

## Limits

- One vault, for one person. No syncing.
- A file can have up to 200 MB. Only PDFs and pictures can be seen in the app; others can be kept and exported.
- A PDF with a password of its own can be kept, but not shown.
- It has been tried on one Mac with Apple silicon. It has not been tried on Intel, on other Macs or with a real printer yet, and the download is for Apple silicon only.

## Privacy

It never uses the internet, needs no account, and writes no log. Everything is in `~/Library/Application Support/Novrin Vault`. If you switch reminders on, macOS keeps their days outside the vault, but not what they are about.

## Install

Needs macOS 14 or later and Apple silicon. The app is not signed with a paid Apple account, so macOS blocks it the first time. Try to open it once, then choose **Open Anyway** in System Settings, Privacy & Security.

## Build

- `macos/Sources/VaultCore`: encryption, the files, saving. No window.
- `macos/Sources/NovrinVault`: the app. It uses `novrin-kit`, which must be in the folder next to this one.
- `cd macos && swift test` runs the tests, `NOVRIN_SELFTEST=<empty folder> .build/debug/NovrinVault` drives the real window, and `./package.sh` makes the app and the disk image.
- A debug build refuses to start without `NOVRIN_DEMO=1` or another folder of its own, so it never opens your real vault.

MIT licence.
