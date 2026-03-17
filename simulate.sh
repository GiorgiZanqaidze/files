#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════
#  Failover Lab — Simulating Kleppmann Ch.5 Leader Failover Scenarios
#  Uses: Docker, PostgreSQL 16 with streaming replication
# ═══════════════════════════════════════════════════════════════════════

set -e
BOLD='\033[1m'
DIM='\033[2m'
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

psql_leader()   { docker exec pg-leader   psql -U replicator -d appdb -c "$1" 2>/dev/null; }
psql_follower1(){ docker exec pg-follower1 psql -U replicator -d appdb -c "$1" 2>/dev/null; }
psql_follower2(){ docker exec pg-follower2 psql -U replicator -d appdb -c "$1" 2>/dev/null; }

divider() {
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}${CYAN}  $1${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
}

step() {
    echo -e "${YELLOW}▸ $1${NC}"
}

pause() {
    echo ""
    echo -e "${DIM}  Press ENTER to continue...${NC}"
    read -r
}

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 0 — Verify the Cluster"
# ─────────────────────────────────────────────────────────────────────

step "Checking leader status..."
psql_leader "SELECT pg_is_in_recovery();"
echo -e "${GREEN}  ↑ 'f' = this node is the leader (not in recovery)${NC}"

step "Checking follower1 status..."
psql_follower1 "SELECT pg_is_in_recovery();"
echo -e "${GREEN}  ↑ 't' = this node is a follower (in recovery / read-only)${NC}"

step "Checking follower2 status..."
psql_follower2 "SELECT pg_is_in_recovery();"

step "Verifying data replication — all 3 nodes should show the same rows:"
echo -e "${DIM}  Leader:${NC}"
psql_leader "SELECT * FROM users;"
echo -e "${DIM}  Follower1:${NC}"
psql_follower1 "SELECT * FROM users;"

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 1 — Normal Replication (Writes go to leader only)"
# ─────────────────────────────────────────────────────────────────────

step "Writing new data to the LEADER..."
psql_leader "INSERT INTO users (name) VALUES ('dave'), ('eve');"

sleep 2

step "Reading from FOLLOWER1 (should see the new rows)..."
psql_follower1 "SELECT * FROM users;"

step "Trying to write to a FOLLOWER (this should FAIL — read-only)..."
psql_follower1 "INSERT INTO users (name) VALUES ('SHOULD_FAIL');" 2>&1 || true
echo -e "${GREEN}  ↑ Expected error: cannot execute INSERT in a read-only transaction${NC}"

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 2 — Simulate Unreplicated Writes (Data Loss on Failover)"
# ─────────────────────────────────────────────────────────────────────

echo -e "${DIM}  Kleppmann: 'If asynchronous replication is used, the new leader"
echo -e "  may not have received all the writes from the old leader before it failed.'"
echo -e "  We'll simulate this by pausing replication, writing, then killing the leader.${NC}"
echo ""

step "Pausing WAL replay on follower1 (simulates replication lag)..."
psql_follower1 "SELECT pg_wal_replay_pause();"

step "Writing data to leader that WON'T reach the follower..."
psql_leader "INSERT INTO users (name) VALUES ('SECRET_WRITE_1'), ('SECRET_WRITE_2');"

step "Leader state (has the new writes):"
psql_leader "SELECT * FROM users ORDER BY id;"

step "Follower1 state (paused — missing the writes):"
psql_follower1 "SELECT * FROM users ORDER BY id;"

echo ""
echo -e "${RED}  ⚠ Notice: follower1 is BEHIND the leader. If we promote it now,${NC}"
echo -e "${RED}    SECRET_WRITE_1 and SECRET_WRITE_2 will be LOST — exactly the${NC}"
echo -e "${RED}    scenario Kleppmann warns about.${NC}"

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 3 — Kill the Leader"
# ─────────────────────────────────────────────────────────────────────

step "Stopping the leader container (simulating crash)..."
docker stop pg-leader
echo -e "${RED}  💀 Leader is DOWN${NC}"

step "Follower1 can no longer reach the leader:"
psql_follower1 "SELECT status, conninfo FROM pg_stat_wal_receiver;" 2>&1 || true

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 4 — Promote Follower1 to New Leader"
# ─────────────────────────────────────────────────────────────────────

echo -e "${DIM}  Kleppmann describes 3 steps: detect failure, choose new leader,"
echo -e "  reconfigure the system. We'll do this manually.${NC}"
echo ""

step "Step 1: Detect failure (we know it's down — in production, use a timeout)"
step "Step 2: Choose follower1 as new leader"
step "Step 3: Promote follower1..."

docker exec pg-follower1 bash -c "pg_ctl promote -D /var/lib/postgresql/data"
sleep 3

step "Verify: follower1 is now a LEADER (not in recovery):"
psql_follower1 "SELECT pg_is_in_recovery();"
echo -e "${GREEN}  ↑ 'f' = promoted successfully! This is the new leader.${NC}"

step "The new leader can accept WRITES now:"
psql_follower1 "INSERT INTO users (name) VALUES ('frank_post_failover');"
psql_follower1 "SELECT * FROM users ORDER BY id;"

echo ""
echo -e "${RED}  ⚠ DATA LOSS: SECRET_WRITE_1 and SECRET_WRITE_2 are gone forever.${NC}"
echo -e "${RED}    The old leader had writes that never replicated.${NC}"
echo -e "${RED}    This is exactly Kleppmann's warning about async replication failover.${NC}"

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 5 — Split Brain (Both Nodes Think They're Leader)"
# ─────────────────────────────────────────────────────────────────────

echo -e "${DIM}  Kleppmann: 'Two nodes both believe that they are the leader."
echo -e "  This situation is called split brain.'${NC}"
echo ""

step "Restarting the OLD leader (it still thinks it's the primary)..."
docker start pg-leader
sleep 5

step "Old leader status:"
psql_leader "SELECT pg_is_in_recovery();"
echo -e "${RED}  ↑ 'f' = old leader ALSO thinks it's a leader → SPLIT BRAIN!${NC}"

step "New leader (promoted follower1) status:"
psql_follower1 "SELECT pg_is_in_recovery();"
echo -e "${RED}  ↑ 'f' = also a leader → two leaders exist simultaneously!${NC}"

step "Writing to OLD leader..."
psql_leader "INSERT INTO users (name) VALUES ('written_to_OLD_leader');" 2>&1 || true

step "Writing to NEW leader..."
psql_follower1 "INSERT INTO users (name) VALUES ('written_to_NEW_leader');"

echo ""
step "OLD leader data:"
psql_leader "SELECT * FROM users ORDER BY id;"
step "NEW leader data:"
psql_follower1 "SELECT * FROM users ORDER BY id;"

echo ""
echo -e "${RED}  ⚠ SPLIT BRAIN: Both nodes accept writes independently.${NC}"
echo -e "${RED}    The datasets are DIVERGING — this is the dangerous scenario${NC}"
echo -e "${RED}    Kleppmann describes. Without conflict resolution, data is lost/corrupted.${NC}"

pause

# ─────────────────────────────────────────────────────────────────────
divider "PHASE 6 — Resolution: Fence the Old Leader (STONITH)"
# ─────────────────────────────────────────────────────────────────────

echo -e "${DIM}  Kleppmann mentions 'fencing' or STONITH (Shoot The Other Node"
echo -e "  In The Head) as a safety mechanism.${NC}"
echo ""

step "Killing the old leader permanently (fencing)..."
docker stop pg-leader
docker rm pg-leader
echo -e "${GREEN}  ✅ Old leader has been fenced — only one leader remains.${NC}"

step "Cluster state after resolution:"
psql_follower1 "SELECT pg_is_in_recovery();"
psql_follower1 "SELECT * FROM users ORDER BY id;"

echo ""
divider "LAB COMPLETE"
echo -e "  Scenarios demonstrated from Kleppmann Ch.5:"
echo -e "  ${GREEN}✓${NC} Single-leader replication with read-only followers"
echo -e "  ${GREEN}✓${NC} Replication lag and unreplicated writes"
echo -e "  ${GREEN}✓${NC} Leader failure and manual failover / promotion"
echo -e "  ${GREEN}✓${NC} Data loss from async replication on failover"
echo -e "  ${GREEN}✓${NC} Split brain (two leaders accepting writes)"
echo -e "  ${GREEN}✓${NC} Fencing / STONITH to resolve split brain"
echo ""
echo -e "  Cleanup: ${DIM}docker compose down -v${NC}"
echo ""
