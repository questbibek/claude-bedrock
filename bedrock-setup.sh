#!/usr/bin/env bash
# =============================================================
#  claude-bedrock  (macOS / Linux / WSL)
#  One-time setup: Claude Code (CLI + VS Code) on Amazon Bedrock
#  with a Bedrock API key.
#
#  RUN:
#    bash bedrock-setup.sh
#
#  It asks for your key (hidden input), checks it against Bedrock,
#  finds the newest Claude models your account can call, pins them,
#  and merges everything into ~/.claude/settings.json (backed up first).
#
#  Rotate the key later:   bash bedrock-setup.sh --key-only
#  Import from a file:     bash bedrock-setup.sh --from-config path/config.json
#
#  On Windows use bedrock-setup.ps1 instead.
#
#  Why the key lives in settings.json here: apps opened from the macOS Dock
#  (VS Code included) never read ~/.zshrc, so an exported variable would not
#  reach the extension. The file is set to owner-only (chmod 600).
# =============================================================
set -euo pipefail

REGION=""; FROM_CONFIG=""; KEY_ONLY=0; NON_INTERACTIVE=0; NO_TEST=0
while [ $# -gt 0 ]; do
  case "$1" in
    --region) REGION="$2"; shift 2 ;;
    --from-config) FROM_CONFIG="$2"; shift 2 ;;
    --key-only) KEY_ONLY=1; shift ;;
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --no-test) NO_TEST=1; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

c() { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
say()  { echo "$(c 36)==> $*$(c 0)"; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    [ "${BEDROCK_SETUP_FORCE_POSIX:-}" = 1 ] || fail "on Windows run: powershell -ExecutionPolicy Bypass -File .\\bedrock-setup.ps1" ;;
esac

command -v curl >/dev/null || fail "curl is required"
PY=""
for p in python3 python; do
  if command -v "$p" >/dev/null && "$p" -c 'import sys; sys.exit(sys.version_info < (3,6))' 2>/dev/null; then PY="$p"; break; fi
done
[ -n "$PY" ] || fail "python3 is required (macOS: xcode-select --install)"

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS="$CONFIG_DIR/settings.json"
mkdir -p "$CONFIG_DIR"

# One helper for every JSON touch, so the shell never parses JSON. The key
# travels in the environment, never on a command line.
py() { "$PY" - "$@"; }

existing_key() {
  [ -f "$SETTINGS" ] || return 0
  SETTINGS="$SETTINGS" py <<'PY'
import json, os, io
try:
    d = json.load(io.open(os.environ["SETTINGS"], encoding="utf-8"))
    print(d.get("env", {}).get("AWS_BEARER_TOKEN_BEDROCK", ""))
except Exception:
    pass
PY
}

current_region() {
  [ -f "$SETTINGS" ] || return 0
  SETTINGS="$SETTINGS" py <<'PY' || true
import json, os, io
try: print(json.load(io.open(os.environ["SETTINGS"], encoding="utf-8")).get("env", {}).get("AWS_REGION", ""))
except Exception: pass
PY
}

parse_reply() {
  R="$1" py <<'PY' 2>/dev/null || true
import json, os, io
try: print(json.load(io.open(os.environ["R"], encoding="utf-8"))["output"]["message"]["content"][0]["text"])
except Exception: pass
PY
}

# ---------- 1. the key ----------
say "Bedrock API key"
KEY=""
if [ -n "$FROM_CONFIG" ]; then
  [ -f "$FROM_CONFIG" ] || fail "not found: $FROM_CONFIG"
  KEY="$(F="$FROM_CONFIG" py <<'PY'
import json, os, io
j = json.load(io.open(os.environ["F"], encoding="utf-8"))
print(j.get("apiKey") or j.get("AWS_BEARER_TOKEN_BEDROCK") or j.get("env", {}).get("AWS_BEARER_TOKEN_BEDROCK") or "")
PY
)"
  [ -n "$KEY" ] || fail "no apiKey / AWS_BEARER_TOKEN_BEDROCK field in $FROM_CONFIG"
  ok "key read from $FROM_CONFIG"
else
  OLD="$(existing_key)"
  if [ "$NON_INTERACTIVE" = 1 ]; then
    [ -n "$OLD" ] || fail "no key: pass --from-config, or run without --non-interactive"
    KEY="$OLD"
  else
    if [ -n "$OLD" ]; then
      echo "  A key is already stored (${OLD:0:4}...${OLD: -4}). Press Enter to keep it, or paste a new one."
    else
      echo "  Paste your Bedrock API key (input is hidden)."
      echo "  Create one: AWS console > Amazon Bedrock > API keys."
    fi
    read -rsp "  Key: " KEY; echo
    if [ -z "$KEY" ]; then
      [ -n "$OLD" ] || fail "no key entered"
      KEY="$OLD"; ok "keeping the stored key"
    fi
  fi
fi
KEY="$(printf '%s' "$KEY" | tr -d '[:space:]"'"'")"
case "$KEY" in ABSK*|bedrock-api-key-*) ;; *) warn "this doesn't look like a Bedrock API key (they start with ABSK or bedrock-api-key-). Continuing anyway." ;; esac

# ---------- 2. region ----------
CUR_REGION="$(current_region)"
if [ -z "$REGION" ]; then
  DEF="${CUR_REGION:-us-east-1}"
  if [ "$KEY_ONLY" = 1 ] || [ "$NON_INTERACTIVE" = 1 ]; then REGION="$DEF"; else
    say "Region"
    echo "  The region your API key was created in (it is region-scoped)."
    read -rp "  AWS region [$DEF]: " REGION; REGION="${REGION:-$DEF}"
  fi
fi
[[ "$REGION" =~ ^[a-z]{2}(-gov)?-[a-z]+-[0-9]$ ]] || fail "'$REGION' is not an AWS region name (e.g. us-east-1, ap-southeast-1)"

# ---------- 3. what can this key call? ----------
say "Checking the key against Bedrock in $REGION"
PROFILES="$(mktemp)"; trap 'rm -f "$PROFILES"' EXIT
NEXT=""; : > "$PROFILES"
while :; do
  URL="https://bedrock.$REGION.amazonaws.com/inference-profiles?maxResults=1000&typeEquals=SYSTEM_DEFINED"
  [ -n "$NEXT" ] && URL="$URL&nextToken=$(N="$NEXT" py <<<'import os,urllib.parse;print(urllib.parse.quote(os.environ["N"],safe=""))')"
  PAGE="$(mktemp)"
  CODE="$(curl -s -o "$PAGE" -w '%{http_code}' --max-time 30 -H "Authorization: Bearer $KEY" "$URL" || echo 000)"
  case "$CODE" in
    200) ;;
    401|403) rm -f "$PAGE"; fail "Bedrock rejected the key ($CODE). Wrong region, expired key, or missing bedrock:ListInferenceProfiles permission." ;;
    *) rm -f "$PAGE"; fail "could not reach Bedrock (HTTP $CODE)" ;;
  esac
  NEXT="$(P="$PAGE" OUT="$PROFILES" py <<'PY'
import json, os, io
d = json.load(io.open(os.environ["P"], encoding="utf-8"))
with io.open(os.environ["OUT"], "a", encoding="utf-8") as f:
    for s in d.get("inferenceProfileSummaries", []):
        f.write(s["inferenceProfileId"] + "\n")
print(d.get("nextToken") or "")
PY
)"
  rm -f "$PAGE"
  [ -n "$NEXT" ] || break
done
ok "key accepted - $(wc -l < "$PROFILES" | tr -d ' ') inference profiles visible"

# ---------- 4+5. pick models, merge settings (one Python pass) ----------
BACKUP=""
if [ -f "$SETTINGS" ]; then
  BACKUP="$SETTINGS.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$SETTINGS" "$BACKUP"
fi

RESULT="$(BEDROCK_KEY="$KEY" SETTINGS="$SETTINGS" PROFILES="$PROFILES" REGION="$REGION" KEY_ONLY="$KEY_ONLY" py <<'PY'
import json, os, io, re, sys
settings, region = os.environ["SETTINGS"], os.environ["REGION"]
ids = [l.strip() for l in io.open(os.environ["PROFILES"], encoding="utf-8") if l.strip()]

cfg = {}
if os.path.exists(settings):
    raw = io.open(settings, encoding="utf-8").read()
    if raw.strip():
        try: cfg = json.loads(raw)
        except ValueError:
            print("FAIL\t%s is not valid JSON. Fix or move it first - refusing to overwrite it." % settings); sys.exit(0)

geo = ("us-gov" if region.startswith("us-gov-") else "us" if region.startswith("us-")
       else "eu" if region.startswith("eu-") else "apac" if region.startswith("ap-") else "global")

def pick(family):
    best = None
    rx = re.compile(r"^(?P<pfx>[a-z-]+)\.anthropic\.claude-%s-(?P<maj>\d+)(?:-(?P<min>\d{1,2}))?(?=$|[-:])" % family)
    for i in ids:
        m = rx.match(i)
        if not m: continue
        rank = 2 if m["pfx"] == "global" else 1 if m["pfx"] == geo else 0
        score = int(m["maj"]) * 10000 + int(m["min"] or 0) * 100 + rank
        if not best or score > best[1]: best = (i, score, m["pfx"])
    return best

env = cfg.setdefault("env", {})
env["AWS_BEARER_TOKEN_BEDROCK"] = os.environ["BEDROCK_KEY"]
out = []
if os.environ["KEY_ONLY"] != "1":
    picks = {f: pick(f) for f in ("opus", "sonnet", "haiku")}
    if not (picks["opus"] or picks["sonnet"]):
        print("FAIL\tno current Claude models visible in %s. Enable them: Bedrock console > Model catalog > Anthropic > submit the use-case form." % region); sys.exit(0)
    env["CLAUDE_CODE_USE_BEDROCK"] = "1"
    env["AWS_REGION"] = region
    if any(p and p[2] == "global" for p in picks.values()):
        env["ANTHROPIC_BEDROCK_REGION_PREFIX"] = "global"
    for f, var in (("opus", "ANTHROPIC_DEFAULT_OPUS_MODEL"), ("sonnet", "ANTHROPIC_DEFAULT_SONNET_MODEL"), ("haiku", "ANTHROPIC_DEFAULT_HAIKU_MODEL")):
        if picks[f]:
            env[var] = picks[f][0]; out.append("PICK\t%-7s %s" % (f.capitalize(), picks[f][0]))
        else:
            out.append("NONE\t%-7s none available" % f.capitalize())
    probe = (picks["haiku"] or picks["sonnet"] or picks["opus"])[0]
    out.append("PROBE\t" + probe)
    mdl = cfg.get("model")
    if mdl and mdl not in ("default", "opus", "sonnet", "haiku", "opusplan", "best") and mdl not in ids:
        out.append("MODEL\t" + mdl)

tmp = settings + ".tmp"
with io.open(tmp, "w", encoding="utf-8", newline="\n") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False); f.write("\n")
os.chmod(tmp, 0o600)
os.replace(tmp, settings)
out.append("OK")
print("\n".join(out))
PY
)"

if printf '%s\n' "$RESULT" | grep -q '^FAIL'; then
  [ -n "$BACKUP" ] && rm -f "$BACKUP"
  fail "$(printf '%s\n' "$RESULT" | sed -n 's/^FAIL\t//p')"
fi
[ -n "$BACKUP" ] && ok "backup: $BACKUP"
ok "key stored in $SETTINGS (chmod 600)"

if [ "$KEY_ONLY" = 1 ]; then say "Done - key rotated. Fully quit and reopen VS Code to pick it up."; exit 0; fi

say "Models to pin"
printf '%s\n' "$RESULT" | while IFS=$'\t' read -r tag val; do
  case "$tag" in PICK) ok "$val" ;; NONE) warn "$val" ;; esac
done
ok "wrote $SETTINGS"

STALE="$(printf '%s\n' "$RESULT" | sed -n 's/^MODEL\t//p')"
if [ -n "$STALE" ]; then
  warn "settings.json has \"model\": \"$STALE\", which is not a profile this key can call."
  ANS=n
  [ "$NON_INTERACTIVE" = 1 ] || read -rp "  Remove it and use the pinned default? [y/N] " ANS
  if [[ "$ANS" =~ ^[Yy] ]]; then
    SETTINGS="$SETTINGS" py <<'PY'
import json, os, io
p = os.environ["SETTINGS"]; d = json.load(io.open(p, encoding="utf-8")); d.pop("model", None)
with io.open(p, "w", encoding="utf-8", newline="\n") as f: json.dump(d, f, indent=2, ensure_ascii=False); f.write("\n")
PY
    ok "removed"
  else
    warn 'left as is - if sessions fail with "model identifier is invalid", run /model default'
  fi
fi

# ---------- 6. prove it end to end ----------
if [ "$NO_TEST" = 0 ]; then
  PROBE="$(printf '%s\n' "$RESULT" | sed -n 's/^PROBE\t//p')"
  say "Test call to $PROBE"
  ENC="$(N="$PROBE" py <<<'import os,urllib.parse;print(urllib.parse.quote(os.environ["N"],safe=""))')"
  # The response goes through a file: the heredoc below is Python's stdin, so
  # piping curl into it would silently feed Python nothing.
  RESP="$(mktemp)"
  curl -s --max-time 60 -o "$RESP" -H "Authorization: Bearer $KEY" -H 'content-type: application/json' \
    -d '{"messages":[{"role":"user","content":[{"text":"Reply with just: OK"}]}],"inferenceConfig":{"maxTokens":10}}' \
    "https://bedrock-runtime.$REGION.amazonaws.com/model/$ENC/converse" || true
  REPLY="$(parse_reply "$RESP")"
  rm -f "$RESP"
  if [ -n "$REPLY" ]; then ok "model replied: $REPLY"
  else warn "test call failed - listing worked but inference did not; check bedrock:InvokeModel* permissions on the key."; fi
fi

echo
say "Done."
echo "  1. Fully QUIT VS Code (Cmd+Q on macOS) and reopen it - a reload is not enough."
echo "  2. In Claude Code run /status - the provider should read \"Amazon Bedrock\"."
echo "  Note: WebSearch is not available on Bedrock; WebFetch still works."
