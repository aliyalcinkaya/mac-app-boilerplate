# Performance

## Syncing

The connectors run in Swift, inside the app. `scripts/benchmark` measures them on your Mac:

```bash
scripts/benchmark              # 100,000 rows, answers at once
scripts/benchmark 10000 150    # 10,000 rows, 150 ms for every answer
```

It starts a pretend service on this Mac that gives made-up payments, and syncs them with the real connector code. It needs no account, and no internet once `scripts/setup` has fetched DuckDB. Building it takes about a minute.

### Measured

December 2026, on an Apple silicon Mac with other work running. Each row is a payment of about 1.3 KB, 100 on each page.

| | Time and memory |
|---|---|
| 100,000 rows, answers at once | 15.6 s, 354 MB |
| 10,000 rows, 150 ms for each answer | 17.6 s, 130 MB |

The second line is closer to a real service, where nearly all the time goes into waiting for answers. The numbers cover asking, reading and writing the rows to disk, with the pretend service. For heavy work in another language, [`ShellEngine`](architecture.md#a-program-of-your-own) runs a program of yours.

### What makes a sync fast

- **Pages as large as the service allows.** Fewer answers to wait for.
- **Only what is new.** `incremental` in a connector's file. The first sync takes long, the next ones do not.
- **The service's own limits.** `limits` keeps below them. Being refused and waiting is slower.

## Large tables

Rows of connected services are in DuckDB, which stores columns together and reads only those that a query names. So `SELECT channel, sum(amount)` over a wide table is fast, and `SELECT *` is not. Records that people edit are in SQLite, which is better at single rows.

## The interface

- Keep work off the main actor. Interface modules run on it, service modules do not.
- Slow work is a `Job`: it has progress, can be stopped, and shows in the menu bar icon.
