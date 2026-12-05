#!/bin/sh
# Pull the probe log off a jailbroken device.
#   ./pull-log.sh 192.168.1.42
#   ./pull-log.sh 192.168.1.42 root@192.168.1.42   (different ssh target)
set -eu
ip=${1:?usage: pull-log.sh <device-ip> [ssh-target]}
target=${2:-root@$ip}
# The app container path is stable per bundle id but not across reinstall.
container=$(ssh "$target" "ls -d /var/mobile/Applications/*/Documents/espn-probe.jsonl 2>/dev/null | head -1" || true)
if [ -z "$container" ]; then
    echo "espn-probe.jsonl not found. Open ScoreCenter, use it for a minute, retry." >&2
    exit 1
fi
scp "$target:$container" "../capture/espn-probe-$(date +%Y%m%d-%H%M%S).jsonl"
echo "route summary:"
scp -q "$target:$container" /tmp/espn-probe-latest.jsonl
python3 - <<'PY'
import json, collections
c = collections.Counter(); sizes = collections.Counter()
for line in open('/tmp/espn-probe-latest.jsonl'):
    try: r = json.loads(line)
    except ValueError: continue
    key = f'{r.get("m","?")} {r.get("u","?")}'
    c[key] += 1; sizes[key] = max(sizes[key], r.get('b', 0))
for k, n in c.most_common():
    print(f'  {n:>3}x  {sizes[k]:>8}b  {k}')
PY
