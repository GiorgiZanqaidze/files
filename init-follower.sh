#!/bin/bash
set -e

HOSTNAME=$(hostname)

# Determine which replication slot to use
if [ "$HOSTNAME" = "pg-follower1" ]; then
    SLOT="follower1_slot"
else
    SLOT="follower2_slot"
fi

echo "🔄 [$HOSTNAME] Waiting for leader to be fully ready..."
until pg_isready -h pg-leader -U replicator; do
    sleep 2
done

# Extra wait to ensure replication slots exist
sleep 5

echo "🔄 [$HOSTNAME] Cloning data from leader via pg_basebackup..."
rm -rf /var/lib/postgresql/data/*
pg_basebackup \
    -h pg-leader \
    -U replicator \
    -D /var/lib/postgresql/data \
    -S "$SLOT" \
    -X stream \
    -R \
    -P

# -R flag creates standby.signal and writes primary_conninfo to postgresql.auto.conf

# ── Append follower-specific settings ──
cat >> /var/lib/postgresql/data/postgresql.conf <<EOF

# Follower settings
hot_standby = on
primary_slot_name = '$SLOT'
EOF

echo "✅ [$HOSTNAME] Starting as read-only follower (standby)..."
chown -R postgres:postgres /var/lib/postgresql/data
exec gosu postgres postgres -D /var/lib/postgresql/data
