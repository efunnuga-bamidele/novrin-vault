#!/usr/bin/python3
"""Reads a Novrin Vault without the app.

This is the promise that your papers are not locked into one program: one file,
nothing to install, no network, only what Python itself brings. It was written
from docs/design.md (sections 2 and 3) alone and shares no code with the app, so
it also shows that the description of the format is right.

  read-vault.py FOLDER_WITH_main.nvault   [--recovery] [--out FOLDER] [--pure]
  read-vault.py COPY.novrinvault          [--recovery] [--out FOLDER] [--pure]
  read-vault.py main.nvault               [--recovery] [--out FOLDER] [--pure]
  read-vault.py --selftest

The password (with --recovery: the recovery code) is asked for, or read from the
first line of standard input. It is never an argument, because other programs can
see arguments. The vault itself is only read, never written.

Without --out the index and a SHA-256 of every object are printed as JSON.
With --out the files are written, decrypted, into a new or empty folder.

Exit code: 0 good, 2 damaged or not readable, 3 wrong password or recovery code.
"""

import argparse
import base64
import collections
import contextlib
import datetime
import getpass
import hashlib
import hmac
import io
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import unicodedata


class VaultError(Exception):
    """Something is damaged, unknown or not allowed. The text is for the user."""
    exit_code = 2


class WrongSecret(VaultError):
    exit_code = 3


def note(text):
    print("read-vault: " + text, file=sys.stderr)


# ---------------------------------------------------------------- AES-256 (FIPS 197)

def times_two(a):
    """Doubling in the number field of AES."""
    return ((a << 1) ^ (0x11B if a & 0x80 else 0)) & 0xFF


def make_sbox():
    # The table is calculated and not typed in, so there is no typing mistake to find.
    power, log, x = [0] * 255, [0] * 256, 1
    for i in range(255):
        power[i], log[x] = x, i
        x ^= times_two(x)  # times three, which reaches every number but zero
    box = bytearray(256)
    for a in range(256):
        b = power[(255 - log[a]) % 255] if a else 0  # the inverse of a
        s = 0x63
        for turn in range(5):
            s ^= ((b << turn) | (b >> (8 - turn))) & 0xFF
        box[a] = s
    return bytes(box)


SBOX = make_sbox()
SBOX_DOUBLED = bytes(times_two(s) for s in SBOX)


def expand_key(key):
    """The 15 round keys of AES-256, 16 bytes each."""
    words, constant = [key[i:i + 4] for i in range(0, 32, 4)], 1
    for i in range(8, 60):
        w = words[-1]
        if i % 8 == 0:
            w = (w[1:] + w[:1]).translate(SBOX)
            w = bytes([w[0] ^ constant]) + w[1:]
            constant = times_two(constant)
        elif i % 8 == 4:
            w = w.translate(SBOX)
        words.append(bytes(a ^ b for a, b in zip(words[i - 8], w)))
    return [b"".join(words[i:i + 4]) for i in range(0, 60, 4)]


def encrypt_blocks(round_keys, blocks):
    """AES on many 16-byte blocks at once.

    Python is slow byte by byte but quick on long strings. So all first bytes of
    the blocks are kept in one string, all second bytes in the next, and so on.
    A table look-up is then one `translate`, an exclusive-or one operation on a
    very long number.
    """
    n = len(blocks) // 16
    ones = int.from_bytes(b"\x01" * n, "big")  # times k: the byte k, n times

    def number(string):
        return int.from_bytes(string, "big")

    state = [(number(blocks[i::16]) ^ round_keys[0][i] * ones).to_bytes(n, "big")
             for i in range(16)]
    # ShiftRows: the byte in row r, column c comes from column c + r.
    source = [4 * ((c + r) % 4) + r for c in range(4) for r in range(4)]
    for key in round_keys[1:14]:
        one = [number(state[i].translate(SBOX)) for i in source]
        two = [number(state[i].translate(SBOX_DOUBLED)) for i in source]
        state = []
        for i in range(16):
            column = i & 12
            b, c, d = column + (i + 1) % 4, column + (i + 2) % 4, column + (i + 3) % 4
            # MixColumns: 2a + 3b + c + d, where 3b = 2b + b
            mixed = two[i] ^ two[b] ^ one[b] ^ one[c] ^ one[d] ^ key[i] * ones
            state.append(mixed.to_bytes(n, "big"))
    out = bytearray(16 * n)
    for i in range(16):  # the last round has no MixColumns
        last = number(state[source[i]].translate(SBOX)) ^ round_keys[14][i] * ones
        out[i::16] = last.to_bytes(n, "big")
    return bytes(out)


# --------------------------------------------------------- GCM (NIST SP 800-38D)

def counter_mode(round_keys, nonce, data):
    """Encrypts or decrypts, which is the same. Block 1 is for the tag, so data starts at 2."""
    out, step = [], 65536
    for start in range(0, len(data), step):
        part = data[start:start + step]
        n = (len(part) + 15) // 16
        first = 2 + start // 16
        counters = struct.pack(">%dI" % n, *range(first, first + n))
        blocks = bytearray((nonce + bytes(4)) * n)
        for i in range(4):
            blocks[12 + i::16] = counters[i::4]
        stream = encrypt_blocks(round_keys, bytes(blocks))[:len(part)]
        mixed = int.from_bytes(part, "big") ^ int.from_bytes(stream, "big")
        out.append(mixed.to_bytes(len(part), "big"))
    return b"".join(out)


def ghash_tables(h):
    """For each of the 16 places in a block: every byte value there, times h."""
    powers = []  # h times x to the power 0 ... 127; in GCM the highest bit is x^0
    for _ in range(128):
        powers.append(h)
        h = (h >> 1) ^ (0xE1 << 120 if h & 1 else 0)
    tables = []
    for place in range(16):
        table = [0] * 256
        for bit in range(8):
            table[1 << bit] = powers[8 * place + 7 - bit]
            for low in range(1, 1 << bit):
                table[(1 << bit) + low] = table[1 << bit] ^ table[low]
        tables.append(table)
    return tables


def ghash(h, aad, data):
    t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11, t12, t13, t14, t15 = ghash_tables(h)
    y, from_bytes = 0, int.from_bytes
    lengths = struct.pack(">QQ", 8 * len(aad), 8 * len(data))
    for part in (aad, data, lengths):
        part += bytes(-len(part) % 16)
        for i in range(0, len(part), 16):
            a, b, c, d, e, f, g, j, k, l, m, n, o, p, q, r = \
                (y ^ from_bytes(part[i:i + 16], "big")).to_bytes(16, "big")
            y = (t0[a] ^ t1[b] ^ t2[c] ^ t3[d] ^ t4[e] ^ t5[f] ^ t6[g] ^ t7[j]
                 ^ t8[k] ^ t9[l] ^ t10[m] ^ t11[n] ^ t12[o] ^ t13[p] ^ t14[q] ^ t15[r])
    return y


def gcm_tag(round_keys, nonce, encrypted, aad):
    h = int.from_bytes(encrypt_blocks(round_keys, bytes(16)), "big")
    mask = int.from_bytes(encrypt_blocks(round_keys, nonce + b"\0\0\0\1"), "big")
    return (ghash(h, aad, encrypted) ^ mask).to_bytes(16, "big")


def pure_gcm_open(key, nonce, encrypted, tag, aad):
    """The plain bytes, or None if anything was changed. Nothing unchecked gets out."""
    round_keys = expand_key(key)
    if not hmac.compare_digest(gcm_tag(round_keys, nonce, encrypted, aad), tag):
        return None
    return counter_mode(round_keys, nonce, encrypted)


gcm_open = pure_gcm_open


def use_fast_cipher_if_there():
    """The module `cryptography` is quicker for big files. It is not needed."""
    global gcm_open
    try:
        from cryptography.exceptions import InvalidTag
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError:
        return

    def fast_gcm_open(key, nonce, encrypted, tag, aad):
        try:
            return AESGCM(key).decrypt(nonce, encrypted + tag, aad)
        except InvalidTag:
            return None
    gcm_open = fast_gcm_open


# ----------------------------------------------------------------- keys and secrets

def hkdf_sha256(secret, salt, info, length):
    """RFC 5869. "No salt" means 32 zero bytes there."""
    start = hmac.new(salt or bytes(32), secret, hashlib.sha256).digest()
    out = block = b""
    while len(out) < length:
        block = hmac.new(start, block + info + bytes([len(out) // 32 + 1]), hashlib.sha256).digest()
        out += block
    return out[:length]


def slot_key(secret, salt, rounds):
    return hashlib.pbkdf2_hmac("sha512", secret, salt, rounds, 32)


CODE_LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"  # no I, L, O, U: too easy to mix up


def code_check_letters(letters):
    """The 4 letters after the 32: the first 20 bits of a SHA-256, 5 bits each."""
    bits = int.from_bytes(hashlib.sha256(letters.encode("ascii")).digest()[:3], "big") >> 4
    return "".join(CODE_LETTERS[(bits >> shift) & 31] for shift in (15, 10, 5, 0))


def recovery_secret(typed):
    """What a person typed from the sheet, as the 32 letters that make the key."""
    letters = ""
    for c in typed:
        if c.isspace() or unicodedata.category(c) == "Pd":  # Pd: every kind of dash
            continue
        c = c.upper() if c.isascii() else c
        c = {"O": "0", "I": "1", "L": "1"}.get(c, c)
        if c not in CODE_LETTERS:
            raise WrongSecret("the recovery code has a letter or sign that never occurs in one")
        letters += c
    if len(letters) != 36:
        raise WrongSecret("a recovery code has 36 letters, this one has %d" % len(letters))
    if code_check_letters(letters[:32]) != letters[32:]:
        raise WrongSecret("there is a typing mistake in the recovery code")
    return letters[:32].encode("ascii")


def read_secret(recovery):
    if sys.stdin.isatty():
        typed = getpass.getpass("Recovery code: " if recovery else "Password: ")
    else:
        line = sys.stdin.buffer.readline()
        line = line[:-1] if line.endswith(b"\n") else line
        line = line[:-1] if line.endswith(b"\r") else line
        try:
            typed = line.decode("utf-8")
        except UnicodeDecodeError:
            raise VaultError("the first line of the input is not UTF-8 text")
    if not typed:
        raise VaultError("no %s was given" % ("recovery code" if recovery else "password"))
    if recovery:
        return recovery_secret(typed)
    # An accented letter can be stored in two ways. NFC makes them one.
    return unicodedata.normalize("NFC", typed).encode("utf-8", "surrogateescape")


# ------------------------------------------------------------- the parts of the files

VERSION = 1
SLOT_BYTES = 97
INDEX_MULTIPLE = 16384
OBJECT_MULTIPLE = 65536
MAIN_MAGIC, OBJECT_MAGIC, COPY_MAGIC = b"NOVRINVM", b"NOVRINVO", b"NOVRINVC"


def big_endian(data):
    return int.from_bytes(data, "big")


# Every version of a main file and of a safe copy has the magic, the version and the
# checksum at the same places (2.6). So these are checked in the order magic, checksum,
# version: then a damaged version number is not taken for a newer format.

def check_magic(data, magic, what):
    if data[:8] != magic:
        raise VaultError("%s is not what it should be (wrong first bytes)" % what)


def check_version(data, what):
    if len(data) < 12:
        raise VaultError("%s is cut off" % what)
    version = big_endian(data[8:12])
    if version != VERSION:
        raise VaultError("%s has format version %d, this reader knows only %d"
                         % (what, version, VERSION))


def unpack(padded, multiple, what):
    """Takes off the length in front and the zeros behind (2.3)."""
    length = big_endian(padded[:8])
    zeros = len(padded) - 8 - length
    if not 0 <= zeros < multiple or padded[8 + length:].count(0) != zeros:
        raise VaultError("%s is packed in a wrong way" % what)
    return padded[8:8 + length]


Slot = collections.namedtuple("Slot", "kind rounds salt nonce encrypted tag aad")
Main = collections.namedtuple("Main", "vault_id revision slots nonce encrypted tag aad")


def parse_main(data, what="the main file"):
    """Everything about a main file that can be checked without the password (2.1)."""
    check_magic(data, MAIN_MAGIC, what)
    if hashlib.sha256(data[:-32]).digest() != data[-32:]:
        raise VaultError("%s is damaged (its checksum is wrong)" % what)
    check_version(data[:-32], what)
    count = data[36] if len(data) > 36 else 0
    if count not in (1, 2):
        raise VaultError("%s has a wrong number of slots" % what)
    index_start = 37 + SLOT_BYTES * count + 20
    if len(data) < index_start + 16 + 32:
        raise VaultError("%s is cut off" % what)
    revision = big_endian(data[28:36])
    if revision < 1:
        raise VaultError("%s has revision 0, which is never written" % what)

    slots = []
    for i in range(count):
        s = data[37 + SLOT_BYTES * i:][:SLOT_BYTES]
        if s[0] != i + 1:  # 1 password, then 2 recovery code: so also each only once
            raise VaultError("%s has a slot of a wrong kind or in the wrong order" % what)
        rounds = big_endian(s[1:5])
        if not 10000 <= rounds <= 50000000:
            raise VaultError("%s has a slot with a number of rounds that is not allowed" % what)
        slots.append(Slot(s[0], rounds, s[5:37], s[37:49], s[49:81], s[81:97],
                          data[:28] + s[:37]))

    n = big_endian(data[index_start - 8:index_start])
    if index_start + n + 16 + 32 != len(data):
        raise VaultError("%s is longer or shorter than it says" % what)
    if n == 0 or n % INDEX_MULTIPLE:
        raise VaultError("%s has an index of a wrong length" % what)
    return Main(data[12:28], revision, slots, data[index_start - 20:index_start - 8],
                data[index_start:index_start + n], data[index_start + n:-32],
                data[:index_start])


def open_index(main, secret, recovery):
    """Secret, slot key, vault key, index key, index: one opens the next."""
    slot = main.slots[1 if recovery else 0]
    vault_key = gcm_open(slot_key(secret, slot.salt, slot.rounds),
                         slot.nonce, slot.encrypted, slot.tag, slot.aad)
    if vault_key is None:
        raise WrongSecret("the %s is wrong" % ("recovery code" if recovery else "password"))
    index_key = hkdf_sha256(vault_key, b"", b"novrin-vault 1 index", 32)
    padded = gcm_open(index_key, main.nonce, main.encrypted, main.tag, main.aad)
    if padded is None:
        raise VaultError("the index was changed or belongs to another main file")
    return parse_index(unpack(padded, INDEX_MULTIPLE, "the index"))


def open_object(data, vault_id, object_id, key, size):
    """The content of one object file (2.2). object_id is the 32 hex digits."""
    what = "object " + object_id
    check_magic(data, OBJECT_MAGIC, what)
    check_version(data, what)
    n = len(data) - 56 - 16
    if n <= 0 or n % OBJECT_MULTIPLE:
        raise VaultError(what + " has a wrong length")
    if data[12:28] != vault_id:
        raise VaultError(what + " belongs to another vault")
    if data[28:44] != bytes.fromhex(object_id):
        raise VaultError(what + " says that it is another object")
    padded = gcm_open(key, data[44:56], data[56:-16], data[-16:], data[:44])
    if padded is None:
        raise VaultError(what + " is damaged or was changed")
    content = unpack(padded, OBJECT_MULTIPLE, what)
    if len(content) != size:
        raise VaultError(what + " has another size than the index says")
    return content


# ------------------------------------------------------------------ the index (2.4)

def is_text(v):
    return isinstance(v, str)


def is_flag(v):
    return isinstance(v, bool)


def is_number(v):
    return type(v) is int and v >= 0  # in Python True is also an int, hence type()


def is_format(v):
    return type(v) is int and v == 1


def is_id(v):
    return is_text(v) and re.fullmatch("[0-9a-f]{32}", v) is not None


def is_day(v):
    if not is_text(v) or not re.fullmatch("[0-9]{4}-[0-9]{2}-[0-9]{2}", v):
        return False
    try:
        datetime.date(int(v[:4]), int(v[5:7]), int(v[8:]))
        return True
    except ValueError:
        return False


def is_key(v):
    try:
        raw = base64.b64decode(v, validate=True) if is_text(v) else b""
    except ValueError:
        return False
    return len(raw) == 32 and base64.b64encode(raw).decode() == v


def one_of(*words):
    return lambda v: is_text(v) and v in words


# The same picture as in the description. A "?" at the end: may be missing.
POINTER = {"id": is_id, "key": is_key, "size": is_number}
INDEX = {
    "format": is_format,
    "items": [{
        "id": is_id,
        "kind": one_of("id", "passport", "contract", "certificate", "insurance",
                       "codes", "note", "document"),
        "title": is_text, "notes": is_text,
        "fields": [{"id": is_id, "name": is_text, "value": is_text, "isPrivate": is_flag}],
        "labels": [is_text], "isFavourite": is_flag,
        "begins?": is_day, "expires?": is_day,
        "codes": [{"id": is_id, "text": is_text, "used?": is_day}],
        "files": [{"id": is_id, "name": is_text, "type": one_of("pdf", "picture", "other"),
                   "content": POINTER, "words?": POINTER, "isRead": is_flag}],
        "created": is_number, "changed": is_number, "deleted?": is_number}],
    "settings": {"lockAfter": is_number, "clearAfter": is_number, "reminds": is_flag,
                 "remindDays": is_number, "lastCopy?": is_number},
}


def check_shape(value, shape, where):
    if isinstance(shape, dict):
        if not isinstance(value, dict):
            raise VaultError("%s is not an object" % where)
        known = {name.rstrip("?") for name in shape}
        # One more key means a newer format (2.6), so it must not be passed over.
        if set(value) - known:
            raise VaultError("%s has a key that this format does not know" % where)
        for name, inner in shape.items():
            plain = name.rstrip("?")
            if plain in value:
                check_shape(value[plain], inner, where + "." + plain)
            elif plain == name:
                raise VaultError("%s.%s is missing" % (where, plain))
    elif isinstance(shape, list):
        if not isinstance(value, list):
            raise VaultError("%s is not a list" % where)
        for i, inner in enumerate(value):
            check_shape(inner, shape[0], "%s[%d]" % (where, i))
    elif not shape(value):
        raise VaultError("%s has a value that is not allowed" % where)


def no_double_keys(pairs):
    if len({name for name, _ in pairs}) != len(pairs):
        raise ValueError("a key occurs twice")
    return dict(pairs)


def parse_index(raw):
    try:
        index = json.loads(raw.decode("utf-8"), object_pairs_hook=no_double_keys)
    except (ValueError, RecursionError):
        raise VaultError("the index is not right JSON")
    check_shape(index, INDEX, "index")
    return index


def pointers(index):
    """Every object that the index names: {object id: (key, size)}."""
    found = {}
    for item in index["items"]:
        for file in item["files"]:
            for pointer in (file["content"], file.get("words")):
                if pointer is None:
                    continue
                value = (base64.b64decode(pointer["key"]), pointer["size"])
                if found.setdefault(pointer["id"], value) != value:
                    raise VaultError("the index names object %s in two different ways"
                                     % pointer["id"])
    return found


# --------------------------------------------------------------- where the bytes are

class FolderObjects:
    """Objects as single files in a folder (2)."""

    def __init__(self, folder):
        self.folder = folder

    def check_list(self, wanted):
        # Files too many are normal here: the app may have been stopped before it
        # cleaned up, and it keeps them while a damaged main file is set aside.
        try:
            there = {name[:-4] for name in os.listdir(self.folder) if name.endswith(".nvo")}
        except FileNotFoundError:
            there = set()
        if there - set(wanted):
            note("%d object file(s) are not named by the index and were not read"
                 % len(there - set(wanted)))

    def read(self, object_id):
        try:
            with open(os.path.join(self.folder, object_id + ".nvo"), "rb") as f:
                return f.read()
        except FileNotFoundError:
            raise VaultError("object %s is missing" % object_id)


class SafeCopy:
    """One .novrinvault file (2.5). It may be many GB, so it is never read as a whole."""

    def __init__(self, file):
        self.file = file
        self.end = os.fstat(file.fileno()).st_size - 32  # where the checksum begins
        what = "the safe copy"
        start = self.take(0, 12)
        check_magic(start, COPY_MAGIC, what)
        self.check_sum()
        check_version(start[:max(self.end, 0)], what)
        self.main_bytes, at = self.take_with_length(12)
        count, at = big_endian(self.take(at, 4)), at + 4
        self.places = collections.OrderedDict()
        last = ""
        for _ in range(count):
            object_id = self.take(at, 16).hex()
            length = big_endian(self.take(at + 16, 8))
            if object_id <= last:
                raise VaultError("the objects in the safe copy are not in order, or one is double")
            if at + 24 + length > self.end:
                raise VaultError("the safe copy is cut off")
            self.places[object_id] = (at + 24, length)
            last, at = object_id, at + 24 + length
        if at != self.end:
            raise VaultError("the safe copy has bytes too many at the end")

    def take(self, at, length):
        # Bytes 0 to 11 are read before the checksum is known to be there.
        if at + length > max(self.end, 12):
            raise VaultError("the safe copy is cut off")
        self.file.seek(at)
        return self.file.read(length)

    def take_with_length(self, at):
        length = big_endian(self.take(at, 8))
        return self.take(at + 8, length), at + 8 + length

    def check_sum(self):
        if self.end < 0:
            raise VaultError("the safe copy is cut off")
        total, left = hashlib.sha256(), self.end
        self.file.seek(0)
        while left:
            part = self.file.read(min(left, 1 << 20))
            if not part:
                raise VaultError("the safe copy became shorter while it was read")
            total.update(part)
            left -= len(part)
        if self.file.read() != total.digest():
            raise VaultError("the safe copy is damaged (its checksum is wrong)")

    def check_list(self, wanted):
        if list(self.places) != sorted(wanted):
            raise VaultError("the safe copy does not hold exactly the objects of its index")

    def read(self, object_id):
        return self.take(*self.places[object_id])


def read_file(path):
    with open(path, "rb") as f:
        return f.read()


def compare_second(folder, main_bytes, revision):
    """The app keeps the main file twice. Only main.nvault is read; a difference is told."""
    path = os.path.join(folder, "second.nvault")
    try:
        second = read_file(path)
    except FileNotFoundError:
        note("second.nvault is missing; main.nvault is used")
        return
    if second == main_bytes:
        return
    try:
        other = "it has revision %d, main.nvault has %d" % (
            parse_main(second, "second.nvault").revision, revision)
    except VaultError as problem:
        other = str(problem)
    note("second.nvault differs from main.nvault, which is used here (%s). "
         "To read the other one, give second.nvault itself" % other)


@contextlib.contextmanager
def open_source(path):
    """Gives the checked main file and the place of the objects (None: there is none)."""
    if os.path.isdir(path):
        try:
            data = read_file(os.path.join(path, "main.nvault"))
        except FileNotFoundError:
            raise VaultError("there is no main.nvault in this folder")
        try:
            main = parse_main(data, "main.nvault")
        except VaultError as problem:
            if os.path.exists(os.path.join(path, "second.nvault")):
                raise VaultError("%s; second.nvault may still be good, try that file" % problem)
            raise
        compare_second(path, data, main.revision)
        yield main, FolderObjects(os.path.join(path, "objects"))
        return
    with open(path, "rb") as file:
        # The first bytes decide, not the name: a renamed copy is still a copy.
        if file.read(8) == COPY_MAGIC:
            copy = SafeCopy(file)
            yield parse_main(copy.main_bytes, "the main file in the safe copy"), copy
            return
    objects = os.path.join(os.path.dirname(os.path.abspath(path)), "objects")
    yield (parse_main(read_file(path), "this file"),
           FolderObjects(objects) if os.path.isdir(objects) else None)


# ------------------------------------------------------------- writing files (--out)

def safe_name(text, fallback):
    """A title or file name from the vault as one harmless name in one folder.

    No slash, so it cannot lead anywhere else; no dot in front, so it is neither
    ".." nor hidden; no control signs or signs that turn the reading direction.
    """
    text = "".join("_" if c in "/\\:" or unicodedata.category(c) in ("Cc", "Cf", "Cs", "Zl", "Zp")
                   else c for c in unicodedata.normalize("NFC", text)).strip(" .")
    stem, ending = os.path.splitext(text)
    if len(ending.encode("utf-8")) > 20:
        stem, ending = text, ""
    # Disks allow 255 bytes. Some are left for a number.
    room = 200 - len(ending.encode("utf-8"))
    stem = stem.encode("utf-8")[:room].decode("utf-8", "ignore")
    return (stem + ending).strip(" .") or fallback


def make_new(folder, name, make):
    """Calls make(path) with the first free name: "a.pdf", "a 2.pdf", ...

    The disk itself says whether a name is taken, since it may treat "A" and "a"
    as the same. make must fail if something is there already.
    """
    stem, ending = os.path.splitext(name)
    number = 1
    while True:
        path = os.path.join(folder, name if number == 1 else "%s %d%s" % (stem, number, ending))
        try:
            make(path)
            return path
        except FileExistsError:
            number += 1


def write_new_file(folder, name, content):
    def make(path):
        handle = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(handle, "wb") as f:
            f.write(content)
    return make_new(folder, name, make)


def make_new_folder(folder, name):
    return make_new(folder, name, lambda path: os.mkdir(path, 0o700))


def check_out(out):
    """Before the password is asked for: only a new or empty folder, so nothing gets mixed."""
    if os.path.lexists(out):
        if os.path.islink(out) or not os.path.isdir(out) or os.listdir(out):
            raise VaultError("the folder for --out exists already and is not empty")
    elif not os.path.isdir(os.path.dirname(os.path.abspath(out))):
        raise VaultError("the folder in which --out should be made does not exist")


def write_out(out, index, load):
    """Writes index.json and one folder for each item with files.

    One damaged object harms only its own file, so the others are still written.
    The end is a failure all the same.
    """
    note("WARNING: the copies in %s are not protected. Anybody who can open the "
         "folder can read them. Delete them when you are done" % out)
    if not os.path.isdir(out):
        os.mkdir(out, 0o700)
    text = json.dumps(index, ensure_ascii=False, indent=2) + "\n"
    write_new_file(out, "index.json", text.encode("utf-8", "backslashreplace"))
    if load is None:
        return
    written, problems = 0, []
    for item in index["items"]:
        folder = None
        for file in item["files"]:
            name = safe_name(file["name"], "file")
            try:
                content = load(file["content"]["id"])
                if folder is None:
                    folder = make_new_folder(out, safe_name(item["title"], "untitled"))
                write_new_file(folder, name, content)
                written += 1
                if "words" in file:  # only for the search, so checked but not written
                    load(file["words"]["id"])
            except VaultError as problem:
                problems.append("%s: %s" % (name, problem))
    note("%d file(s) written" % written)
    if problems:
        raise VaultError("%d file(s) with damage: %s" % (len(problems), "; ".join(problems)))


# ----------------------------------------------------------------------- the program

def run(args):
    if args.out:
        check_out(args.out)
    with open_source(args.path) as (main, source):
        if args.recovery and len(main.slots) < 2:
            raise VaultError("this vault has no recovery sheet")
        index = open_index(main, read_secret(args.recovery), args.recovery)
        wanted = pointers(index)
        load = None
        if source is not None:
            source.check_list(wanted)

            def load(object_id):
                return open_object(source.read(object_id), main.vault_id, object_id,
                                   *wanted[object_id])
        elif wanted:
            note("there is no folder \"objects\" beside this file, so only the index was read")

        if args.out:
            write_out(args.out, index, load)
            return
        sums = {i: hashlib.sha256(load(i)).hexdigest() for i in wanted} if load else {}
    # Only now, when everything was right, anything goes to standard output.
    print(json.dumps({"revision": main.revision, "vault": main.vault_id.hex(),
                      "index": index, "objects": sums}))


def main(argv):
    parser = argparse.ArgumentParser(
        prog="read-vault.py", description="Reads a Novrin Vault without the app. "
        "The password is asked for or read from the first line of standard input.")
    parser.add_argument("path", nargs="?", help="folder with main.nvault, a .novrinvault "
                        "file, or a single main .nvault file")
    parser.add_argument("--recovery", action="store_true",
                        help="open with the recovery code and not with the password")
    parser.add_argument("--out", metavar="FOLDER",
                        help="write the decrypted files into this new or empty folder")
    parser.add_argument("--pure", action="store_true",
                        help="never use the module cryptography, even if it is installed")
    parser.add_argument("--selftest", action="store_true", help="check this program itself")
    args = parser.parse_args(argv)
    if args.selftest:
        return selftest()
    if args.path is None:
        parser.error("say which vault to read")
    if not args.pure:
        use_fast_cipher_if_there()
    try:
        run(args)
        return 0
    except VaultError as problem:
        note("error: %s" % problem)
        return problem.exit_code
    except (OSError, EOFError, MemoryError, KeyboardInterrupt) as problem:
        note("error: %s" % (problem or type(problem).__name__))
        return 2


# ----------------------------------------------------------------------- the self-test
# Below is also a small writer. It is only here to have something to read, and it
# uses fixed "random" bytes: never make a real vault with it.

def sample_seal(key, nonce, plain, aad):
    keys = expand_key(key)
    encrypted = counter_mode(keys, nonce, plain)
    return encrypted + gcm_tag(keys, nonce, encrypted, aad)


def sample_pack(content, multiple):
    packed = struct.pack(">Q", len(content)) + content
    return packed + bytes(-len(packed) % multiple)


def with_sum(data):
    return data + hashlib.sha256(data).digest()


VAULT_ID, VAULT_KEY = bytes(range(16)), bytes(range(100, 132))
PASSWORD = "Stra\u00dfe caf\u00e9 27"
CODE = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def sample_main(index, revision=7, kinds=(1, 2), rounds=10000, packed=None):
    if packed is None:
        packed = sample_pack(json.dumps(index).encode(), INDEX_MULTIPLE)
    start = MAIN_MAGIC + struct.pack(">I", 1) + VAULT_ID
    data = start + struct.pack(">QB", revision, len(kinds))
    for kind in kinds:
        secret = PASSWORD.encode() if kind == 1 else CODE.encode()
        salt, nonce = bytes([kind]) * 32, bytes([kind]) * 12
        slot = struct.pack(">BI", kind, rounds) + salt
        # The writer may break the limits of the rounds; it then spares itself the work.
        key = slot_key(secret, salt, rounds) if rounds == 10000 else bytes(32)
        data += slot + nonce + sample_seal(key, nonce, VAULT_KEY, start + slot)
    data += b"index nonce." + struct.pack(">Q", len(packed))
    key = hkdf_sha256(VAULT_KEY, b"", b"novrin-vault 1 index", 32)
    return with_sum(data + sample_seal(key, b"index nonce.", packed, data))


def sample_object(object_id, key, content, vault_id=VAULT_ID, packed=None):
    head = OBJECT_MAGIC + struct.pack(">I", 1) + vault_id + object_id
    packed = packed or sample_pack(content, OBJECT_MULTIPLE)
    return head + b"object nonce" + sample_seal(key, b"object nonce", packed, head)


def sample_copy(main_file, objects):
    data = COPY_MAGIC + struct.pack(">IQ", 1, len(main_file)) + main_file
    data += struct.pack(">I", len(objects))
    for object_id, content in objects:
        data += object_id + struct.pack(">Q", len(content)) + content
    return with_sum(data)


def sample_vault():
    """An index with nasty names, and its objects as {id: (key, content)}."""
    contents = {b"\x0c" * 16: b"%PDF passport", b"\x0a" * 16: b"passport",
                b"\x0b" * 16: b"", b"\x0d" * 16: b"x" * (OBJECT_MULTIPLE - 8),
                b"\x0e" * 16: b"y" * (OBJECT_MULTIPLE - 7)}
    objects = {i: (bytes([i[0] + 50]) * 32, c) for i, c in contents.items()}

    def point(first):
        key, content = objects[bytes([first]) * 16]
        return {"id": bytes([first]).hex() * 16, "key": base64.b64encode(key).decode(),
                "size": len(content)}

    def file(name, first, **more):
        return dict({"id": "%032x" % first, "name": name, "type": "other",
                     "content": point(first), "isRead": True}, **more)

    def item(title, files, **more):
        return dict({"id": "ab" * 16, "kind": "passport", "title": title, "notes": "n\u00f6te",
                     "fields": [{"id": "cd" * 16, "name": "No.", "value": "X1", "isPrivate": True}],
                     "labels": ["travel"], "isFavourite": False,
                     "codes": [{"id": "ef" * 16, "text": "one", "used": "2024-02-29"},
                               {"id": "01" * 16, "text": "two"}],
                     "files": files, "created": 1700000000, "changed": 1700000001}, **more)

    index = {"format": 1, "items": [
        item("../../escape", [file("scan.pdf", 12, words=point(10)), file("scan.pdf", 11)],
             begins="2020-01-31", expires="2030-01-31"),
        item("index.json", [file("/etc/passwd", 13), file("..", 14)], deleted=1700000002)],
        "settings": {"lockAfter": 5, "clearAfter": 30, "reminds": False, "remindDays": 30}}
    return index, objects


def check(condition, what):
    # Not `assert`, which Python can be told to leave out.
    if not condition:
        raise SystemExit("self-test FAILED: " + what)


def test_building_blocks():
    h = bytes.fromhex
    # AES-256: FIPS 197, appendix C.3
    check(encrypt_blocks(expand_key(bytes(range(32))), h("00112233445566778899aabbccddeeff"))
          == h("8ea2b7ca516745bfeafc49904b496089"), "AES-256")
    # AES-256-GCM: the test cases 13 to 16 handed in to NIST with GCM
    key = h("feffe9928665731c6d6a8f9467308308" * 2)
    nonce = h("cafebabefacedbaddecaf888")
    plain = h("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
              "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255")
    secret = h("522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
               "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad")
    aad = h("feedfacedeadbeeffeedfacedeadbeefabaddad2")
    for number, k, iv, p, c, a, tag in (
            (13, bytes(32), bytes(12), b"", b"", b"", "530f8afbc74536b9a963b4f1c4cb738b"),
            (14, bytes(32), bytes(12), bytes(16), h("cea7403d4d606b6e074ec5d3baf39d18"), b"",
             "d0d1c8a799996bf0265b98b5d48ab919"),
            (15, key, nonce, plain, secret, b"", "b094dac5d93471bdec1a502270e3cc6c"),
            (16, key, nonce, plain[:60], secret[:60], aad, "76fc6ece0f4e1768cddf8853bb2d551b")):
        check(pure_gcm_open(k, iv, c, h(tag), a) == p, "AES-256-GCM, case %d" % number)
        check(pure_gcm_open(k, iv, c, h(tag), a + b"\0") is None, "GCM with other AAD")
        check(pure_gcm_open(k, iv, c, bytes(16), a) is None, "GCM with a wrong tag")
    # HKDF-SHA256: RFC 5869, cases 1 and 3 (3 has no salt, as the vault)
    check(hkdf_sha256(b"\x0b" * 22, bytes(range(13)), bytes(range(0xF0, 0xFA)), 42) == h(
        "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"),
        "HKDF, case 1")
    check(hkdf_sha256(b"\x0b" * 22, b"", b"", 42) == h(
        "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"),
        "HKDF, case 3")
    # PBKDF2-HMAC-SHA512: the inputs of RFC 6070 with SHA-512; the first 32 bytes
    for rounds, expected in (
            (1, "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252"),
            (4096, "d197b1b33db0143e018b12f3d1d1479e6cdebdcc97c5c0f87f6902e072f457b5")):
        check(slot_key(b"password", b"salt", rounds) == h(expected), "PBKDF2")


def call(args, secret):
    """This program as from outside: exit code, standard output, standard error."""
    out, err, keyboard = io.StringIO(), io.StringIO(), sys.stdin
    sys.stdin = io.TextIOWrapper(io.BytesIO(secret.encode("utf-8") + b"\nnot this line\n"))
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = main(["--pure"] + args)
    finally:
        sys.stdin = keyboard
    return code, out.getvalue(), err.getvalue()


def test_files(folder):
    index, objects = sample_vault()
    files = {i: sample_object(i, key, content) for i, (key, content) in objects.items()}
    ordered = sorted(files.items())
    sums = {i.hex(): hashlib.sha256(content).hexdigest() for i, (_, content) in objects.items()}
    good = sample_main(index)
    vault = os.path.join(folder, "vault")
    single = os.path.join(folder, "single.nvault")
    copy = os.path.join(folder, "copy.novrinvault")

    def put(path, data):
        with open(path, "wb") as f:
            f.write(data)

    def put_vault(main_file=good, second=None, changed=None):
        shutil.rmtree(vault, ignore_errors=True)
        os.makedirs(os.path.join(vault, "objects"))
        put(os.path.join(vault, "main.nvault"), main_file)
        put(os.path.join(vault, "second.nvault"), main_file if second is None else second)
        for object_id, data in {**files, **(changed or {})}.items():
            if data is not None:
                put(os.path.join(vault, "objects", object_id.hex() + ".nvo"), data)

    def expect_good(path, what, secret=PASSWORD, options=(), all_objects=sums):
        code, out, err = call([path] + list(options), secret)
        check(code == 0, "%s: %s" % (what, err))
        check(json.loads(out) == {"revision": 7, "vault": VAULT_ID.hex(), "index": index,
                                  "objects": all_objects}, what + ": other contents")
        return err

    def expect_bad(path, what, message, wanted=2, secret=PASSWORD, options=()):
        # The message shows that the right check found it and not a later one by luck.
        code, out, err = call([path] + list(options), secret)
        check(code == wanted, "%s: exit code %d and not %d" % (what, code, wanted))
        check(out == "" and "error: " in err and message in err, "%s: %s" % (what, err))

    # The right ones, in every form
    typed_code = CODE + code_check_letters(CODE)
    put_vault()
    put(single, good)
    put(copy, sample_copy(good, ordered))
    check(expect_good(vault, "folder") == "", "a good folder gives no notes")
    expect_good(vault, "password in the other form of Unicode",
                unicodedata.normalize("NFD", PASSWORD))
    expect_good(vault, "recovery code", typed_code, ["--recovery"])
    sloppy = "-".join(typed_code[i:i + 4] for i in range(0, 36, 4)).lower()
    expect_good(vault, "recovery code as typed", " " + sloppy.replace("0", "o").replace("1", "l"),
                ["--recovery"])
    check("only the index" in expect_good(single, "single file", all_objects={}), "note")
    expect_good(copy, "safe copy")
    put_vault(second=sample_main(index, revision=8))
    check("revision 8" in expect_good(vault, "second differs"), "note about second.nvault")
    expect_bad(os.path.join(folder, "nothing"), "no such file", "No such file")

    # Wrong secrets
    expect_bad(vault, "wrong password", "password is wrong", 3, PASSWORD + " ")
    expect_bad(vault, "no password", "no password was given", 2, "")
    for what, typed in (("typing mistake", "1" + typed_code[1:]), ("36 letters", CODE),
                        ("never occurs", "U" + typed_code[1:])):
        expect_bad(vault, "recovery code", what, 3, typed, ["--recovery"])
    other = "Z" * 32
    expect_bad(vault, "another code", "code is wrong", 3,
               other + code_check_letters(other), ["--recovery"])
    put(single, sample_main(index, kinds=(1,)))
    expect_bad(single, "no recovery sheet", "no recovery sheet", 2, typed_code, ["--recovery"])

    # The main file, damaged. with_sum: whoever changes a file can also mend its checksum.
    def changed_at(data, at, value=None):
        return data[:at] + bytes([data[at] ^ 1 if value is None else value]) + data[at + 1:]

    json_bytes = json.dumps(index).encode()
    index_zeros = sample_pack(json_bytes, INDEX_MULTIPLE)

    for what, message, data in (
            ("magic", "wrong first bytes", with_sum(changed_at(good[:-32], 0))),
            ("version", "format version 2", with_sum(changed_at(good[:-32], 11, 2))),
            ("damaged version", "checksum", changed_at(good, 11, 2)),
            ("checksum", "checksum", changed_at(good, len(good) - 1)),
            ("cut off", "checksum", good[:-1]), ("very short", "checksum", good[:20]),
            ("magic only", "checksum", good[:8]),
            ("magic with sum", "cut off", with_sum(good[:8])),
            ("empty", "wrong first bytes", b""),
            ("one byte more", "checksum", good + b"\0"),
            ("one byte more with sum", "longer or shorter", with_sum(good[:-32] + b"\0")),
            ("no slot", "number of slots", with_sum(changed_at(good[:-32], 36, 0))),
            ("three slots", "number of slots", with_sum(changed_at(good[:-32], 36, 3))),
            ("cut off with sum", "cut off", with_sum(good[:60])),
            ("revision", "index was changed", with_sum(changed_at(good[:-32], 35))),
            ("index", "index was changed", with_sum(changed_at(good[:-32], len(good) - 60))),
            ("its tag", "index was changed", with_sum(changed_at(good[:-32], len(good) - 33))),
            ("other slot", "index was changed", with_sum(changed_at(good[:-32], 37 + 97 + 60))),
            ("revision 0", "revision 0", sample_main(index, revision=0)),
            ("wrong order", "wrong order", sample_main(index, kinds=(2, 1))),
            ("only a recovery slot", "wrong order", sample_main(index, kinds=(2,))),
            ("kind twice", "wrong order", sample_main(index, kinds=(1, 1))),
            ("too few rounds", "number of rounds", sample_main(index, rounds=9999)),
            ("too many rounds", "number of rounds", sample_main(index, rounds=50000001)),
            ("not a multiple", "wrong length", sample_main(None, packed=index_zeros[:-1])),
            ("empty index", "wrong length", sample_main(None, packed=b"")),
            ("zeros not zero", "packed", sample_main(None, packed=index_zeros[:-1] + b"\1")),
            ("too many zeros", "packed",
             sample_main(None, packed=index_zeros + bytes(INDEX_MULTIPLE))),
            ("packed length", "packed", sample_main(None, packed=b"\xff" * INDEX_MULTIPLE)),
            ("not JSON", "JSON", sample_main(None, packed=sample_pack(b"{", INDEX_MULTIPLE))),
            ("not UTF-8", "JSON", sample_main(None, packed=sample_pack(
                json_bytes.replace(b"travel", b"trav\xff"), INDEX_MULTIPLE))),
            ("double key", "JSON", sample_main(None, packed=sample_pack(
                b'{"format": 1, ' + json_bytes[1:], INDEX_MULTIPLE)))):
        put(single, data)
        expect_bad(single, "main file, " + what, message)
    put(single, with_sum(changed_at(good[:-32], 37 + 60)))
    expect_bad(single, "password slot changed", "password is wrong", 3)

    # The index, with one thing wrong
    def broken(change):
        wrong = json.loads(json.dumps(index))
        change(wrong)
        return sample_main(wrong)

    first = ("items", 0)
    for path, value in (
            (("format",), 2), (("more",), 1), (first + ("more",), 1), (first + ("notes",), None),
            (first + ("id",), "AB" * 16), (first + ("kind",), "car"),
            (first + ("expires",), "2030-02-30"), (first + ("created",), 1.5),
            (first + ("isFavourite",), 0), (first + ("files", 0), 5), (first + ("files",), {}),
            (first + ("files", 0, "content", "key"), "AAAA"),
            (first + ("files", 0, "content", "id"), "../" + "0" * 29),
            (first + ("files", 0, "content", "size"), 14)):
        def change(wrong):
            for step in path[:-1]:
                wrong = wrong[step]
            wrong[path[-1]] = value
        put_vault(broken(change))
        expect_bad(vault, "index, " + ".".join(map(str, path)), "index")
    put_vault(broken(lambda wrong: wrong["settings"].pop("reminds")))
    expect_bad(vault, "index, a key is missing", "reminds is missing")
    put_vault(broken(lambda wrong: wrong["items"][0]["files"][1]["content"].update(
        id=wrong["items"][0]["files"][0]["content"]["id"])))
    expect_bad(vault, "index, one object with two keys", "two different ways")

    # Object files, damaged or in the wrong place
    a, c = b"\x0a" * 16, b"\x0c" * 16
    key, content = objects[a]
    padded = sample_pack(content, OBJECT_MULTIPLE)
    for what, message, data in (
            ("missing", "is missing", None), ("swapped", "another object", files[c]),
            ("magic", "wrong first bytes", changed_at(files[a], 0)),
            ("version", "format version 2", changed_at(files[a], 11, 2)),
            ("content", "damaged", changed_at(files[a], 60)),
            ("tag", "damaged", changed_at(files[a], len(files[a]) - 1)),
            ("cut off", "wrong length", files[a][:-1]),
            ("one byte more", "wrong length", files[a] + b"\0"),
            ("only a head", "wrong length", files[a][:72]), ("empty", "first bytes", b""),
            ("other vault", "another vault", sample_object(a, key, content, vault_id=bytes(16))),
            ("other key", "damaged", sample_object(a, bytes(32), content)),
            ("other size", "another size", sample_object(a, key, content + b"!")),
            ("zeros not zero", "packed", sample_object(a, key, b"", packed=padded[:-1] + b"\1")),
            ("too many zeros", "packed",
             sample_object(a, key, b"", packed=padded + bytes(OBJECT_MULTIPLE)))):
        put_vault(changed={a: data})
        expect_bad(vault, "object, " + what, message)
    put_vault(changed={b"\x99" * 16: b"left over"})
    check("not named" in expect_good(vault, "object too many"), "note about leftovers")

    # Safe copies
    whole = sample_copy(good, ordered)
    for what, message, data in (
            ("version", "format version 2", with_sum(changed_at(whole[:-32], 11, 2))),
            ("damaged version", "checksum", changed_at(whole, 11, 2)),
            ("checksum", "checksum", changed_at(whole, 5000)),
            ("cut off", "checksum", whole[:-1]), ("only the start", "cut off", whole[:12]),
            ("magic only", "cut off", whole[:8]),
            ("magic with sum", "cut off", with_sum(whole[:8])),
            ("one byte more", "too many", with_sum(whole[:-32] + b"\0")),
            ("cut off with sum", "cut off", with_sum(whole[:-33])),
            ("main length", "cut off", with_sum(changed_at(whole[:-32], 12, 255))),
            ("one missing", "exactly the objects", sample_copy(good, ordered[1:])),
            ("one too many", "exactly the objects",
             sample_copy(good, ordered + [(b"\x99" * 16, files[a])])),
            ("wrong order", "not in order", sample_copy(good, ordered[::-1])),
            ("one double", "not in order", sample_copy(good, ordered[:1] + ordered)),
            ("object changed", "damaged",
             sample_copy(good, [(a, changed_at(files[a], 60))] + ordered[1:])),
            ("main file changed", "checksum", sample_copy(changed_at(good, 60), ordered))):
        put(copy, data)
        expect_bad(copy, "safe copy, " + what, message)

    # --out: names from the vault must not lead out of the folder
    put_vault()
    out = os.path.join(folder, "out")
    expect_bad(vault, "--out, wrong password", "password is wrong", 3, "wrong", ["--out", out])
    check(not os.path.exists(out), "a wrong password leaves no folder")
    code, printed, err = call([vault, "--out", out], PASSWORD)
    check(code == 0 and printed == "" and "not protected" in err, "--out: " + err)
    found = {}
    for place, folders, names in os.walk(out):
        check(os.stat(place).st_mode & 0o777 == 0o700, "folders are private")
        for name in names:
            path = os.path.join(place, name)
            check(os.stat(path).st_mode & 0o777 == 0o600, "files are private")
            found[os.path.relpath(path, out)] = read_file(path)
    check(json.loads(found.pop("index.json").decode("utf-8")) == index, "index.json")
    check(found == {"_.._escape/scan.pdf": b"%PDF passport", "_.._escape/scan 2.pdf": b"",
                    "index 2.json/_etc_passwd": objects[b"\x0d" * 16][1],
                    "index 2.json/file": objects[b"\x0e" * 16][1]},
          "--out wrote %s" % sorted(found))
    check(sorted(os.listdir(folder)) == ["copy.novrinvault", "out", "single.nvault", "vault"],
          "nothing was written beside the folder")
    expect_bad(vault, "--out into a used folder", "not empty", options=["--out", out])
    put_vault(changed={c: changed_at(files[c], 60)})
    rest = os.path.join(folder, "rest")
    expect_bad(vault, "--out with one damaged object", "1 file(s) with damage",
               options=["--out", rest])
    expect_bad(vault, "--out nowhere", "does not exist",
               options=["--out", os.path.join(folder, "nowhere", "out")])
    put_vault(good[:-1], second=good)
    expect_bad(vault, "main.nvault damaged", "try that file")
    expect_good(os.path.join(vault, "second.nvault"), "second.nvault itself")
    check(os.listdir(os.path.join(rest, "_.._escape")) == ["scan.pdf"], "the rest is written")


def selftest():
    test_building_blocks()
    folder = tempfile.mkdtemp(prefix="read-vault-selftest-")
    try:
        test_files(folder)
    finally:
        shutil.rmtree(folder)
    print("ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
