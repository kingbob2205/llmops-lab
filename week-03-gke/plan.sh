#!/usr/bin/env bash
# Free check: init, fmt, validate and plan. Creates no cloud resources.
# Output is saved to logs/plan.log with the IP masked (the repo is public).
set -uo pipefail
cd "$(dirname "$0")"
mkdir -p logs
mask() { sed -E 's#[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/32#<my-ip>/32#g'; }
{
  echo "### 1/4 terraform init"
  ./tf.sh init -input=false -no-color || exit 1
  echo; echo "### 2/4 terraform fmt -check"
  ./tf.sh fmt -check -diff -no-color && echo "fmt: OK"
  echo; echo "### 3/4 terraform validate"
  ./tf.sh validate -no-color || exit 1
  echo; echo "### 4/4 terraform plan (free: creates nothing)"
  ./tf.sh plan -input=false -no-color -out=lab.tfplan
  echo "plan exit code: $?"
} 2>&1 | mask | tee logs/plan.log
