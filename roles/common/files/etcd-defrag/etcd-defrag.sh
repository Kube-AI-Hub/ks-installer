#!/bin/bash
# Copyright 2026 Kube AI Hub.
#
# Defragments the etcd backend when it has accumulated enough free space to be
# worth the pause.
#
# etcd compacts automatically but never defrags: compaction marks old revisions
# deleted inside the bbolt file, and only a defrag rewrites the file and gives
# that space back. Without this the file grows to its high-water mark and stays
# there, so a cluster that once wrote a burst of events keeps a database that is
# mostly holes - and the quota is consumed by space nothing is using.
#
# The defrag is not free: etcd serves no writes while the file is rewritten, one
# to two seconds on a database this size. That is why it is conditional rather
# than scheduled unconditionally - a database that is already compact is left
# alone, and the run only reports.
#
# Usage: etcd-defrag.sh [--force]
#   --force   defrag regardless of the fragmentation ratio
set -euo pipefail

# etcd runs as a host process here, not a pod, so the client certificates are
# the ones kubeadm wrote for the host.
ETCDCTL="${ETCDCTL:-/usr/local/bin/etcdctl}"
ENDPOINTS="${ETCD_ENDPOINTS:-https://127.0.0.1:2379}"
CACERT="${ETCD_CACERT:-/etc/kubernetes/pki/etcd/ca.crt}"
CERT="${ETCD_CERT:-/etc/kubernetes/pki/etcd/client.crt}"
KEY="${ETCD_KEY:-/etc/kubernetes/pki/etcd/client.key}"

# Fragmentation below this is not worth a write pause. The backend is a bbolt
# file that grows in power-of-two steps, so a database that is being written
# normally always carries some free pages; 40% is high enough to mean a burst
# left debris behind rather than ordinary churn.
THRESHOLD_PERCENT="${ETCD_DEFRAG_THRESHOLD_PERCENT:-40}"

FORCE=false
if [ "${1:-}" = "--force" ]; then
  FORCE=true
fi

# jq is not installed on these hosts, so the status is parsed with python3,
# which the base image does carry.
etcdctl_() {
  "$ETCDCTL" --endpoints="$ENDPOINTS" \
    --cacert="$CACERT" --cert="$CERT" --key="$KEY" "$@"
}

# Reads dbSize and dbSizeInUse out of `endpoint status --write-out=json` and
# prints "dbSize dbSizeInUse", both in bytes.
read_sizes() {
  python3 -c '
import json, sys
status = json.load(sys.stdin)[0]["Status"]
print(status["dbSize"], status["dbSizeInUse"])
'
}

human() {
  numfmt --to=iec "$1" 2>/dev/null || echo "${1}B"
}

# A failed defrag is worse than a skipped one: the file is rewritten in place,
# so running it against an unhealthy member or a full disk can leave the
# database unusable. Refuse rather than try.
if ! etcdctl_ endpoint health >/dev/null 2>&1; then
  echo "etcd is not healthy at $ENDPOINTS; refusing to defrag" >&2
  exit 1
fi

# An alarm means etcd is already in a degraded state (no space, corrupt
# membership); rewriting the file then is the wrong move.
if etcdctl_ alarm list 2>/dev/null | grep -q .; then
  echo "etcd has an active alarm; resolve it before defragmenting" >&2
  etcdctl_ alarm list >&2 || true
  exit 1
fi

read -r db_size db_in_use <<<"$(etcdctl_ endpoint status --write-out=json | read_sizes)"

if [ "${db_size:-0}" -le 0 ]; then
  echo "could not read the database size from etcd" >&2
  exit 1
fi

fragmented=$((db_size - db_in_use))
percent=$((fragmented * 100 / db_size))

echo "etcd db: $(human "$db_size") allocated, $(human "$db_in_use") in use," \
     "$(human "$fragmented") fragmented (${percent}%)"

if [ "$FORCE" = false ] && [ "$percent" -lt "$THRESHOLD_PERCENT" ]; then
  echo "below the ${THRESHOLD_PERCENT}% threshold; nothing to do"
  exit 0
fi

echo "defragmenting (this pauses writes for a second or two)"
etcdctl_ defrag --command-timeout=300s

read -r after_size after_in_use <<<"$(etcdctl_ endpoint status --write-out=json | read_sizes)"
echo "etcd db: $(human "$after_size") allocated, $(human "$after_in_use") in use" \
     "(released $(human "$((db_size - after_size))"))"
