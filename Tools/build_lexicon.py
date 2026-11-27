#!/usr/bin/env python3
"""Turn the Android open-source pinyin dictionary into the compact lookup file
the watch keyboard loads (WristAskWatch/Resources/pinyin.lex).

Source data: rawdict_utf16_65105_freq.txt from the Android Open Source Project,
packages/inputmethods/PinyinIME/jni/data (Apache License 2.0). Each line is
`word frequency flag syllable syllable …`. Download it from
https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/
and pass its path:

    python3 Tools/build_lexicon.py /path/to/rawdict_utf16_65105_freq.txt

The output is a little-endian binary file, laid out so the watch can search it
in place without parsing anything at launch. Everything is stored twice: once
by pinyin letters, and once by the keys of a nine-key pad (abc = 2 … wxyz = 9).

    "WAPY", version, entry count, syllable count, nine-key syllable count,
    seven blob sizes                                          (12 x u32)
    key starts            u32 x (entries + 1)   entries sorted by pinyin, then frequency
    word starts           u32 x (entries + 1)
    log probability       f32 x entries
    initials starts       u32 x (entries + 1)   a second ordering, by first letters
    initials entry        u32 x entries         which entry each of those rows is
    syllable starts       u32 x (syllables + 1)
    nine-key starts       u32 x (entries + 1)   a third ordering, by key digits
    nine-key entry        u32 x entries
    nine-key initials starts / entry            and a fourth, by first-letter digits
    nine-key syllable starts  u32 x (nine-key syllables + 1)
    blobs: key, word, initials, syllable, nine-key, nine-key initials, nine-key syllable
"""
import math
import os
import struct
import sys

MAGIC = b"WAPY"
VERSION = 2
RARE_CUTOFF = 50


def read_rows(path):
    text = open(path, "rb").read().decode("utf-16")
    rows = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 4:
            continue
        word, frequency, syllables = parts[0], float(parts[1]), [s.lower() for s in parts[3:]]
        if len(word) != len(syllables) or frequency <= 0:
            continue
        # Flag 1 marks characters outside the common set. The rarest of them only
        # get in the way on a screen that shows four candidates at a time.
        if parts[2] == "1" and frequency < RARE_CUTOFF:
            continue
        if not all(s.isascii() and s.isalpha() for s in syllables):
            continue
        rows.append((word, frequency, syllables))
    return rows


NINE_KEY = {letter: str(digit) for digit, letters in enumerate(
    ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"], start=2) for letter in letters}


def nine_key(letters):
    """The keys of a nine-key pad that spell these pinyin letters."""
    return "".join(NINE_KEY[letter] for letter in letters.decode("ascii")).encode("ascii")


def packed_strings(items):
    """Concatenate byte strings and return (starts, blob)."""
    starts, blob = [0], bytearray()
    for item in items:
        blob += item
        starts.append(len(blob))
    return starts, bytes(blob)


def padded(blob):
    return blob + b"\0" * (-len(blob) % 4)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    source = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    output = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        here, "..", "WristAskWatch", "Resources", "pinyin.lex")

    rows = read_rows(source)
    total = sum(frequency for _, frequency, _ in rows)

    entries = []
    for word, frequency, syllables in rows:
        key = "".join(syllables).encode("ascii")
        initials = "".join(s[0] for s in syllables).encode("ascii")
        entries.append((key, -frequency, word.encode("utf-8"), initials, math.log(frequency / total)))
    # Byte order on the key, most frequent first within the same pinyin.
    entries.sort(key=lambda e: (e[0], e[1]))

    by_initials = sorted(range(len(entries)), key=lambda i: (entries[i][3], entries[i][1]))
    syllables = sorted({s.encode("ascii") for _, _, group in rows for s in group})

    by_nine_key = sorted(range(len(entries)), key=lambda i: (nine_key(entries[i][0]), entries[i][1]))
    by_nine_initials = sorted(range(len(entries)), key=lambda i: (nine_key(entries[i][3]), entries[i][1]))
    nine_syllables = sorted({nine_key(s) for s in syllables})

    key_starts, key_blob = packed_strings(e[0] for e in entries)
    word_starts, word_blob = packed_strings(e[2] for e in entries)
    initial_starts, initial_blob = packed_strings(entries[i][3] for i in by_initials)
    syllable_starts, syllable_blob = packed_strings(syllables)
    nine_starts, nine_blob = packed_strings(nine_key(entries[i][0]) for i in by_nine_key)
    nine_initial_starts, nine_initial_blob = packed_strings(nine_key(entries[i][3]) for i in by_nine_initials)
    nine_syllable_starts, nine_syllable_blob = packed_strings(nine_syllables)
    blobs = (key_blob, word_blob, initial_blob, syllable_blob, nine_blob, nine_initial_blob, nine_syllable_blob)

    count = len(entries)
    out = bytearray()
    out += MAGIC
    out += struct.pack("<11I", VERSION, count, len(syllables), len(nine_syllables), *(len(b) for b in blobs))
    out += struct.pack(f"<{count + 1}I", *key_starts)
    out += struct.pack(f"<{count + 1}I", *word_starts)
    out += struct.pack(f"<{count}f", *(e[4] for e in entries))
    out += struct.pack(f"<{count + 1}I", *initial_starts)
    out += struct.pack(f"<{count}I", *by_initials)
    out += struct.pack(f"<{len(syllables) + 1}I", *syllable_starts)
    out += struct.pack(f"<{count + 1}I", *nine_starts)
    out += struct.pack(f"<{count}I", *by_nine_key)
    out += struct.pack(f"<{count + 1}I", *nine_initial_starts)
    out += struct.pack(f"<{count}I", *by_nine_initials)
    out += struct.pack(f"<{len(nine_syllables) + 1}I", *nine_syllable_starts)
    for blob in blobs:
        out += padded(blob)

    os.makedirs(os.path.dirname(output), exist_ok=True)
    with open(output, "wb") as handle:
        handle.write(out)
    print(f"{count} entries, {len(syllables)} syllables, {len(out) / 1024:.0f} KB -> {os.path.normpath(output)}")


if __name__ == "__main__":
    main()
