# 5. Hot-row contention: clearing account vs summary posting

**Goal:** see what happens when every payment updates the same row (the bank's ACH settlement or clearing account), and how summary posting fixes it.

**Time:** 10 minutes. **Needs:** cluster up. Independent of the other experiments.

## The two strategies

Every ACH credit is a double entry: credit the customer, debit the clearing account.

- **A. Per-payment** (`sql/05/per-payment.sql`): each transaction inserts a journal row, updates the customer, **and updates clearing account 0**. Every concurrent transaction fights over one row on one tablet leader.
- **B. Summary posting** (`sql/05/summary-entry.sql` + `sql/05-summary-post.sql`): each transaction inserts a journal row and updates the customer only. A separate step later sums the unposted entries and applies **one** update to the clearing account. Real core-banking systems do this per batch or per file.

## Run

```bash
scripts/hot-row.sh            # 16 clients, 30 s each
scripts/hot-row.sh 32 30      # more clients
scripts/hot-row.sh 4,8,16,32,64 30   # sweep: find the knee
```

It uses `ysql_bench` (pgbench, shipped in the image), resetting the schema before each strategy.

## Results from a test run (16 clients, 20 s, 4 vCPU)

| strategy | TPS | avg latency | failed |
|---|---|---|---|
| A. per-payment clearing update | **~30** | ~525 ms | 0 |
| B. customer side only | **~418** | ~38 ms | 0 |

Then summary posting printed `net_should_be_zero = 0` and `unposted = 0`: the books balance.

In A, `ysql_bench -r` shows nearly all the latency on the `UPDATE accounts ... WHERE account_id = 0` line. Transactions queue on that row's lock (wait-on-conflict). More clients make A *worse* per transaction and don't raise TPS. B scales with clients until the CPU is busy.

## Things to try

- `scripts/hot-row.sh 64 30` and compare how A and B change.
- Every run appends a row to `results/hot-row.csv` (`run_at,experiment,clients,seconds,tps,latency_ms,failed`, experiment is A or B; set `CSV=path` to change it). Open it in a spreadsheet and plot TPS and latency against clients for A and B. Where does B's TPS curve flatten while latency keeps climbing?
- In A, watch http://localhost:9000/rpcz (on whichever node leads the `accounts` tablet holding key 0) while it runs.
- Switch the isolation level. The cluster runs with `yb_enable_read_committed_isolation=true`, so the default is Read Committed. Add `SET default_transaction_isolation = 'repeatable read';` or `'serializable'` at the top of `sql/05/per-payment.sql` and look at the failed-transactions line.
- A middle ground: shard the clearing account into 16 sub-accounts (`account_id = 0 .. 15`, pick `pid % 16`) and sum them for the balance.

## NACHA mapping

A 1M-entry file posted with per-payment clearing updates at 30 TPS takes **9+ hours** and misses every ACH cutoff. With summary posting, the clearing account gets one update per batch (or file), and throughput is bounded by customer-account updates, which spread across all tablets.
