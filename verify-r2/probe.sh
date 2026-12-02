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

cp kora.toml "$W/base.toml" || { echo "SETUP_FAIL: copy base"; exit 1; }
"$K" --config "$W/base.toml" config validate > "$W/p1.out" 2>&1; rc=$?
echo "== P1 config validate on repo kora.toml (full output)"; cat "$W/p1.out"; echo "rc=$rc"

sed '1a bogus_key = true' kora.toml > "$W/unknown.toml"
echo "== P2 unknown key under [kora]"; sed -n 1,2p "$W/unknown.toml"
"$K" --config "$W/unknown.toml" config validate; echo "rc=$?"

echo "== P3 missing config file"
"$K" --config "$W/missing.toml" config validate; echo "rc=$?"

printf '[kora\nrate_limit = \n' > "$W/malformed.toml"
echo "== P4 malformed kora.toml"
"$K" --config "$W/malformed.toml" config validate; echo "rc=$?"

cp "$W/base.toml" "$W/bundle.toml"
printf '\n[kora.bundle]\nenabled = true\n\n[kora.bundle.jito]\nblock_engine_url = "https://mainnet.block-engine.jito.wtf"\n' >> "$W/bundle.toml"
"$K" --config "$W/bundle.toml" config validate > "$W/p5v.out" 2>&1; rc=$?
echo "== P5a documented snippet only (full output)"; cat "$W/p5v.out"; echo "rc=$rc"
cp "$W/bundle.toml" "$W/bundle_fix.toml"
printf 'simulate_bundle_url = "https://mainnet.block-engine.jito.wtf/api/v1/bundles"\n' >> "$W/bundle_fix.toml"
"$K" --config "$W/bundle_fix.toml" config validate > "$W/p5f.out" 2>&1; rc=$?
echo "== P5b snippet plus simulate_bundle_url (full output)"; cat "$W/p5f.out"; echo "rc=$rc"
[ "$rc" = "0" ] || { echo "SETUP_FAIL: bundle_fix config does not validate"; exit 1; }
cp "$W/bundle_fix.toml" "$W/bundle.toml"

echo "== P5 run: rpc start with [kora.bundle] enabled and a memory signer fixture"
"$K" --config "$W/bundle.toml" rpc start --signers-config tests/src/common/fixtures/signers.toml --port "$PORT_A" > "$W/srv5.log" 2>&1 &
PID5=$!
if ! wait_ready "$PORT_A"; then echo "SETUP_FAIL: server A not ready"; tail -20 "$W/srv5.log"; kill "$PID5" 2>/dev/null; exit 1; fi
echo "-- getConfig enabled_methods (raw)"
rpc_call "$PORT_A" getConfig '{}' > "$W/cfg5.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("error:", d.get("error")) if "error" in d else print(json.dumps(d["result"]["enabled_methods"], indent=1))' "$W/cfg5.json"
echo "-- signBundle with empty params (no signing; registered = parse error, not registered = method not found)"
rpc_call "$PORT_A" signBundle '{}'
echo "-- signAndSendBundle with empty params"
rpc_call "$PORT_A" signAndSendBundle '{}'
kill "$PID5" 2>/dev/null; wait "$PID5" 2>/dev/null
echo "-- server A log tail"; tail -5 "$W/srv5.log"

echo "== P6 run: rpc start --no-load-signer (documented as supporting getConfig)"
"$K" --config "$W/base.toml" rpc start --no-load-signer --port "$PORT_B" > "$W/srv6.log" 2>&1 &
PID6=$!
if ! wait_ready "$PORT_B"; then echo "SETUP_FAIL: server B not ready"; tail -20 "$W/srv6.log"; kill "$PID6" 2>/dev/null; exit 1; fi
echo "-- getVersion"; rpc_call "$PORT_B" getVersion '{}'
echo "-- getSupportedTokens"; rpc_call "$PORT_B" getSupportedTokens '{}'
echo "-- getConfig"; rpc_call "$PORT_B" getConfig '{}'
kill "$PID6" 2>/dev/null; wait "$PID6" 2>/dev/null
echo "-- server B log tail"; tail -5 "$W/srv6.log"
echo "PROBE_DONE"
