# Leader Failover Lab

**Simulating the failover scenarios from Martin Kleppmann's
*Designing Data-Intensive Applications* (Chapter 5)**

Uses PostgreSQL 16 with streaming replication inside Docker containers.

---

## Quick Start

```bash
# 1. Make scripts executable
chmod +x init-leader.sh init-follower.sh simulate.sh

# 2. Start the cluster (1 leader + 2 followers)
docker compose up -d

# 3. Wait ~15 seconds for followers to clone the leader, then run:
docker compose logs -f    # watch until you see "database system is ready"

# 4. Run the interactive simulation
./simulate.sh

# 5. Cleanup
docker compose down -v
```

---

## What It Demonstrates

| Phase | Kleppmann Concept | What Happens |
|-------|-------------------|-------------|
| 0 | Leader-based replication | Verify 1 leader + 2 read-only followers |
| 1 | Writes go to leader only | Followers reject writes, replicate reads |
| 2 | Unreplicated writes | Pause replication, write to leader → data only exists on leader |
| 3 | Leader crash | `docker stop pg-leader` — followers lose connection |
| 4 | Failover & data loss | Promote follower1 → it's missing the unreplicated writes |
| 5 | Split brain | Restart old leader → **two leaders** accept conflicting writes |
| 6 | Fencing (STONITH) | Kill old leader permanently to resolve split brain |

---

## Architecture

```
            ┌─────────────┐
   Writes → │  pg-leader   │ :5432
            │  (primary)   │
            └──────┬───────┘
                   │ WAL streaming
          ┌────────┴────────┐
          │                 │
   ┌──────▼──────┐   ┌─────▼───────┐
   │ pg-follower1 │   │ pg-follower2 │
   │   :5433      │   │   :5434      │
   │  (standby)   │   │  (standby)   │
   └──────────────┘   └──────────────┘
        Reads ←             Reads ←
```

---

## Manual Exploration

You can also explore these scenarios manually:

```bash
# Connect to leader
docker exec -it pg-leader psql -U replicator -d appdb

# Connect to followers
docker exec -it pg-follower1 psql -U replicator -d appdb
docker exec -it pg-follower2 psql -U replicator -d appdb

# Check replication status on leader
SELECT * FROM pg_stat_replication;

# Check replication status on follower
SELECT * FROM pg_stat_wal_receiver;

# Check if node is leader (f) or follower (t)
SELECT pg_is_in_recovery();

# Manually promote a follower
docker exec pg-follower1 pg_ctl promote -D /var/lib/postgresql/data

# Simulate network partition (disconnect a follower)
docker network disconnect failover-lab_pgnet pg-follower2

# Reconnect it
docker network connect failover-lab_pgnet pg-follower2
```

---

## Requirements

- Docker & Docker Compose
- ~500MB disk space
- No other services on ports 5432-5434
