#!/usr/bin/env bash
# Wrapper for the week 3 terraform.
# Passes my current IP as authorized_cidr at runtime, so it is never saved in any file (the repo is public).
# Usage: ./tf.sh init | ./tf.sh plan | ./tf.sh apply | ./tf.sh destroy
set -euo pipefail
cd "$(dirname "$0")/terraform"
ip=$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')
export TF_VAR_authorized_cidr="${ip}/32"
exec terraform "$@"
