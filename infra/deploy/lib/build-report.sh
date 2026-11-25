#!/usr/bin/env bash
# One line about an image build, from its log (BuildKit's plain progress): how
# many steps came from the cache, and the slowest ones. Deploys spent ~4 min
# building images even for commits that changed nothing in them (2026-11-10);
# this shows where the time goes, in the deploy's own log.
log=${1:?usage: build-report.sh <build log>}
if ! grep -qE '^#[0-9]+ ' "$log"; then
  echo "    not built with BuildKit: no cache between builds"
  exit 0
fi
cached=$(grep -cE '^#[0-9]+ CACHED$' "$log" || true)
# "#7 [build 5/8] RUN pnpm install …" names step 7; "#7 DONE 85.2s" times it.
slowest=$(awk '
  /^#[0-9]+ \[/ { id = $1; $1 = ""; name[id] = substr($0, 2, 70) }
  /^#[0-9]+ DONE [0-9.]+s$/ { t = $3; sub(/s$/, "", t); if (t >= 1 && name[$1] != "") print t "s " name[$1] }
' "$log" | sort -rn | head -3 | paste -sd ';' -)
echo "    from cache: ${cached:-0} steps; slowest: ${slowest:-none over 1 s}"
