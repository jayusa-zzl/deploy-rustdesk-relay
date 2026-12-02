#!/usr/bin/env bash
set -euo pipefail

fail() { printf '%s\n' "$*" >&2; exit 1; }
dir=/opt/rustdesk-server
image=rustdesk/rustdesk-server:latest
case "${1:-}" in
  --help) echo 'Usage: bash deploy.sh [--verify]'; exit 0 ;;
  ''|--verify) ;;
  *) fail "Unknown option: $1" ;;
esac
(( EUID == 0 )) || fail 'Run as root or with sudo.'
exec 9>/run/lock/rustdesk-relay-deploy.lock
flock -n 9 || fail 'Another RustDesk deployment is running.'
export DOCKER_HOST=unix:///var/run/docker.sock
unset DOCKER_CONTEXT
command -v ss >/dev/null || fail 'Install iproute2 (RPM: iproute) for socket verification.'
umask 077
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

verify() {
  local name port pub
  cd "$dir"
  docker compose -f compose.yml ps
  for name in hbbs hbbr; do
    test "$(docker inspect -f '{{.State.Running}}' "$name")" = true || fail "$name is down"
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$name")" = "$dir" || fail "$name belongs to another project"
  done
  for port in 21115 21116 21117 21118 21119; do
    timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$port" || fail "TCP $port failed locally"
    echo "TCP $port local OK"
  done
  test -n "$(ss -H -lun 'sport = :21116')" || fail 'UDP 21116 listener missing'
  echo 'UDP 21116 listening'
  pub=$(cat data/id_ed25519.pub)
  [[ "$pub" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail 'Invalid public key format'
  printf 'RUSTDESK_PUBLIC_KEY=%s\n' "$pub"
}
if [[ "${1:-}" == --verify ]]; then verify; exit; fi

# A private data directory may represent an older deployment. Preserve its identity.
if [[ -e "$dir/data/id_ed25519" || -e "$dir/data/id_ed25519.pub" ]]; then
  [[ -s "$dir/data/id_ed25519" && -s "$dir/data/id_ed25519.pub" ]] || fail 'Incomplete key pair: inspect and recover before starting.'
elif [[ -d "$dir/data" && -n "$(ls -A "$dir/data")" ]]; then
  fail 'Existing data without a key pair: check its backup before starting.'
fi

source /etc/os-release
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  case "$ID" in
    ubuntu|debian)
      apt-get update
      apt-get install -y ca-certificates curl gnupg
      source_url="https://download.docker.com/linux/$ID"
      curl -fsSL "$source_url/gpg" -o "$work/docker.asc"
      key=$(gpg --batch --show-keys --with-colons "$work/docker.asc" | awk -F: '$1=="fpr"&&!seen++{print $10}')
      [[ "$key" == 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ]] || fail 'Unexpected Docker signing key'
      chmod 755 "$work"
      chmod 644 "$work/docker.asc"
      # Use an isolated source list for Docker packages alongside already cached distro indexes.
      printf 'deb [arch=%s signed-by=%s/docker.asc] %s %s stable\n' "$(dpkg --print-architecture)" "$work" "$source_url" "${VERSION_CODENAME:?}" > "$work/docker.list"
      mkdir "$work/sources"
      for file in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -f "$file" ]] && ln -s "$file" "$work/sources/"
      done
      if ! grep -qs "download.docker.com/linux/$ID" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; then
        ln -s "$work/docker.list" "$work/sources/rustdesk-docker.list"
      fi
      apt_args=(-o "Dir::Etc::sourceparts=$work/sources")
      apt-get "${apt_args[@]}" update
      apt-get "${apt_args[@]}" -y --no-remove install docker-ce docker-ce-cli containerd.io docker-compose-plugin
      ;;
    centos|rhel|rocky|almalinux)
      command -v curl >/dev/null && command -v gpg >/dev/null || dnf -y install curl gnupg2
      repo=centos
      [[ "$ID" == centos ]] || repo=rhel
      base="https://download.docker.com/linux/$repo"
      rel="${VERSION_ID%%.*}/$(uname -m)/stable"
      if ! curl -fsSL --connect-timeout 6 --max-time 15 "$base/$rel/repodata/repomd.xml" -o /dev/null; then
        base="https://mirrors.aliyun.com/docker-ce/linux/$repo"
      fi
      curl -fsSL "$base/gpg" -o "$work/docker.key"
      key=$(gpg --batch --show-keys --with-colons "$work/docker.key" | awk -F: '$1=="fpr"&&!seen++{print $10}')
      [[ "$key" == 060A61C51B558A7F742B77AAC52FEB6B621E9F35 ]] || fail 'Unexpected Docker RPM signing key'
      dnf -y --repofrompath="rustdesk-docker,$base/$rel" --setopt=rustdesk-docker.gpgcheck=1 --setopt="rustdesk-docker.gpgkey=file://$work/docker.key" install docker-ce docker-ce-cli containerd.io docker-compose-plugin
      ;;
    *) fail "Install Docker Engine and the Compose plugin for $ID, then retry." ;;
  esac
fi
systemctl enable --now docker
docker info >/dev/null
if [[ -e "$dir/compose.yml" ]]; then
  [[ -f "$dir/compose.yml" ]] || fail 'Unexpected compose path'
fi
owned=0
for name in hbbs hbbr; do
  if docker container inspect "$name" >/dev/null 2>&1; then
    owner=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$name")
    [[ "$owner" == "$dir" ]] || fail "Container $name belongs to another deployment"
    owned=$((owned+1))
  fi
done
if [[ $owned == 0 && -n "$(ss -H -lntu | awk '$5 ~ /:2111[5-9]$/')" ]]; then fail 'RustDesk ports occupied: inspect before continuing'; fi
install -d -m 0755 "$dir"
cd "$dir"
curl -fsSL --retry 2 --max-time 60 https://rustdesk.com/oss.yml -o "$work/compose.yml"
docker compose -f "$work/compose.yml" config -q
if [[ -e compose.yml ]]; then
  cmp -s compose.yml "$work/compose.yml" || fail 'Existing Compose differs from upstream; inspect diff before proceeding.'
else
  install -m 0644 "$work/compose.yml" compose.yml
fi
if ! docker image inspect "$image" >/dev/null 2>&1; then
  if ! timeout 90 docker pull "$image"; then
    docker pull "ghcr.io/$image"
    docker tag "ghcr.io/$image" "$image"
  fi
fi
docker compose -f compose.yml up -d --pull never --no-recreate
for i in {1..30}; do
  if [[ -s data/id_ed25519.pub && -n "$(ss -H -lun 'sport = :21116')" ]]; then break; fi
  sleep 1
done
verify
