#!/usr/bin/env bash
# Ships the committed code to the VM and (re)deploys it. Run from your Mac.
#
#   First time (VM just created):   ./ship.sh ubuntu@<vm public ip>
#     needs, only for that run:     terraform apply -var bootstrap_ssh_cidr=<your ip>/32
#   Every time after:               ./ship.sh autodeploy-vm      (SSH over the tunnel)
#   On a 1 OCPU / 6 GB VM:          SMALL=1 ./ship.sh …          (docker-compose.small.yml)
#   From CI (no .env.prod there):   ENV_ON_VM=1 ./ship.sh autodeploy-vm
#     reuses the copy the last ship from the Mac left at /opt/autodeploy/.env.prod,
#     so production secrets never have to be stored in GitHub.
#
# Idempotent: each step checks before it acts. Only committed files are sent
# (git archive), so local env files and keys never leave the Mac except
# .env.prod, which goes to the VM with mode 600.
set -euo pipefail
target=${1:?usage: ship.sh <ssh target>}
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
envfile="$here/.env.prod"
[ "${ENV_ON_VM:-}" = 1 ] || [ -f "$envfile" ] || { echo "missing $envfile" >&2; exit 1; }
if [ -n "$(git -C "$root" status --porcelain --untracked-files=no -- apps packages infra/deploy infra/sandbox)" ]; then
  echo "Uncommitted changes in apps/packages/infra; ship deploys HEAD only. Commit first." >&2
  exit 1
fi
tag=$(git -C "$root" rev-parse --short=12 HEAD)
dir=/opt/autodeploy
tmp=$(mktemp -d)
chmod 700 "$tmp"
trap 'rm -rf "$tmp"' EXIT

# ---- talking to the VM ----
# The connection (GitHub's runner or the Mac → Cloudflare → the VM) can drop
# for a moment. ssh exits 255 when the connection itself fails; any other code
# is the command's own. Only 255 is retried, and every step is safe to repeat.
# Commands that send data read it from a file, so a retry can send it again.
# Names this run's long steps on the VM (lib/remote.sh, on_vm).
# shellcheck disable=SC2034
RUN_ID="$(date +%s)-$$"
# shellcheck source=lib/remote.sh
source "$here/lib/remote.sh"

if [ "${ENV_ON_VM:-}" = 1 ]; then
  env_value() { remote "sudo grep '^$1=' $dir/.env.prod | cut -d= -f2"; }
  remote "sudo test -f $dir/.env.prod" || { echo "no $dir/.env.prod on the VM: ship once from the Mac first" >&2; exit 1; }
else
  env_value() { grep "^$1=" "$envfile" | cut -d= -f2; }
fi
owner=$(env_value GHCR_OWNER)
domain=$(env_value PLATFORM_DOMAIN)
step() { printf '\n▸ %s\n' "$*"; }

step "waiting for first-boot setup (Docker + gVisor)"
remote 'cloud-init status --wait >/dev/null 2>&1 || true; command -v docker >/dev/null && sudo docker info --format "{{.Runtimes}}" | grep -q runsc' ||
  { echo "Docker/gVisor missing: check 'sudo cat /var/log/cloud-init-output.log' on the VM" >&2; exit 1; }

step "SSH: keys only, no root"
remote 'sudo tee /etc/ssh/sshd_config.d/99-autodeploy.conf >/dev/null <<EOF
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
sudo systemctl reload ssh 2>/dev/null || sudo systemctl reload sshd'

step "Cloudflare Tunnel connector (systemd)"
if remote 'systemctl is-active --quiet cloudflared'; then
  echo "already running"
elif [ "${ENV_ON_VM:-}" = 1 ]; then
  echo "cloudflared is not running on the VM; ship from the Mac to install it" >&2
  exit 1
else
  remote 'curl -fsSL -o /tmp/cloudflared.deb https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64.deb && sudo dpkg -i /tmp/cloudflared.deb >/dev/null'
  # The token goes as input, never on a command line or in shell history.
  grep '^CLOUDFLARE_TUNNEL_TOKEN=' "$envfile" | cut -d= -f2- | tr -d '\n' >"$tmp/tunnel-token"
  remote_in "$tmp/tunnel-token" 'sudo cloudflared service install "$(cat)" >/dev/null 2>&1 && systemctl is-active cloudflared'
fi

step "tools: age (backups), unattended security updates"
remote 'command -v age >/dev/null || { sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq age unattended-upgrades >/dev/null; }'

step "source @ $tag"
git -C "$root" archive --format=tar -o "$tmp/src.tar" HEAD
remote_in "$tmp/src.tar" "sudo rm -rf $dir/src.new && sudo mkdir -p $dir/src.new && sudo tar -x -C $dir/src.new && sudo rm -rf $dir/src && sudo mv $dir/src.new $dir/src"

step ".env.prod (mode 600)"
gid=$(remote "getent group docker | cut -d: -f3")
if [ "${ENV_ON_VM:-}" = 1 ]; then
  remote "sudo sed -e 's/^DOCKER_GID=.*/DOCKER_GID=$gid/' -e 's/^IMAGE_TAG=.*/IMAGE_TAG=$tag/' $dir/.env.prod |
    sudo install -m 600 /dev/stdin $dir/src/infra/deploy/.env.prod"
else
  # Also kept outside src/ (replaced each ship) for ENV_ON_VM=1 ships from CI.
  sed -e "s/^DOCKER_GID=.*/DOCKER_GID=$gid/" -e "s/^IMAGE_TAG=.*/IMAGE_TAG=$tag/" "$envfile" >"$tmp/env.prod"
  remote_in "$tmp/env.prod" "sudo install -m 600 /dev/stdin $dir/src/infra/deploy/.env.prod && sudo install -m 600 $dir/src/infra/deploy/.env.prod $dir/.env.prod"
fi

step "runtime bundles dir (SSR)"
remote "sudo mkdir -p /var/lib/autodeploy/runtimes && sudo chown 1000:1000 /var/lib/autodeploy/runtimes"

# The long steps below run on the VM by themselves (on_vm, lib/remote.sh), so a
# dropped connection only pauses the watching, never the work.
step "sandbox images (rebuilt when infra/sandbox changes; first run ~10 min)"
sandbox_tree=$(git -C "$root" rev-parse HEAD:infra/sandbox)
cat >"$tmp/sandbox.sh" <<EOF
if [ "\$(cat /var/lib/autodeploy/sandbox-tree 2>/dev/null)" = '$sandbox_tree' ] &&
  docker image inspect autodeploy-build:node24 autodeploy-validator:latest >/dev/null 2>&1; then
  echo '  up to date'
else
  bash $dir/src/infra/sandbox/build-images.sh && echo '$sandbox_tree' >/var/lib/autodeploy/sandbox-tree
fi
EOF
on_vm sandbox "$tmp/sandbox.sh"

step "app images @ $tag (built on the VM; no registry needed)"
cat >"$tmp/images.sh" <<EOF
cd $dir/src
for spec in api:apps/api/Dockerfile:. worker:apps/worker/Dockerfile:. egress:infra/sandbox/egress/Dockerfile:infra/sandbox/egress; do
  IFS=: read -r name file ctx <<<"\$spec"
  # Its own log, a new file each ship (not /tmp: an older /tmp/build-*.log left
  # by the login user can't be written by root there, fs.protected_regular).
  log=$ON_VM_LOGS/build-\$name-$tag-$RUN_ID.log
  start=\$(date +%s)
  docker build --progress=plain -f "\$file" -t ghcr.io/$owner/autodeploy-\$name:$tag "\$ctx" >"\$log" 2>&1 ||
    { echo "✗ \$name image failed:"; tail -40 "\$log"; exit 1; }
  echo "  built \$name in \$(( \$(date +%s) - start )) s"
  bash $dir/src/infra/deploy/lib/build-report.sh "\$log" || true
done
EOF
on_vm images "$tmp/images.sh"

step "CPU split: sites and builds at most 90% of the CPUs, sites alone 75%"
# systemd slices (cgroup v2), sized from the VM's CPU count. The platform and
# the VM itself always keep 10%; builds always keep what sites can't take.
# The capacity test (2026-10-24) saw a build go from 71 s to 676 s with sites busy.
cat >"$tmp/cpu-split.sh" <<'EOF'
set -e
n=$(nproc)
changed=0
unit() { # unit <name> <[Slice] lines>: written only when it changed
  local want
  want=$(printf '[Unit]\nDescription=AutoDeploy %s\n\n[Slice]\n%s\n' "$1" "$2")
  if [ "$(cat "/etc/systemd/system/$1" 2>/dev/null)" != "$want" ]; then
    printf '%s\n' "$want" >"/etc/systemd/system/$1"
    changed=1
  fi
}
unit autodeploy.slice "CPUQuota=$((n * 90))%"
unit autodeploy-sites.slice "CPUQuota=$((n * 75))%"
unit autodeploy-builds.slice "CPUWeight=50"
[ "$changed" = 0 ] || systemctl daemon-reload
systemctl start autodeploy.slice autodeploy-sites.slice autodeploy-builds.slice
echo "  sites ≤ $((n * 75))%, sites + builds ≤ $((n * 90))% of $n CPUs (100% = one CPU)"
# Does a gVisor container really land in the sites slice? If not, the gateway
# starts sites without it (as before) and logs that it did.
id=$(docker run -d --rm --runtime=runsc --network none --cgroup-parent autodeploy-sites.slice \
  autodeploy-build:node24 sleep 20 2>&1) || { echo "  ✗ a gVisor container could not start in the sites slice: $id"; exit 0; }
sleep 2
if ls /sys/fs/cgroup/autodeploy.slice/autodeploy-sites.slice/ 2>/dev/null | grep -q "$id"; then
  echo "  ✓ gVisor containers run inside the sites slice"
else
  echo "  ✗ the test container started, but not inside the sites slice: the split won't apply to sites"
fi
docker rm -f "$id" >/dev/null 2>&1 || true
EOF
on_vm cpu-split "$tmp/cpu-split.sh"

step "deploy (rolling)"
cat >"$tmp/deploy.sh" <<EOF
cd $dir/src/infra/deploy && IMAGE_TAG=$tag SKIP_PULL=1 SMALL=${SMALL:-} bash deploy.sh
EOF
on_vm deploy "$tmp/deploy.sh"

step "nightly encrypted backup (03:30 UTC)"
remote "echo '30 3 * * * root bash $dir/src/infra/backup/backup.sh >> /var/log/autodeploy-backup.log 2>&1' | sudo tee /etc/cron.d/autodeploy-backup >/dev/null"

step "health through Cloudflare"
for _ in $(seq 1 20); do
  if curl -fsS --max-time 10 "https://api.$domain/healthz"; then echo; break; fi
  sleep 5
done

step "prune images older than the last 3 deploys, and step logs older than 2 weeks"
remote "sudo find $ON_VM_LOGS -type f -mtime +14 -delete 2>/dev/null; sudo docker image prune -f >/dev/null; for r in api worker egress; do sudo docker images ghcr.io/$owner/autodeploy-\$r --format '{{.Tag}}' | tail -n +4 | xargs -r -I{} sudo docker rmi ghcr.io/$owner/autodeploy-\$r:{} >/dev/null 2>&1 || true; done"

echo
echo "✓ shipped $tag to $domain"
if [[ "$target" == *@[0-9]* ]]; then
  echo "Next: close the bootstrap SSH rule:  (cd infra/terraform && terraform apply)"
  echo "      then use:  ./ship.sh autodeploy-vm"
fi
