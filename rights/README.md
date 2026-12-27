![Game Dumper](../.github/banner.svg)

# Private review for a creator-owned Studio save

Copy the [example inventory](inventory.example.csv) outside Git. Replace both examples with your own asset labels, credits, licence terms and references to private permission records. Exclude credentials, account data and asset files.

Mark an entry `approved` only when you have permission to redistribute it for the intended use. Keep uncertain items under `review` and out of distribution.

## Keep a record of every backup

Write down a project label, the evidence that you are allowed to keep it, the save date, the source revision and the permitted uses. Permission to edit a place may exclude redistribution of third-party assets.

Keep originals in protected storage and the inspection worksheet somewhere else, with references to agreements only. When evidence is missing, ask the rights holder before you distribute anything.

## Check the inventory

From the repository root, use Python 3 to check your private copy and run the synthetic tests.

```sh
python rights/check.py "/path/to/private.csv"
python -m unittest rights.test_check
```

The tests use made-up data. That they pass says nothing about your own list.

The checker reports record numbers and decisions. Exit 0 means every entry is marked approved with evidence fields filled in. Exit 1 requires review. Exit 2 means the inventory is invalid. Compare it with the project independently to catch omissions and verify actual rights.

## Restore rehearsal

Use only your own authorised local Studio save. Keep this record outside Git.

1. Record project label ___, revision ___, original save date ___, licence inventory revision ___ and reviewer/date ___.
2. Duplicate the saved place file in a separate private folder. Open only this duplicate with Studio. Keep it unpublished. Do not run scripts, connect to live services or overwrite the original.
3. Compare the Explorer tree and visible content to the expected dependency list. Record missing or unverifiable items, even if the place opens.
4. Close without publishing. Record original unchanged ___, live place untouched ___, outcome ___, follow-up owner ___ and next review date ___. Any unresolved dependency leaves the rehearsal incomplete.

| Expected dependency | Expected revision | Observed in duplicate | Missing or unresolved | Follow-up |
|---|---|---|---|---|
| | | | | |
