#!/bin/bash
set -e

# ── Configure leader for streaming replication ──
cat >> "$PGDATA/postgresql.conf" <<EOF

# Replication settings
wal_level = replica
max_wal_senders = 5
max_replication_slots = 5
hot_standby = on
synchronous_commit = on

# Make failover scenarios more visible
log_connections = on
log_disconnections = on
log_replication_commands = on
EOF

# ── Allow replication connections from any node in the Docker network ──
cat >> "$PGDATA/pg_hba.conf" <<EOF
host replication replicator 0.0.0.0/0 md5
host all         replicator 0.0.0.0/0 md5
EOF

# ── Create replication slots (prevents WAL cleanup before followers catch up) ──
psql -U replicator -d appdb <<SQL
CREATE TABLE users (
    id   SERIAL PRIMARY KEY,
    name TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT now()
);

INSERT INTO users (name) VALUES ('alice'), ('bob'), ('charlie');

-- Replication slots guarantee followers won't miss WAL segments
SELECT pg_create_physical_replication_slot('follower1_slot');
SELECT pg_create_physical_replication_slot('follower2_slot');
SQL

echo "✅ Leader initialized with replication enabled"
