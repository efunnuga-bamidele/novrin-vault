# Novrin Vault: design

One encrypted place on a Mac for passports and IDs, contracts, certificates, insurance papers and recovery codes. It is not a password manager.

**It has not been checked by an outside security expert.** Nothing here is a new cipher; every building block is Apple's CryptoKit or CommonCrypto.

## 1. What it protects against, and what not

It protects the contents when somebody gets the *files*: a stolen or sold Mac or disk, a backup, a synced folder, another account on this Mac, a safe copy on a lost stick. Without the password or the recovery sheet they see only what is listed below.

It notices when files were changed: any changed byte, parts swapped between items or vaults, an old part among new ones. It then says so and never uses the changed part.

It does **not** protect against:

- **A program that runs as you while the vault is open** (malware, a remote-control tool). It can read the memory, the screen and the keys. It can also wait for the password. No app can prevent that.
- **Somebody at the unlocked Mac** while the vault is open. The app locks by itself, but not at once.
- **A weak or known password.** Guessing is slow (section 3), not impossible.
- **The original files.** What was dropped in stays where it was, unprotected. The app says so and never changes or deletes it.
- **What was exported, printed or copied.** Printing goes through the printing system of macOS, which keeps the page on the disk for a while. Only the recovery sheet can be printed.
- **Putting back the whole folder as it was earlier.** An old but complete vault is a right vault. When only one of the two main files is old, this is noticed.
- **Loss.** Whoever can write to the disk can delete the vault. Safe copies help.
- **Traces in memory.** Swift cannot promise to wipe every copy of a text or key. Keys are dropped on locking, the program writes no memory dumps, and macOS encrypts its swap file. A Mac put to sleep should have FileVault on.

Somebody who has the files can see: that it is a Novrin vault, how many files are in it, their rough sizes (rounded up to 64 KB), when they were written, how many times the vault was saved, whether there is a recovery sheet and whether Touch ID is on. macOS may also remember the folder last used in its open and save panels. With reminders on, macOS itself keeps the *days* of reminders, with a text that names nothing.

## 2. Files

`~/Library/Application Support/Novrin Vault/` (only the user may read it):

```
.lock                 held by the running app, so two of them never write
Vault/main.nvault     keys and index
Vault/second.nvault   the same bytes once more, written after it
Vault/objects/<32 hex digits>.nvo   one file or its text, written once and never changed
Vault/touch.json      only with Touch ID on
```

A vault or main file that is set aside gets a name of its own (`Vault before <time>`, `main damaged <time>.nvault`) and stays until the user deletes it.

All numbers are unsigned and big-endian. Ids are 16 random bytes. All random bytes come from the system. `AES-GCM` is AES-256-GCM with a 12-byte random nonce and a 16-byte tag; `AAD` is its additional authenticated data.

### 2.1 Main file

| Offset | Bytes | |
|---|---|---|
| 0 | 8 | `NOVRINVM` |
| 8 | 4 | format version, 1 |
| 12 | 16 | vault id |
| 28 | 8 | revision: 1 for the first save, then one more each time; never 0 |
| 36 | 1 | number of slots, 1 or 2 |
| 37 | 97 each | slots |
| | 12 | nonce of the index |
| | 8 | length *n* of the encrypted index |
| | *n* | encrypted index |
| | 16 | tag of the index |
| | 32 | SHA-256 of everything before |

A slot holds the vault key, encrypted for one way of opening. The password slot comes first; a recovery slot may follow. Each kind occurs at most once.

| Offset in slot | Bytes | |
|---|---|---|
| 0 | 1 | kind: 1 password, 2 recovery code |
| 1 | 4 | rounds of PBKDF2, 10,000 to 50,000,000 |
| 5 | 32 | salt |
| 37 | 12 | nonce |
| 49 | 32 | encrypted vault key |
| 81 | 16 | tag |

- *Slot key* = PBKDF2-HMAC-SHA512(secret, salt, rounds), 32 bytes. The secret is the password as UTF-8 after Unicode normalisation NFC, or the 32 letters of the recovery code (section 3) in capitals.
- *Vault key* = 32 random bytes. In the slot: AES-GCM under the slot key, AAD = bytes 0 to 27 of the file, then bytes 0 to 36 of the slot.
- *Index key* = HKDF-SHA256(vault key, no salt, info `novrin-vault 1 index`), 32 bytes.
- Index: AES-GCM under the index key, AAD = all bytes of the file before the encrypted index (from the magic to the length *n*). So slots, revision and index belong together: an old password slot cannot be put on a new index.
- The plain index is packed (2.3) to a multiple of 16,384 bytes.
- The SHA-256 at the end protects nothing. It tells a file damaged by accident from a wrong password. After a change by somebody who also mends the checksum, the password seems wrong or the index is refused.

### 2.2 Object file

| Offset | Bytes | |
|---|---|---|
| 0 | 8 | `NOVRINVO` |
| 8 | 4 | format version, 1 |
| 12 | 16 | vault id |
| 28 | 16 | object id, as in the file name |
| 44 | 12 | nonce |
| 56 | *n* | encrypted content |
| 56 + *n* | 16 | tag |

Every object has a random 32-byte key of its own, which is used for this one encryption and stands in the index. AES-GCM, AAD = bytes 0 to 43. The content is packed (2.3) to a multiple of 65,536 bytes.

### 2.3 Packing

8 bytes with the length of the content, the content, then zeros until the size is a multiple; none if it is one already. A reader checks that the length fits, that there is less than one whole multiple of zeros, and that they are zeros.

### 2.4 Index

UTF-8 JSON. Days are `YYYY-MM-DD`, times are whole seconds since 1970, ids 32 small hex digits, keys Base64. Keys marked ? may be missing.

```
{ "format": 1,
  "items": [ { "id", "kind", "title", "notes",
      "fields": [ { "id", "name", "value", "isPrivate" } ],
      "labels": [ text ], "isFavourite": bool,
      "begins"?: day, "expires"?: day,
      "codes": [ { "id", "text", "used"?: day } ],
      "files": [ { "id", "name", "type": "pdf" | "picture" | "other",
          "content": { "id", "key", "size" }, "words"?: { "id", "key", "size" }, "isRead": bool } ],
      "created": time, "changed": time, "deleted"?: time } ],
  "settings": { "lockAfter": minutes, "clearAfter": seconds, "reminds": bool, "remindDays": days, "lastCopy"?: time } }
```

`kind` is one of `id`, `passport`, `contract`, `certificate`, `insurance`, `codes`, `note`, `document`. `content` and `words` point to objects: `id` is the object id, `key` its key, `size` the length of its content in bytes. `words` is the text found in a file, for the search, in UTF-8. All ids of items, fields, codes and files differ from each other, and no two entries name the same object. `isRead` says that the app has looked for text.

### 2.5 Safe copy

One file, `.novrinvault`. Everything in it is encrypted already, so it is as safe as the vault, and opens with the password (or recovery sheet) that was right on the day of the copy.

| Bytes | |
|---|---|
| 8 | `NOVRINVC` |
| 4 | format version, 1 |
| 8 | length of the main file |
| … | the main file, byte for byte |
| 4 | number of objects |
| each: 16, 8, … | object id, length of the object file, the object file byte for byte |
| 32 | SHA-256 of everything before |

The objects are exactly those that the index names, each once, sorted by the bytes of the id. A reader checks this.

### 2.6 Versions

Every version of the main file and the safe copy starts with its magic and version and ends with the SHA-256, so a newer file can be told from a damaged one. A reader refuses a version that it does not know and writes nothing. Any change of what is stored, also one more key in the index, gets a new number.

## 3. Secrets

- **Password**: at least 10 characters, and not a well-known or very uniform one. The app can suggest a random one that can be spoken: five groups of five letters, 80 random bits.
- **Rounds**: 2,000,000 of PBKDF2-HMAC-SHA512 for a new slot, about 0.8 s on an M1 Max. The number is stored, so later versions can use more. Apple offers no memory-hard function (Argon2, scrypt), so a good password matters more here. An upper limit stops a strange file from keeping the Mac busy for hours.
- **Recovery code**: 160 random bits as 32 letters from `0123456789ABCDEFGHJKMNPQRSTVWXYZ`, 5 bits each, then 4 letters that find typing mistakes: the first 20 bits of the SHA-256 of the 32 letters (as ASCII capitals), in the same alphabet, highest bits first. Shown in nine groups of four. Reading takes small letters and ignores all white space and dashes; it reads `O` as `0`, `I` and `L` as `1`. It is shown once and never stored. It is written into the vault only when the user says that it is on paper; until then an earlier sheet stays good.
- **Changing the password** writes a new password slot with a new salt. The vault key, and so the recovery sheet, stay. If somebody may know the old password, "Also make a new key" makes a new vault key: then the recovery sheet and Touch ID end and must be made again. Whoever already had the files *and* the old password can still read what was in them then.
- **Touch ID** (off at first): the vault key, encrypted with HPKE (RFC 9180; P-256, HKDF-SHA256, AES-256-GCM; info `novrin-vault 1 touch`, AAD = vault id) for a key that lives in the Secure Enclave of this Mac. It can be used only with a finger that was registered when it was switched on. `touch.json` holds the wrapped key; it is useless on another Mac and never part of a safe copy. No Keychain is used.
- Making a new recovery sheet, changing the password and switching on Touch ID ask for the password again.

**Without the password or the recovery sheet nobody can open the vault.** There is no other way in. The app says this before a vault is made, and the user has to confirm it.

## 4. Writing without losing anything

One change is written in this order, each step finished on the disk (`F_FULLFSYNC`) before the next:

1. New objects: under a temporary name, read back and opened, then renamed.
2. `main.nvault`: under a temporary name, read back and compared, then renamed over the old one. **This is the moment of saving.**
3. `second.nvault`, in the same way.
4. Objects that neither file names are deleted.

Stopping anywhere leaves either the old or the new state, whole. Leftovers are removed when the vault is next opened.

**Opening** reads both main files. The one with the higher revision counts, `main` if equal.

| Found | What happens |
|---|---|
| both good, `second` older or equal | normal; `second` is written again if older |
| one damaged, missing or not readable | the other is used, the damaged one is set aside, and the app says so |
| `main` older than `second` | the newer one is used, and the app says so |
| the password fits only the older file | the app says so and asks before going on with it; the newer one is set aside |
| both damaged | nothing is written; the app shows how to bring back a safe copy |
| a newer version in either | nothing is written |
| none, but objects are there | nothing is written; as for damaged |

While anything was set aside in the vault folder, no object is deleted, since the file set aside may name it.

If another program changed `main.nvault` since the app read it, that one is set aside before saving.

A new vault, and one brought back, is built in a folder of its own, opened and checked completely, and then put in place in one step. A vault that was there before is set aside whole.

**Damaged objects** harm only their file. The app names it; the rest stays usable.

**Deleting**: items go to Deleted first. "Delete for ever" removes the item with its keys from both main files, then the objects. Older backups, safe copies and snapshots of the disk still have them.

## 5. In the app

- It locks after the chosen time without a key or click (5 minutes; files that are coming in and safe copies count as use, as long as they go on), when the Mac sleeps, the screen locks or the screen saver starts, when another user comes to the front, and with ⌘L. Changes are saved first. If that fails they stay encrypted in the memory, with their files on the disk, and the app tries again until they are saved. No other vault takes the place of this one before that. If the vault was changed by something else meanwhile, the change is put beside it as a file of its own.
- Private fields and codes are covered until clicked, and again when another item is shown.
- The window asks macOS to keep it out of screenshots and screen sharing. Newer capture methods can ignore that, and a camera always can. The app says so.
- Copying marks the text as private for clipboard managers, keeps it off other devices, and clears the clipboard after 30 seconds, only if nothing else was copied since. This cannot be promised after a crash.
- Text fields have no spell checker, no completion, no writing tools and no services, since those hand text to other programs.
- PDFs and pictures are drawn from memory. Links and scripts in a PDF do nothing. No Quick Look, no temporary files.
- Text in PDFs and pictures is read on this Mac for the search and stored encrypted.
- Reminders are off at first. They say only that something runs out soon.
- No network, no log, no list of recent files.
- Exporting asks first and says that the copy is not protected. If the app or the Mac breaks down in the middle, a hidden half file `.new-…` can stay in the chosen folder.
- If the folder cannot be locked against a second running app, nothing is opened or written.

## 6. Limits

One file up to 200 MB (200,000,000 bytes), 20,000 items, 128 MB of index. Pictures up to 200 megapixels. The search reads up to 60 pages of pictures and 2,000,000 letters in one file.

## 7. How it is tested

Known vectors for the building blocks. Every byte of each kind of file changed, with and without a right checksum. Parts swapped and put back old. A stop at every single step of writing, and a real program killed at random. All files the app writes, temporary folders and preferences searched for the contents. A second reader in Python, `tools/read-vault.py`, written from this description alone, by somebody who had not seen the app's code.

## 8. Later

Several vaults, printing and signing papers, a scanner, sharing between people, earlier versions of an item, other systems (the format has nothing that only Apple offers, except `touch.json`), a memory-hard key derivation, and before all of that an outside review.
