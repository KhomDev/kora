#!/usr/bin/env bash
# Verification-only probe for a kora.toml documentation check. Runs on verify/* branches only.
# Every probe prints its raw output. A failed setup step stops the run with SETUP_FAIL.
set -u
cd "$(dirname "$0")/.." || { echo "SETUP_FAIL: cd"; exit 1; }

cargo build -p kora-cli --bin kora || { echo "SETUP_FAIL: cargo build"; exit 1; }
K="$PWD/target/debug/kora"
[ -x "$K" ] || { echo "SETUP_FAIL: no binary at $K"; exit 1; }
W="$(mktemp -d)" || { echo "SETUP_FAIL: mktemp"; exit 1; }
PORT_A=18080
PORT_B=18081

rpc_call() { # port method params-json
  curl -s -m 10 -H 'content-type: application/json' \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}" "http://127.0.0.1:$1/"
  echo
}

wait_ready() { # port
  for _ in $(seq 1 60); do
    code="$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/liveness")"
    [ "$code" = "200" ] && return 0
    sleep 1
  done
  return 1
}

echo "== P0 binary"
"$K" --version; echo "rc=$?"

# Base: repo kora.toml with the one setup change the validator requires
# (allowed_spl_paid_tokens may not be empty when fees are enabled). Nothing else is changed.
cp kora.toml "$W/base.toml" || { echo "SETUP_FAIL: copy base"; exit 1; }
sed -i 's/^allowed_spl_paid_tokens = \[\]$/allowed_spl_paid_tokens = ["EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"]/' "$W/base.toml"
"$K" --config "$W/base.toml" config validate > "$W/p1.out" 2>&1; rc=$?
echo "== P1 setup: base config validates"; grep -v "SECURITY" "$W/p1.out" | tail -6; echo "rc=$rc"
[ "$rc" = "0" ] || { echo "SETUP_FAIL: base config does not validate"; exit 1; }

sed '1a bogus_key = true' kora.toml > "$W/unknown.toml"
echo "== P2 unknown key under [kora]"; sed -n 1,2p "$W/unknown.toml"
"$K" --config "$W/unknown.toml" config validate; echo "rc=$?"

echo "== P3 missing config file"
"$K" --config "$W/missing.toml" config validate; echo "rc=$?"

printf '[kora\nrate_limit = \n' > "$W/malformed.toml"
echo "== P4 malformed kora.toml"
"$K" --config "$W/malformed.toml" config validate; echo "rc=$?"

# P5a: the repo's own [kora.bundle] table (line 210) with enabled = true, as the docs describe.
cp "$W/base.toml" "$W/bundle.toml"
sed -i '211s/^enabled = false$/enabled = true/' "$W/bundle.toml"
sed -n 210,211p "$W/bundle.toml"
"$K" --config "$W/bundle.toml" config validate > "$W/p5v.out" 2>&1; rc=$?
echo "== P5a bundle enabled, no simulate_bundle_url (full output)"; grep -v "SECURITY" "$W/p5v.out" | tail -8; echo "rc=$rc"

# P5b: same, with the commented-out simulate_bundle_url uncommented.
cp "$W/bundle.toml" "$W/bundle_fix.toml"
sed -i 's|^# simulate_bundle_url = \(.*\)$|simulate_bundle_url = \1|' "$W/bundle_fix.toml"
grep -n "simulate_bundle_url" "$W/bundle_fix.toml"
"$K" --config "$W/bundle_fix.toml" config validate > "$W/p5f.out" 2>&1; rc=$?
echo "== P5b bundle enabled plus simulate_bundle_url (full output)"; grep -v "SECURITY" "$W/p5f.out" | tail -4; echo "rc=$rc"
[ "$rc" = "0" ] || { echo "SETUP_FAIL: bundle_fix config does not validate"; exit 1; }

# The memory signer reads KORA_PRIVATE_KEY; use the u8-array form of the repo's committed local test keypair.
KEYFILE="$PWD/tests/src/common/local-keys/fee-payer-local.json"
[ -f "$KEYFILE" ] || { echo "SETUP_FAIL: no local test keypair"; exit 1; }
export KORA_PRIVATE_KEY="$(tr -d '[:space:]' < "$KEYFILE")"
echo "== P5 run: rpc start with bundle enabled and a memory signer fixture"
"$K" --config "$W/bundle_fix.toml" rpc start --signers-config tests/src/common/fixtures/signers.toml --port "$PORT_A" > "$W/srv5.log" 2>&1 &
PID5=$!
if ! wait_ready "$PORT_A"; then echo "SETUP_FAIL: server A not ready"; tail -20 "$W/srv5.log"; kill "$PID5" 2>/dev/null; exit 1; fi
echo "-- getConfig enabled_methods"
rpc_call "$PORT_A" getConfig '{}' > "$W/cfg5.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("error:", d.get("error")) if "error" in d else print(json.dumps(d["result"]["enabled_methods"], indent=1))' "$W/cfg5.json"
echo "-- signBundle with empty params (registered = parse error; not registered = method not found)"
rpc_call "$PORT_A" signBundle '{}'
echo "-- signAndSendBundle with empty params"
rpc_call "$PORT_A" signAndSendBundle '{}'
kill "$PID5" 2>/dev/null; wait "$PID5" 2>/dev/null
echo "-- server A log tail"; tail -5 "$W/srv5.log"

echo "== P6 run: rpc start --no-load-signer (signers.md says getConfig is available)"
"$K" --config "$W/base.toml" rpc start --no-load-signer --port "$PORT_B" > "$W/srv6.log" 2>&1 &
PID6=$!
if ! wait_ready "$PORT_B"; then echo "SETUP_FAIL: server B not ready"; tail -20 "$W/srv6.log"; kill "$PID6" 2>/dev/null; exit 1; fi
echo "-- getVersion"; rpc_call "$PORT_B" getVersion '{}'
echo "-- getSupportedTokens"; rpc_call "$PORT_B" getSupportedTokens '{}'
echo "-- getConfig"; rpc_call "$PORT_B" getConfig '{}'
kill "$PID6" 2>/dev/null; wait "$PID6" 2>/dev/null
echo "-- server B log tail"; tail -5 "$W/srv6.log"
echo "PROBE_DONE"
