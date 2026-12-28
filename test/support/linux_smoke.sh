#!/usr/bin/env bash
# This job owns an entire disposable GitHub-hosted VM. Never target a real VPS.
set -euo pipefail
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted && ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]] || exit 1
[[ $(id -un) == runner && -d /run/systemd/system ]] || exit 1
unset VPS_USER VPS_HOST
workspace=$PWD
work=$(mktemp -d "$RUNNER_TEMP/vps-deploy.XXXXXXXX")
cd "$work"
umask 077

sudo mkdir -p /run/sshd
ssh-keygen -q -t ed25519 -N '' -f "$work/host"
ssh-keygen -q -t ed25519 -N '' -f "$work/client"
cat > sshd_config <<EOF
ListenAddress 127.0.0.1
Port 22341
HostKey $work/host
PidFile $work/sshd.pid
AuthorizedKeysFile $work/client.pub
AllowUsers runner
UsePAM yes
PasswordAuthentication no
KbdInteractiveAuthentication no
SetEnv PATH="$PATH"
EOF
sudo /usr/sbin/sshd -f "$work/sshd_config"
mkdir -p "$HOME/.ssh"
cat >> "$HOME/.ssh/config" <<EOF

Host smoke-local
  HostName 127.0.0.1
  Port 22341
  IdentityFile $work/client
  StrictHostKeyChecking accept-new
EOF
ssh runner@smoke-local elixir -v

sudo systemctl start postgresql
password=$(openssl rand -hex 24)
sudo -u postgres psql -c "CREATE ROLE deploy_probe LOGIN PASSWORD '$password'"
sudo -u postgres psql -c "CREATE DATABASE deploy_probe OWNER deploy_probe"
mix archive.install hex phx_new --force
printf 'n\n' | mix phx.new deploy_probe
cd deploy_probe
sed -i "/defp deps do/{n;a\\      {:vps_deploy, path: \"$workspace\", only: :dev},
}" mix.exs
mix deps.get
mix phx.gen.release
mix phx.gen.schema Probe probes label:string
secret=$(mix phx.gen.secret)
cp config/config.exs "$work/original.exs"

for port in 4111 4112; do
  dest="$work/site-$port"
  mkdir "$dest"
  cat > "$dest/.env" <<EOF
PHX_SERVER=true
PORT=$port
DATABASE_URL=ecto://deploy_probe:$password@127.0.0.1/deploy_probe
SECRET_KEY_BASE=$secret
EOF
  cp "$work/original.exs" config/config.exs
  cat >> config/config.exs <<EOF

config :vps_deploy,
  app_name: "deploy_probe",
  service_name: "deploy-probe-$port",
  vps_user: "runner",
  vps_host: "smoke-local",
  deploy_dir: "$dest",
  health_path: "/",
  lock: :required
EOF
  printf 'y\n' | mix deploy.setup --ssh-user runner --unit --enable
  mix deploy.check
  mix deploy --dry-run
  test ! -e "$dest/mix.exs"
  mix deploy --force
  mix deploy.restart
  mix deploy.status
  test -f "$dest/.env"
done
mix deploy --force
sudo -u postgres psql -d deploy_probe -c "SELECT count(*) FROM probes"
curl -fsS http://127.0.0.1:4111/ >/dev/null
curl -fsS http://127.0.0.1:4112/ >/dev/null
