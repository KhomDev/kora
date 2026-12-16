#!/usr/bin/env bash
set -u -o pipefail

KORA=${KORA_BIN:-target/debug/kora}
DEPLOY=${DEPLOY_BIN:-target/debug/kora-deploy}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAIL=0

check() { # label expected_rc actual_rc
  if [ "$2" -eq "$3" ]; then
    echo "R3PROBE RESULT $1 OK rc=$3"
  else
    echo "R3PROBE RESULT $1 UNEXPECTED rc=$3 expected=$2"
    FAIL=1
  fi
}

mkcfg() {
  local out=$1 extra_validation=${2:-} extra_kora=${3:-}
  {
    echo '[validation]'
    echo 'max_allowed_lamports = 1000000'
    echo 'max_signatures = 2'
    echo 'allowed_programs = ["11111111111111111111111111111111"]'
    echo 'allowed_tokens = []'
    echo 'allowed_spl_paid_tokens = []'
    echo 'disallowed_accounts = []'
    echo 'price_source = "Mock"'
    [ -n "$extra_validation" ] && printf '%s\n' "$extra_validation"
    echo
    echo '[validation.price]'
    echo 'type = "free"'
    echo
    echo '[kora]'
    echo 'rate_limit = 100'
    [ -n "$extra_kora" ] && printf '\n%s\n' "$extra_kora"
  } > "$out"
}

run_probe() { # label expected_rc cfg args...
  local label=$1 exp=$2 cfg=$3; shift 3
  local out rc
  out=$("$KORA" --config "$cfg" "$@" 2>&1); rc=$?
  echo "--- $label"
  printf '%s\n' "$out"
  check "$label" "$exp" "$rc"
}

echo "== versions"
"$KORA" --version

mkcfg "$TMP/good.toml"
out=$("$KORA" --config "$TMP/good.toml" config validate 2>&1); rc=$?
echo "--- P1 good.toml config validate"
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then
  echo "R3PROBE SETUP FAIL good.toml rc=$rc"
  exit 1
fi
echo "R3PROBE SETUP OK good.toml"

echo "== P2 example configs"
run_probe P2-starkraft-example 0 examples/starkraft/kora.toml config validate
run_probe P2-pq-example 0 examples/pq-key-registry/kora.toml config validate

echo "== P3 partial policy sections"
mkcfg "$TMP/token2022-partial.toml" $'[validation.token_2022]\nblocked_mint_extensions = ["transfer_hook"]'
run_probe P3-token-2022-partial 0 "$TMP/token2022-partial.toml" config validate

mkcfg "$TMP/nonce-partial.toml" $'[validation.fee_payer_policy.system.nonce]\nallow_advance = true'
run_probe P3-nonce-partial 0 "$TMP/nonce-partial.toml" config validate

mkcfg "$TMP/spl-token-partial.toml" $'[validation.fee_payer_policy.spl_token]\nallow_transfer = true'
run_probe P3-spl-token-partial 0 "$TMP/spl-token-partial.toml" config validate

echo "== P4 sponsor_only_programs"
mkcfg "$TMP/sponsor-all.toml" 'sponsor_only_programs = "All"'
run_probe P4-sponsor-all 0 "$TMP/sponsor-all.toml" config validate

mkcfg "$TMP/sponsor-bad.toml" 'sponsor_only_programs = ["not-a-pubkey"]'
run_probe P4-sponsor-bad 1 "$TMP/sponsor-bad.toml" config validate

mkcfg "$TMP/sponsor-overlap.toml" 'sponsor_only_programs = ["11111111111111111111111111111111"]'
run_probe P4-sponsor-overlap 0 "$TMP/sponsor-overlap.toml" config validate

mkcfg "$TMP/sponsor-unknown.toml" 'sponsor_only = []'
run_probe P4-sponsor-unknown-key 1 "$TMP/sponsor-unknown.toml" config validate

cat > "$TMP/sponsor-empty-allowed.toml" <<'EOF'
[validation]
max_allowed_lamports = 1000000
max_signatures = 2
allowed_programs = []
sponsor_only_programs = "All"
allowed_tokens = []
allowed_spl_paid_tokens = []
disallowed_accounts = []
price_source = "Mock"

[validation.price]
type = "free"

[kora]
rate_limit = 100
EOF
run_probe P4-sponsor-empty-allowed 0 "$TMP/sponsor-empty-allowed.toml" config validate

echo "== P5 kora.rpc_failover config"
mkcfg "$TMP/failover-partial.toml" '' $'[kora.rpc_failover]\nattempt_timeout_seconds = 4'
run_probe P5-failover-partial 0 "$TMP/failover-partial.toml" config validate

mkcfg "$TMP/failover-zero.toml" '' $'[kora.rpc_failover]\nattempt_timeout_seconds = 0\nrequest_timeout_seconds = 0\nfailure_threshold = 0\ncooldown_seconds = 0'
run_probe P5-failover-zero 1 "$TMP/failover-zero.toml" config validate

mkcfg "$TMP/failover-order.toml" '' $'[kora.rpc_failover]\nattempt_timeout_seconds = 20\nrequest_timeout_seconds = 10'
run_probe P5-failover-timeout-order 1 "$TMP/failover-order.toml" config validate

mkcfg "$TMP/failover-unknown.toml" '' $'[kora.rpc_failover]\nendpoints = ["http://127.0.0.1:8899"]'
run_probe P5-failover-unknown-key 1 "$TMP/failover-unknown.toml" config validate

echo "== P6 endpoint list validation"
run_probe P6-validate-bad-url 0 "$TMP/good.toml" --rpc-url not-a-url config validate
run_probe P6-validate-empty-url 0 "$TMP/good.toml" --rpc-url "" config validate
run_probe P6-validate-dup-url 0 "$TMP/good.toml" --rpc-url "http://127.0.0.1:1,http://127.0.0.1:1" config validate
run_probe P6-validate-rpc-bad-url 1 "$TMP/good.toml" --rpc-url not-a-url config validate-with-rpc
run_probe P6-validate-rpc-bad-second 1 "$TMP/good.toml" --rpc-url "http://127.0.0.1:1,not-a-url" config validate-with-rpc
run_probe P6-rpc-start-bad-url 1 "$TMP/good.toml" --rpc-url "ftp://127.0.0.1:1" rpc start --no-load-signer

out=$(RPC_URL="not-a-url" "$KORA" --config "$TMP/good.toml" config validate-with-rpc 2>&1); rc=$?
echo "--- P6-env-rpc-url-bad"
printf '%s\n' "$out"
check P6-env-rpc-url-bad 1 "$rc"

echo "== P7 failover status classification"
python3 verify-r3/failover_probe.py "$KORA" "$TMP/good.toml"
if [ $? -ne 0 ]; then FAIL=1; fi

echo "== P8 kora-deploy --help"
"$DEPLOY" --help > "$TMP/deploy-help.txt" 2>&1 || true
cat "$TMP/deploy-help.txt"
for flag in --kora-url --rpc-url --program-so --user-id --wallet --program-id --resume --no-cleanup-on-failure --state-path; do
  if grep -q -- "$flag" "$TMP/deploy-help.txt"; then
    echo "R3PROBE deploy-help $flag present"
  else
    echo "R3PROBE deploy-help $flag MISSING"
    FAIL=1
  fi
done

if [ "$FAIL" -ne 0 ]; then
  echo "R3PROBE FINISH FAIL"
  exit 1
fi
echo "R3PROBE FINISH OK"
