"""Offline completeness check for a manually reviewed rights inventory."""
import argparse
import csv
from pathlib import Path

FIELDS = ("asset_ref", "creator", "licence", "permission_record", "redistribution")
UNKNOWN = {"", "unknown", "unsure", "tbd", "pending", "n/a", "none", "?", "-", "review"}


def review(stream):
    rows = csv.DictReader(stream, strict=True)
    if rows.fieldnames != list(FIELDS):
        raise ValueError("Use the headings from inventory.example.csv")
    records = {}
    for number, row in enumerate(rows, 2):
        if None in row or None in row.values():
            raise ValueError("Wrong column count")
        ref = row["asset_ref"].strip().casefold()
        if ref in records:
            raise ValueError("Duplicate asset reference")
        complete = all(row[k].strip().casefold() not in UNKNOWN for k in FIELDS[:-1])
        records[ref] = (number, complete and row["redistribution"].strip().casefold() == "approved")
    if not records:
        raise ValueError("Empty inventory")
    return list(records.values())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inventory", type=Path)
    args = parser.parse_args()
    try:
        with args.inventory.open(encoding="utf-8-sig", newline="") as stream:
            records = review(stream)
    except (OSError, ValueError, csv.Error):
        parser.exit(2, "Unreadable or invalid inventory. Check headings, rows and unique references.\n")
    for number, ready in records:
        print("Record", number, "marked approved" if ready else "requires review")
    raise SystemExit(int(any(not ready for _, ready in records)))
