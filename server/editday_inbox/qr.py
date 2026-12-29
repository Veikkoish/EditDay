"""A QR code for the terminal, from ISO/IEC 18004: bytes, error correction M, versions 1 to 10. Enough for an address and a code."""

# Version: codewords for error correction in each block, then (blocks, data codewords) groups.
BLOCKS = {1: (10, [(1, 16)]), 2: (16, [(1, 28)]), 3: (26, [(1, 44)]), 4: (18, [(2, 32)]), 5: (24, [(2, 43)]), 6: (16, [(4, 27)]),
          7: (18, [(4, 31)]), 8: (22, [(2, 38), (2, 39)]), 9: (22, [(3, 36), (2, 37)]), 10: (26, [(4, 43), (1, 44)])}
ALIGNMENT = {1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42], 9: [6, 26, 46], 10: [6, 28, 50]}
MASKS = [lambda r, c: (r + c) % 2, lambda r, c: r % 2, lambda r, c: c % 3, lambda r, c: (r + c) % 3, lambda r, c: (r // 2 + c // 3) % 2,
         lambda r, c: r * c % 2 + r * c % 3, lambda r, c: (r * c % 2 + r * c % 3) % 2, lambda r, c: ((r + c) % 2 + r * c % 3) % 2]

EXP, LOG = [0] * 512, [0] * 256
value = 1
for power in range(255):
    EXP[power] = EXP[power + 255] = value
    LOG[value] = power
    value = value << 1 ^ (0x11D if value & 0x80 else 0)


def correction(data, count):
    generator = [1]
    for power in range(count):
        longer = generator + [0]
        for i, factor in enumerate(generator):
            if factor:
                longer[i + 1] ^= EXP[LOG[factor] + power]
        generator = longer
    rest = list(data) + [0] * count
    for i in range(len(data)):
        lead = rest[i]
        if lead:
            for j, factor in enumerate(generator):
                rest[i + j] ^= EXP[LOG[factor] + LOG[lead]]
    return rest[len(data):]


def remainder(number, generator, bits):
    rest = number << bits
    while rest.bit_length() > bits:
        rest ^= generator << rest.bit_length() - bits - 1
    return number << bits | rest


def codewords(data):
    for version, (extra, groups) in BLOCKS.items():
        room = sum(blocks * size for blocks, size in groups)
        header = f"0100{len(data):0{8 if version < 10 else 16}b}"
        if len(header) + 8 * len(data) <= 8 * room:
            break
    else:
        raise ValueError("too long for a QR code")
    bits = header + "".join(f"{byte:08b}" for byte in data)
    bits += "0" * min(4, 8 * room - len(bits))
    bits += "0" * (-len(bits) % 8)
    words = [int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)]
    words += [(0xEC, 0x11)[i % 2] for i in range(room - len(words))]
    blocks, start = [], 0
    for count, size in groups:
        for _ in range(count):
            blocks.append(words[start:start + size])
            start += size
    checks = [correction(block, extra) for block in blocks]
    mixed = [block[i] for i in range(max(map(len, blocks))) for block in blocks if i < len(block)]
    return version, mixed + [check[i] for i in range(extra) for check in checks]


def penalty(grid):
    size, total = len(grid), 0
    for lines in (grid, list(zip(*grid))):
        for line in lines:
            text = "".join("1" if dark else "0" for dark in line)
            run = 1
            for a, b in zip(text, text[1:] + "x"):
                if a == b:
                    run += 1
                else:
                    total += run - 2 if run >= 5 else 0
                    run = 1
            total += 40 * sum(text.startswith(p, i) for i in range(size) for p in ("10111010000", "00001011101"))
    total += 3 * sum(grid[r][c] == grid[r][c + 1] == grid[r + 1][c] == grid[r + 1][c + 1] for r in range(size - 1) for c in range(size - 1))
    dark = sum(map(sum, grid)) * 100 / size ** 2
    return total + 10 * int(abs(dark - 50) // 5)


def matrix(text):
    """Rows of True (dark) and False."""
    version, words = codewords(text.encode())
    size = 17 + 4 * version
    grid = [[None] * size for _ in range(size)]

    def square(row, column, reach, dark):
        for r in range(-reach, reach + 1):
            for c in range(-reach, reach + 1):
                if 0 <= row + r < size and 0 <= column + c < size:
                    grid[row + r][column + c] = dark(max(abs(r), abs(c)))

    for row, column in ((3, 3), (3, size - 4), (size - 4, 3)):
        square(row, column, 4, lambda ring: ring in (0, 1, 3))
    places = ALIGNMENT[version]
    for row in places:
        for column in places:
            if (row, column) not in ((6, 6), (6, places[-1]), (places[-1], 6)):
                square(row, column, 2, lambda ring: ring != 1)
    for i in range(8, size - 8):
        grid[6][i] = grid[i][6] = i % 2 == 0
    if version >= 7:
        bits = remainder(version, 0x1F25, 12)
        for i in range(18):
            grid[i // 3][size - 11 + i % 3] = grid[size - 11 + i % 3][i // 3] = bool(bits >> i & 1)

    def note(grid, mask):
        bits = remainder(mask, 0x537, 10) ^ 0x5412  # 00 is level M
        first = [(8, c) for c in (0, 1, 2, 3, 4, 5, 7, 8)] + [(r, 8) for r in (7, 5, 4, 3, 2, 1, 0)]
        second = [(size - 1 - i, 8) for i in range(7)] + [(8, size - 8 + i) for i in range(8)]
        for i in range(15):
            for row, column in (first[i], second[i]):
                grid[row][column] = bool(bits >> 14 - i & 1)
        grid[size - 8][8] = True

    note(grid, 0)
    free = []
    column = size - 1
    up = True
    while column > 0:
        if column == 6:
            column -= 1
        for row in (range(size - 1, -1, -1) if up else range(size)):
            free += [(row, c) for c in (column, column - 1) if grid[row][c] is None]
        column -= 2
        up = not up
    bits = "".join(f"{word:08b}" for word in words).ljust(len(free), "0")
    best = None
    for mask, rule in enumerate(MASKS):
        tried = [list(row) for row in grid]
        for (row, column), bit in zip(free, bits):
            tried[row][column] = (bit == "1") != (rule(row, column) == 0)
        note(tried, mask)
        score = penalty(tried)
        if best is None or score < best[0]:
            best = (score, tried)
    return best[1]


def terminal(text):
    """Two rows in one line of text, black on white whatever the terminal's colors are."""
    grid = matrix(text)
    wide = len(grid) + 8
    rows = [[False] * wide] * 4 + [[False] * 4 + row + [False] * 4 for row in grid] + [[False] * wide] * 4
    if len(rows) % 2:
        rows.append([False] * wide)
    marks = {(False, False): " ", (True, False): "\u2580", (False, True): "\u2584", (True, True): "\u2588"}
    return "\n".join("\x1b[30;107m" + "".join(marks[pair] for pair in zip(rows[i], rows[i + 1])) + "\x1b[0m" for i in range(0, len(rows), 2))
