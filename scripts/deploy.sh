#!/usr/bin/env bash
# Deploys the MolnLab private cloud. Runs on fe01 (the Ansible/Terraform control node).
#
#   deploy.sh [all|ansible|terraform]
#
# On the first run it generates the lab passwords in ~/.molnlab/secrets.env.
# They are reused on later runs, so the deploy can be repeated safely.
set -euo pipefail

STEP="${1:-all}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="$HOME/.molnlab"
SECRETS_ENV="$STATE_DIR/secrets.env"
SECRETS_YML="$STATE_DIR/secrets.yml"

case "$STEP" in
  all | ansible | terraform) ;;
  *) echo "Usage: $0 [all|ansible|terraform]" >&2; exit 2 ;;
esac

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

if [[ ! -f "$SECRETS_ENV" ]]; then
  log "Generating lab passwords in $SECRETS_ENV"
  (
    umask 077
    {
      echo "ONE_ADMIN_PASSWORD=$(openssl rand -hex 16)"
      echo "CEPH_DASHBOARD_PASSWORD=$(openssl rand -hex 16)"
      echo "CEPH_LIBVIRT_SECRET_UUID=$(cat /proc/sys/kernel/random/uuid)"
    } > "$SECRETS_ENV"
  )
fi
# shellcheck source=/dev/null
source "$SECRETS_ENV"

(
  umask 077
  cat > "$SECRETS_YML" <<EOF
one_admin_password: "$ONE_ADMIN_PASSWORD"
ceph_dashboard_password: "$CEPH_DASHBOARD_PASSWORD"
ceph_libvirt_secret_uuid: "$CEPH_LIBVIRT_SECRET_UUID"
EOF
)

if ! command -v ansible-playbook > /dev/null; then
  log "Installing Ansible"
  sudo apt-get update -q
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q ansible
fi

if [[ "$STEP" == all || "$STEP" == ansible ]]; then
  log "Ansible: OS, Ceph, OpenNebula"
  cd "$REPO_DIR/ansible"
  ansible-playbook site.yml -e "@$SECRETS_YML"
fi

if [[ "$STEP" == all || "$STEP" == terraform ]]; then
  log "Terraform: groups, users, network, image, templates"
  cd "$REPO_DIR/terraform"
  export TF_VAR_one_admin_password="$ONE_ADMIN_PASSWORD"
  terraform init -input=false -reconfigure -backend-config="path=$STATE_DIR/terraform.tfstate"
  terraform apply -input=false -auto-approve
fi

log "Done"
cat <<EOF
Sunstone (self-service portal): http://10.10.0.10:2616/fireedge/sunstone
  oneadmin password:    grep ONE_ADMIN_PASSWORD ~/.molnlab/secrets.env
  researcher accounts:  cd ~/molnlab/terraform && terraform output -json researcher_logins
Ceph dashboard:         https://10.10.0.11:8443  (user admin)
  password:             grep CEPH_DASHBOARD_PASSWORD ~/.molnlab/secrets.env
EOF
