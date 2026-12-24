#!/usr/bin/env python3
"""Replay a copied /kcraft replay export from a file or stdin. No WoW or SavedVariables access."""
import argparse
from collections import Counter
from pathlib import Path
import sys

CODES = set("""START QUOTE CONFIRM BID BUY VENDOR DECLARE BEGIN INPUT CRAFT OFFER CREATED POST
CANCEL_REQUEST CANCEL PICKUP SOLD EXPIRED CANCELLED ERROR FAILED BAD_QUOTE CONFLICT OVERLAP
STALE UNSUPPORTED BAD_INVOICE AMBIGUOUS NO_POST DEPOSIT RETURN_CONFLICT GAP RANK""".split())
LIMIT = 65536


def number(s, optional=False):
    if optional and s == "-":
        return None
    if not s.isascii() or not s.isdigit() or len(s) > 16 or int(s) > 2**53 - 1:
        raise ValueError("invalid number")
    return int(s)


def replay(raw):
    if len(raw) > LIMIT:
        raise ValueError("too large")
    lines = raw.decode("ascii").splitlines()
    if not lines or not lines[0].startswith("KC1 "):
        raise ValueError("expected KC1 header")
    _, count, dropped = lines[0].split()
    count, dropped = number(count), number(dropped)
    if count != len(lines) - 1 or count > 192:
        raise ValueError("incomplete window")
    output = [f"KC1 | {count} events, {dropped} dropped | amounts in copper | X outside, D KwikCraft, U unknown"]
    if dropped:
        output.append("Partial window: earlier events no longer retained.")
    prev, start, sec = None, None, 0
    posts, casts, amounts = {}, {}, Counter()
    excluded, sold, proceeds, cost, lost, unlinked = 0, 0, 0, 0, 0, 0
    for line in lines[1:]:
        fields = line.split()
        if len(fields) != 13:
            raise ValueError("field count")
        seq, t = map(number, fields[:2])
        code, lane, house = fields[2:5]
        if code not in CODES or lane not in {"X", "D", "U"} or house not in {"F", "B", "-"}:
            raise ValueError("invalid code")
        if (prev is not None and seq != prev + 1) or seq == 0 or t < sec:
            raise ValueError("sequence or clock discontinuity")
        prev, start, sec = seq, start or seq, t
        item, n, money, paid, partial, fee, ref, manual = [number(v, True) for v in fields[5:]]
        if manual not in {0, 1} or (ref is not None and ref >= seq) or (paid is not None and partial is not None):
            raise ValueError("invalid evidence")
        if code in {"BEGIN", "BUY", "INPUT", "CRAFT", "POST", "SOLD", "EXPIRED", "CANCELLED", "CANCEL"}:
            if not item or not n:
                raise ValueError("missing item or quantity")
        labels = [f"{seq:03d} +{t}s {lane}/{house} {code}"]
        for key, val in zip(("item", "qty", "amount", "cost", "partial", "fee", "ref"),
                            (item, n, money, paid, partial, fee, ref)):
            if val is not None:
                labels.append(f"{key}={val}")
        if manual:
            labels.append("declared")
        if code == "BEGIN":
            casts[seq] = item
        elif code in {"INPUT", "CRAFT"} and ref is not None and ref >= start:
            if ref not in casts:
                raise ValueError("broken craft reference")
            if code == "INPUT":
                amounts[ref] += paid or partial or 0
            elif casts[ref] != item or amounts.pop(ref, 0) != (paid or partial or 0):
                raise ValueError("input/output cost mismatch")
        elif code == "POST":
            if not money:
                raise ValueError("missing ask")
            posts[seq] = [item, house, n, paid, fee, False, False]
        elif code in {"SOLD", "EXPIRED", "CANCELLED", "CANCEL"}:
            if ref is None or ref < start:
                labels.append("[post outside recording]")
                unlinked += 1
            else:
                if ref not in posts:
                    raise ValueError("broken listing reference")
                listing = posts[ref]
                product, venue, left, basis, deposit, cancelled, rest = listing
                # The client also reports a cancellation for listings that went on to sell, in part or in full.
                possible = code in {"CANCELLED", "SOLD"}
                if item != product or venue != house or n > left or (cancelled and not possible):
                    raise ValueError("listing mismatch")
                if code == "CANCEL":
                    listing[5] = True
                else:
                    if fee is None or deposit is None:
                        raise ValueError("deposit mismatch")
                    if code != "SOLD" and n != left:
                        # Part of the stack sold first and its invoice comes later.
                        if rest or fee != int(deposit / left * n):
                            raise ValueError("short return")
                        listing[6] = True
                    elif not rest and (fee > deposit or (n == left and fee != deposit)):
                        raise ValueError("deposit mismatch")
                    if basis is not None:
                        # Mirror the Lua client's integer allocation, including final residue.
                        share = basis if n == left else int(basis / left * n)
                        if paid != share:
                            raise ValueError("basis mismatch")
                        listing[3] -= share
                    elif paid is not None:
                        raise ValueError("unpriced stock gained a cost")
                    listing[2] -= n
                    listing[4] = max(0, deposit - fee)
                    labels.append(f"[remaining={left-n}]")
            if code == "SOLD":
                if not money:
                    raise ValueError("missing proceeds")
                if paid is None:
                    excluded += n
                else:
                    sold += n
                    proceeds += money
                    cost += paid
            elif code != "CANCEL":
                if fee is None:
                    raise ValueError("missing deposit")
                lost += fee
        output.append(" ".join(labels))
    output.append(f"Costed sold={sold} cost={cost} proceeds={proceeds} lost={lost} net={proceeds-cost-lost}")
    output.append(f"Unpriced sold={excluded} open={sum(p[2] for p in posts.values())} outside-window={unlinked}")
    return "\n".join(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", nargs="?", type=Path)
    args = parser.parse_args()
    try:
        if args.file:
            with args.file.open("rb") as stream:
                raw = stream.read(LIMIT + 1)
        else:
            raw = sys.stdin.buffer.read(LIMIT + 1)
        result = replay(raw)
    except (OSError, ValueError):
        parser.exit(2, "Invalid or inconsistent trace. Copy the entire KC1 export, not a save file.\n")
    print(result)


if __name__ == "__main__":
    main()
