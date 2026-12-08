#!/usr/bin/env bash
# =============================================================
#  claude-bedrock  (macOS / Linux / WSL)
#  Switch Claude Code (CLI + VS Code) between Amazon Bedrock and
#  your Claude subscription, and manage the Bedrock key, region
#  and model pins.
#
#  FIRST-TIME SETUP (run once):
#    bash bedrock-setup.sh
#
#  It asks for your Bedrock API key (hidden input), checks it,
#  pins the newest Claude models your account can call, merges
#  ~/.claude/settings.json (backed up first), and installs helper
#  commands into ~/.zshrc / ~/.bashrc.
#
#  After setup, open a new terminal and type:  bedrockhelp
#
#  On Windows use setup.ps1 instead (see README).
#
#  Why the key lives in settings.json here: apps opened from the macOS Dock
#  (VS Code included) never read ~/.zshrc, so an exported variable would not
#  reach the extension. The file is set to owner-only (chmod 600).
# =============================================================
set -euo pipefail

CMD="setup"; ARGS=(); REGION_OPT=""; FROM_CONFIG=""; NON_INTERACTIVE=0; NO_TEST=0; NO_HELPERS=0
FIRST=1
while [ $# -gt 0 ]; do
  case "$1" in
    --region) REGION_OPT="$2"; shift 2 ;;
    --from-config) FROM_CONFIG="$2"; shift 2 ;;
    --key-only) CMD="key"; FIRST=0; shift ;;
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --no-test) NO_TEST=1; shift ;;
    --no-helpers) NO_HELPERS=1; shift ;;
    -h|--help) CMD="help"; shift ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) if [ "$FIRST" = 1 ]; then CMD="$1"; FIRST=0; else ARGS+=("$1"); fi; shift ;;
  esac
done
A1="${ARGS[0]:-}"; A2="${ARGS[1]:-}"

c() { [ -t 1 ] && printf '\033[%sm' "$1" || true; }
say()  { echo "$(c 36)==> $*$(c 0)"; }
ok()   { echo "$(c 32)  OK $*$(c 0)"; }
warn() { echo "$(c 33)  !  $*$(c 0)"; }
info() { echo "     $*"; }
fail() { echo "$(c 31)  X  $*$(c 0)" >&2; exit 1; }
ask() {  # ask "prompt" "default"
  local a=""
  if [ "$NON_INTERACTIVE" = 1 ]; then echo "$2"; return; fi
  if [ -n "$2" ]; then read -rp "$1 [$2]: " a </dev/tty; echo "${a:-$2}"
  else read -rp "$1: " a </dev/tty; echo "$a"; fi
}
confirm() {  # confirm "prompt" default(y|n)
  local a="" hint="[y/N]"; [ "$2" = y ] && hint="[Y/n]"
  if [ "$NON_INTERACTIVE" = 1 ]; then [ "$2" = y ]; return; fi
  read -rp "$1 $hint " a </dev/tty
  [ -z "$a" ] && { [ "$2" = y ]; return; }
  [[ "$a" =~ ^[Yy] ]]
}
mask() { local k="$1"; [ -z "$k" ] && { echo "(none)"; return; }; [ ${#k} -lt 10 ] && { echo "****"; return; }; echo "${k:0:4}...${k: -4}"; }

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    [ "${BEDROCK_SETUP_FORCE_POSIX:-}" = 1 ] || fail "on Windows run in PowerShell: irm https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1 | iex" ;;
esac
command -v curl >/dev/null || fail "curl is required"
PY=""
for p in python3 python; do
  if command -v "$p" >/dev/null && "$p" -c 'import sys; sys.exit(sys.version_info < (3,6))' 2>/dev/null; then PY="$p"; break; fi
done
[ -n "$PY" ] || fail "python3 is required (macOS: xcode-select --install)"

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TOOL_DIR="${CLAUDE_BEDROCK_HOME:-$HOME/.claude-bedrock}"
PROFILE_DIR="${CLAUDE_BEDROCK_PROFILE_DIR:-$HOME}"
export CB_SETTINGS="$CONFIG_DIR/settings.json"
export CB_STATE="$TOOL_DIR/state.json"
INSTALLED="$TOOL_DIR/bedrock.sh"
PROFILES="$(mktemp)"; trap 'rm -f "$PROFILES"' EXIT
export CB_PROFILES="$PROFILES"

# ---------------------------------------------------------------------------
# Every JSON read/write goes through this one Python program, passed with -c
# so stdin stays free for prompts. Secrets travel in the environment (CB_KEY),
# never on a command line.
# ---------------------------------------------------------------------------
read -r -d '' PYCODE <<'PY' || true
import json, io, os, sys, re, glob, shutil, datetime, urllib.parse
SETTINGS, STATE = os.environ["CB_SETTINGS"], os.environ["CB_STATE"]
KEYVAR = "AWS_BEARER_TOKEN_BEDROCK"
# On macOS/Linux the key is part of the Bedrock set: "off" moves it out too.
BVARS = ["CLAUDE_CODE_USE_BEDROCK", "AWS_REGION", "ANTHROPIC_BEDROCK_REGION_PREFIX",
         "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", KEYVAR]
PIN = {"opus": "ANTHROPIC_DEFAULT_OPUS_MODEL", "sonnet": "ANTHROPIC_DEFAULT_SONNET_MODEL", "haiku": "ANTHROPIC_DEFAULT_HAIKU_MODEL"}
ALIASES = {"default", "opus", "sonnet", "haiku", "opusplan", "best"}

def die(m): print("FAIL\t" + m); sys.exit(3)
def load(p):
    if not os.path.exists(p): return {}
    raw = io.open(p, encoding="utf-8").read()
    if not raw.strip(): return {}
    try: return json.loads(raw)
    except ValueError: die("%s is not valid JSON. Fix or move it first - refusing to overwrite it." % p)
def save(p, d, backup=False):
    os.makedirs(os.path.dirname(p) or ".", exist_ok=True)
    if backup and os.path.exists(p):
        shutil.copy2(p, p + ".bak-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S"))
        # Toggling on/off must not leave a trail of hundreds of backups.
        for old in sorted(glob.glob(glob.escape(p) + ".bak-*"), reverse=True)[5:]: os.remove(old)
    tmp = p + ".tmp"
    with io.open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(d, f, indent=2, ensure_ascii=False); f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, p)
def is_on(cfg): return str(cfg.get("env", {}).get("CLAUDE_CODE_USE_BEDROCK", "")).lower() in ("1", "true")
def is_bedrock_id(m): return bool(re.match(r"^([a-z-]+\.)?anthropic\.claude-", m or "")) or (m or "").startswith("arn:aws:bedrock:")
# Bedrock values live in settings.json while on, in state.json while off.
def store(cfg, state): return cfg.setdefault("env", {}) if is_on(cfg) else state.setdefault("env", {})
def save_store(cfg, state):
    if is_on(cfg): save(SETTINGS, cfg, True)
    else: save(STATE, state); print("INFO\t(Bedrock is off - saved for the next bedrockon)")
def ids():
    p = os.environ.get("CB_PROFILES", "")
    return [l.strip() for l in io.open(p, encoding="utf-8") if l.strip()] if p and os.path.exists(p) else []
def geo(r):
    return ("us-gov" if r.startswith("us-gov-") else "us" if r.startswith("us-") else
            "eu" if r.startswith("eu-") else "apac" if r.startswith("ap-") else "global")
def candidates(family, region):
    rx = re.compile(r"^(?P<pfx>[a-z-]+)\.anthropic\.claude-%s-(?P<maj>\d+)(?:-(?P<min>\d{1,2}))?(?=$|[-:])" % family)
    out = []
    for i in ids():
        m = rx.match(i)
        if not m: continue
        rank = 2 if m.group("pfx") == "global" else 1 if m.group("pfx") == geo(region) else 0
        out.append((int(m.group("maj")) * 10000 + int(m.group("min") or 0) * 100 + rank, i))
    return [i for _, i in sorted(out, reverse=True)]
def parse_picks(s):
    out = {}
    for part in (s or "").split(","):
        if "=" in part:
            k, v = part.split("=", 1); out[k] = v
    return out
def apply_pins(st, picks):
    for f, var in PIN.items():
        if f not in picks: continue
        if picks[f]: st[var] = picks[f]
        else: st.pop(var, None)
    if any(str(st.get(v, "")).startswith("global.") for v in PIN.values()): st["ANTHROPIC_BEDROCK_REGION_PREFIX"] = "global"
    else: st.pop("ANTHROPIC_BEDROCK_REGION_PREFIX", None)
def stale_model(cfg, known):
    m = cfg.get("model")
    if not m or m in ALIASES: return None
    if known and m in known: return None
    if not known and is_bedrock_id(m): return None
    return m

op, args = sys.argv[1], sys.argv[2:]
cfg, state = load(SETTINGS), load(STATE)

if op == "get":
    print(store(cfg, state).get(args[0], ""))
elif op == "ison":
    print("1" if is_on(cfg) else "0")
elif op == "auto":
    r = os.environ["CB_REGION"]
    print(",".join("%s=%s" % (f, (candidates(f, r) or [""])[0]) for f in ("opus", "sonnet", "haiku")))
elif op == "candidates":
    print("\n".join(candidates(args[0], os.environ["CB_REGION"])))
elif op == "has":
    print("1" if args[0] in ids() else "0")
elif op == "claude-ids":
    print("\n".join(sorted(i for i in ids() if ".anthropic.claude-" in i)))
elif op == "quote":
    print(urllib.parse.quote(args[0], safe=""))
elif op == "reply":
    try:
        d = json.load(io.open(args[0], encoding="utf-8"))
        print(next(b["text"] for b in d["output"]["message"]["content"] if b.get("text")).strip())
    except Exception: pass
elif op == "fromconfig":
    j = load(args[0])
    print(j.get("apiKey") or j.get(KEYVAR) or j.get("env", {}).get(KEYVAR) or "")
elif op == "setup":
    env = cfg.setdefault("env", {})
    env.update(state.get("env", {}))                 # bring back anything "off" saved
    if "model" in state and "model" not in cfg: cfg["model"] = state["model"]
    env["CLAUDE_CODE_USE_BEDROCK"] = "1"
    env["AWS_REGION"] = os.environ["CB_REGION"]
    env[KEYVAR] = os.environ["CB_KEY"]
    apply_pins(env, parse_picks(os.environ.get("CB_PICKS")))
    save(SETTINGS, cfg, True)
    if os.path.exists(STATE): os.remove(STATE)
    m = stale_model(cfg, ids())
    if m: print("MODEL\t" + m)
elif op == "dropmodel":
    cfg.pop("model", None); save(SETTINGS, cfg, True)
elif op == "on":
    if is_on(cfg): print("ALREADY"); sys.exit(0)
    if "CLAUDE_CODE_USE_BEDROCK" not in state.get("env", {}): print("NOSTATE"); sys.exit(0)
    cfg.setdefault("env", {}).update(state["env"])
    if "model" in state and "model" not in cfg:
        cfg["model"] = state["model"]; print("RESTORED\t" + state["model"])
    save(SETTINGS, cfg, True); os.remove(STATE)
    m = stale_model(cfg, None)
    if m: print("MODEL\t" + m)
elif op == "off":
    if not is_on(cfg): print("ALREADY"); sys.exit(0)
    saved = {"env": {}}
    for v in BVARS:
        if v in cfg.get("env", {}): saved["env"][v] = cfg["env"].pop(v)
    if is_bedrock_id(cfg.get("model")):           # a Bedrock id means nothing on the subscription
        saved["model"] = cfg.pop("model"); print("ASIDE\t" + saved["model"])
    if not cfg.get("env"): cfg.pop("env", None)
    save(STATE, saved); save(SETTINGS, cfg, True)
elif op == "setkey":
    st = store(cfg, state); st[KEYVAR] = os.environ["CB_KEY"]; save_store(cfg, state)
elif op == "getkey":
    print(store(cfg, state).get(KEYVAR, ""))
elif op == "setregion":
    st = store(cfg, state); st["AWS_REGION"] = os.environ["CB_REGION"]
    apply_pins(st, parse_picks(os.environ.get("CB_PICKS"))); save_store(cfg, state)
elif op == "pins":
    apply_pins(store(cfg, state), parse_picks(os.environ.get("CB_PICKS"))); save_store(cfg, state)
elif op == "use":
    v = args[0]
    if v in ("default", "none"):
        cfg.pop("model", None); state.pop("model", None); save(SETTINGS, cfg, True)
        if os.path.exists(STATE): save(STATE, state)
        print("CLEARED")
    elif v.lower() in ALIASES or is_on(cfg):
        cfg["model"] = v.lower() if v.lower() in ALIASES else v; save(SETTINGS, cfg, True); print("SET\t" + cfg["model"])
    else:                                          # Bedrock off: keep it for bedrockon
        state["model"] = v; save(STATE, state); print("SAVED\t" + v)
elif op == "status":
    on = is_on(cfg); st = store(cfg, state)
    print("ON\t" + ("1" if on else "0"))
    print("APIKEY\t" + ("1" if (os.environ.get("ANTHROPIC_API_KEY") or cfg.get("env", {}).get("ANTHROPIC_API_KEY")) else "0"))
    print("HASSTORE\t" + ("1" if st else "0"))
    print("REGION\t" + st.get("AWS_REGION", ""))
    for f, var in PIN.items(): print("PIN\t%s\t%s" % (f, st.get(var, "")))
    print("KEY\t" + st.get(KEYVAR, ""))
    print("MODEL\t" + str(cfg.get("model", "")))
    print("MODELBAD\t" + ("1" if (on and cfg.get("model") and cfg["model"] not in ALIASES and not is_bedrock_id(cfg["model"])) or
                          (not on and is_bedrock_id(cfg.get("model"))) else "0"))
elif op == "uninstall":
    env = cfg.get("env", {})
    for v in BVARS: env.pop(v, None)
    if not env: cfg.pop("env", None)
    if is_bedrock_id(cfg.get("model")): cfg.pop("model", None)
    save(SETTINGS, cfg, True)
    if os.path.exists(STATE): os.remove(STATE)
elif op == "block":
    # block <file> add|remove  -- text in CB_BLOCK; only our marked block is touched
    path, mode = args[0], args[1]
    start, end = "# >>> claude-bedrock >>>", "# <<< claude-bedrock <<<"
    if mode == "remove" and not os.path.exists(path): sys.exit(0)
    text = io.open(path, encoding="utf-8").read() if os.path.exists(path) else ""
    text = re.sub(r"\n?" + re.escape(start) + r".*?" + re.escape(end) + r"\n?", "\n", text, flags=re.S).rstrip()
    if mode == "add": text = (text + "\n\n" + os.environ["CB_BLOCK"].strip()).lstrip()
    with io.open(path, "w", encoding="utf-8", newline="\n") as f: f.write(text + "\n")
else:
    die("unknown helper op " + op)
PY

pyj() {
  local out rc=0
  out="$("$PY" -c "$PYCODE" "$@")" || rc=$?
  if printf '%s\n' "$out" | grep -q '^FAIL'; then fail "$(field "$out" FAIL)"; fi
  [ "$rc" = 0 ] || fail "internal error ($*)"
  printf '%s' "$out"
}
# awk, not sed: BSD sed (macOS) does not understand \t in a pattern.
field() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1==k { sub(/^[^\t]*\t/, ""); print; exit }'; }
pickval() { printf '%s' "$1" | tr ',' '\n' | sed -n "s/^$2=//p"; }

# ---------- Bedrock calls ----------
check_region() { [[ "$1" =~ ^[a-z]{2}(-gov)?-[a-z]+-[0-9]$ ]] || fail "'$1' is not an AWS region name (e.g. us-east-1, ap-southeast-1)"; }
fetch_profiles() {  # fetch_profiles KEY REGION -> fills $PROFILES
  local key="$1" region="$2" next="" url page code
  : > "$PROFILES"
  while :; do
    url="https://bedrock.$region.amazonaws.com/inference-profiles?maxResults=1000&typeEquals=SYSTEM_DEFINED"
    [ -n "$next" ] && url="$url&nextToken=$(pyj quote "$next")"
    page="$(mktemp)"
    code="$(curl -s -o "$page" -w '%{http_code}' --max-time 30 -H "Authorization: Bearer $key" "$url" || echo 000)"
    case "$code" in
      200) ;;
      401|403) rm -f "$page"; fail "Bedrock rejected the key in $region ($code). Wrong region, expired key, or missing bedrock:ListInferenceProfiles permission." ;;
      *) rm -f "$page"; fail "could not reach Bedrock in $region (HTTP $code)" ;;
    esac
    next="$(P="$page" "$PY" -c '
import json, io, os
d = json.load(io.open(os.environ["P"], encoding="utf-8"))
with io.open(os.environ["CB_PROFILES"], "a", encoding="utf-8") as f:
    for s in d.get("inferenceProfileSummaries", []): f.write(s["inferenceProfileId"] + "\n")
print(d.get("nextToken") or "")')"
    rm -f "$page"
    [ -n "$next" ] || break
  done
  NPROFILES="$(wc -l < "$PROFILES" | tr -d ' ')"
}
converse() {  # converse KEY REGION MODEL -> prints the reply
  local resp; resp="$(mktemp)"
  curl -s --max-time 90 -o "$resp" -H "Authorization: Bearer $1" -H 'content-type: application/json' \
    -d '{"messages":[{"role":"user","content":[{"text":"Reply with just: OK"}]}],"inferenceConfig":{"maxTokens":300}}' \
    "https://bedrock-runtime.$2.amazonaws.com/model/$(pyj quote "$3")/converse" || true
  pyj reply "$resp"; rm -f "$resp"
}
stored_key() { pyj getkey; }
stored_region() { local r; r="$(pyj get AWS_REGION)"; echo "${r:-us-east-1}"; }

# ---------- picking models ----------
show_picks() {  # show_picks "opus=..,sonnet=..,haiku=.."
  say "Models to pin"
  local f v
  for f in opus sonnet haiku; do
    v="$(pickval "$1" "$f")"
    if [ -n "$v" ]; then ok "$(printf '%-7s %s' "$f" "$v")"; else warn "$(printf '%-7s not pinned' "$f")"; fi
  done
}
choose_pins() {  # choose_pins REGION interactive(0|1) -> sets PICKS
  PICKS="$(CB_REGION="$1" pyj auto)"
  [ -n "$(pickval "$PICKS" opus)$(pickval "$PICKS" sonnet)" ] || fail "no current Claude models visible in $1. Enable them: Bedrock console > Model catalog > Anthropic > submit the use-case form."
  show_picks "$PICKS"
  if [ "$2" = 1 ] && [ "$NON_INTERACTIVE" = 0 ] && ! confirm "  Use these?" y; then
    local f list i a chosen new=""
    for f in opus sonnet haiku; do
      list="$(CB_REGION="$1" pyj candidates "$f")"
      [ -n "$list" ] || { new="$new,$f="; continue; }
      echo; info "$f models:"
      i=0; while IFS= read -r line; do i=$((i+1)); info "$(printf '  %2d) %s' "$i" "$line")"; done <<< "$list"
      info "   0) do not pin (Claude Code picks its default)"
      a="$(ask "  Choose $f" 1)"
      if [ "$a" = 0 ]; then chosen=""
      elif [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -ge 1 ] && [ "$a" -le "$i" ]; then chosen="$(sed -n "${a}p" <<< "$list")"
      else chosen="$(sed -n 1p <<< "$list")"; warn "not a choice - keeping $chosen"; fi
      new="$new,$f=$chosen"
    done
    PICKS="${new#,}"; show_picks "$PICKS"
  fi
}
handle_model_warning() {  # $1 = stale model id or empty
  [ -n "$1" ] || return 0
  warn "settings.json has \"model\": \"$1\", which Bedrock may not resolve for this account."
  if confirm "  Remove it and use the pinned default?" n; then pyj dropmodel >/dev/null; ok "removed"
  else info 'left as is - if sessions fail with "model identifier is invalid", run /model default'; fi
}
restart_note() {
  echo
  if [ "${1:-}" = full ]; then info "Fully QUIT VS Code (Cmd+Q on macOS) and reopen it - a reload is not enough after a key change."
  else info "Start a new Claude Code session to apply it (VS Code: Cmd/Ctrl+Shift+P > Developer: Reload Window)."; fi
}
read_new_key() {  # -> sets KEY
  KEY=""
  if [ -n "$FROM_CONFIG" ]; then
    [ -f "$FROM_CONFIG" ] || fail "not found: $FROM_CONFIG"
    KEY="$(pyj fromconfig "$FROM_CONFIG")"; [ -n "$KEY" ] || fail "no apiKey / AWS_BEARER_TOKEN_BEDROCK field in $FROM_CONFIG"
    ok "key read from $FROM_CONFIG"
  elif [ -n "${BEDROCK_API_KEY:-}" ]; then KEY="$BEDROCK_API_KEY"
  else
    local old; old="$(stored_key)"
    if [ "$NON_INTERACTIVE" = 1 ]; then [ -n "$old" ] || fail "no key: pass --from-config, or run without --non-interactive"; KEY="$old"
    else
      if [ -n "$old" ]; then info "A key is stored ($(mask "$old")). Press Enter to keep it, or paste a new one."
      else info "Paste your Bedrock API key (input is hidden)."; info "Create one: AWS console > Amazon Bedrock > API keys."; fi
      read -rsp "     Key: " KEY </dev/tty; echo
      if [ -z "$KEY" ]; then [ -n "$old" ] || fail "no key entered"; KEY="$old"; ok "keeping the stored key"; fi
    fi
  fi
  KEY="$(printf '%s' "$KEY" | tr -d '[:space:]"'"'")"
  case "$KEY" in ABSK*|bedrock-api-key-*) ;; *) warn "this doesn't look like a Bedrock API key (they start with ABSK or bedrock-api-key-). Continuing anyway." ;; esac
}

# ---------- helper commands in the shell rc files ----------
RC_BLOCK='# >>> claude-bedrock >>>
_claudebedrock() { bash "${CLAUDE_BEDROCK_HOME:-$HOME/.claude-bedrock}/bedrock.sh" "$@"; }
bedrockhelp()      { _claudebedrock help; }
bedrockstatus()    { _claudebedrock status; }
bedrockon()        { _claudebedrock on; }
bedrockoff()       { _claudebedrock off; }
bedrockkey()       { _claudebedrock key; }
bedrockregion()    { _claudebedrock region "$@"; }
bedrockmodels()    { _claudebedrock models; }
bedrockpin()       { _claudebedrock pin "$@"; }
bedrockuse()       { _claudebedrock use "$@"; }
bedrocktest()      { _claudebedrock test "$@"; }
bedrocksetup()     { _claudebedrock setup; }
bedrockuninstall() { _claudebedrock uninstall; }
# <<< claude-bedrock <<<'
rc_targets() {
  local t=()
  # zsh is the macOS default; create its rc if the user has none yet.
  if [ -f "$PROFILE_DIR/.zshrc" ] || [ "$(basename "${SHELL:-}")" = zsh ]; then t+=("$PROFILE_DIR/.zshrc"); fi
  if [ -f "$PROFILE_DIR/.bashrc" ] || [ "$(basename "${SHELL:-}")" = bash ]; then t+=("$PROFILE_DIR/.bashrc"); fi
  [ ${#t[@]} -gt 0 ] || t+=("$PROFILE_DIR/.bashrc")
  printf '%s\n' "${t[@]}"
}
install_helpers() {
  mkdir -p "$TOOL_DIR"
  local self; self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  [ "$self" = "$(cd "$TOOL_DIR" && pwd)/bedrock.sh" ] || cp "$0" "$INSTALLED"
  chmod +x "$INSTALLED"
  local f
  while IFS= read -r f; do CB_BLOCK="$RC_BLOCK" pyj block "$f" add >/dev/null; ok "helper commands installed in $f"; done < <(rc_targets)
}

# =================== commands ===================
cmd_help() {
  echo; echo "$(c 36)claude-bedrock commands$(c 0)"; echo
  while IFS='|' read -r a b; do printf '  %-26s %s\n' "$a" "$b"; done <<'ROWS'
bedrockstatus|Which provider Claude Code uses, region, pinned models, key
bedrockon|Use Amazon Bedrock (restores your saved region and pins)
bedrockoff|Back to your Claude subscription (Bedrock settings are kept)
bedrockkey|Replace the Bedrock API key (hidden input; checked before saving)
bedrockregion <region>|Switch region and re-pin the newest models there
bedrockmodels|List the Claude models your key can call ( * = pinned )
bedrockpin|Re-pin the newest Opus / Sonnet / Haiku
bedrockpin pick|Choose each pinned model from a menu
bedrockpin <family> <id>|Pin one family, e.g. bedrockpin sonnet global.anthropic.claude-sonnet-4-6
bedrockpin <family> none|Unpin one family (Claude Code picks its default)
bedrockuse <id>|Start sessions on any model, e.g. bedrockuse global.anthropic.claude-fable-5-2
bedrockuse default|Back to the pinned default
bedrocktest [family|id]|One tiny test call (default: the pinned Haiku)
bedrocksetup|Run the full setup again
bedrockuninstall|Remove the Bedrock setup and these commands
bedrockhelp|This list
ROWS
  echo; echo "  Settings: $CB_SETTINGS"; echo
}

cmd_status() {
  local s; s="$(pyj status)"
  echo
  if [ "$(field "$s" ON)" = 1 ]; then say "Claude Code provider: Amazon Bedrock"
  elif [ "$(field "$s" APIKEY)" = 1 ]; then say "Claude Code provider: Anthropic API key (ANTHROPIC_API_KEY)"
  else say "Claude Code provider: Claude subscription (your /login account)"; fi
  if [ "$(field "$s" ON)" = 1 ] || [ "$(field "$s" HASSTORE)" = 1 ]; then
    if [ "$(field "$s" ON)" = 1 ]; then info "Bedrock (active):"; else info "Bedrock (saved - bedrockon to use):"; fi
    local r; r="$(field "$s" REGION)"
    info "$(printf '  %-8s %s' region "${r:-(from AWS profile, else us-east-1)}")"
    local f v
    for f in opus sonnet haiku; do
      v="$(printf '%s\n' "$s" | awk -F'\t' -v f="$f" '$1=="PIN" && $2==f {print $3}')"
      info "$(printf '  %-8s %s' "$f" "${v:-(not pinned)}")"
    done
    local where="settings.json (chmod 600)"; [ "$(field "$s" ON)" = 1 ] || where="saved in $CB_STATE"
    info "$(printf '  %-8s %s' key "$(mask "$(field "$s" KEY)")  ($where)")"
  else info "Bedrock: not set up (run bedrocksetup)"; fi
  local m; m="$(field "$s" MODEL)"
  info "$(printf '  %-8s %s' model "${m:-(default)}")"
  [ "$(field "$s" MODELBAD)" = 1 ] && warn "model \"$m\" may not work with the current provider - fix with /model default"
  echo
}

cmd_setup() {
  say "Bedrock API key"
  read_new_key
  local r="$REGION_OPT" cur; cur="$(pyj get AWS_REGION)"
  if [ -z "$r" ]; then
    say "Region"; info "The region your API key was created in (keys are region-scoped)."
    r="$(ask "     AWS region" "${cur:-us-east-1}")"
  fi
  check_region "$r"
  say "Checking the key against Bedrock in $r"
  fetch_profiles "$KEY" "$r"
  ok "key accepted - $NPROFILES inference profiles visible"
  choose_pins "$r" 1
  # Saved only now, after Bedrock accepted the key: a typo never replaces a working key.
  local out; out="$(CB_KEY="$KEY" CB_REGION="$r" CB_PICKS="$PICKS" pyj setup)"
  ok "wrote $CB_SETTINGS (chmod 600, key included)"
  handle_model_warning "$(field "$out" MODEL)"
  if [ "$NO_TEST" = 0 ]; then
    local probe="" f
    for f in haiku sonnet opus; do probe="$(pickval "$PICKS" "$f")"; [ -n "$probe" ] && break; done
    say "Test call to $probe"
    local reply; reply="$(converse "$KEY" "$r" "$probe")"
    if [ -n "$reply" ]; then ok "model replied: $reply"
    else warn "test call failed - listing worked but inference did not; check bedrock:InvokeModel* permissions on the key."; fi
  fi
  [ "$NO_HELPERS" = 1 ] || { say "Helper commands"; install_helpers; }
  echo; say "Done."
  info "1. Fully QUIT VS Code (Cmd+Q on macOS) and reopen it - a reload is not enough."
  info '2. In Claude Code run /status - the provider should read "Amazon Bedrock".'
  info "3. In a NEW terminal type  bedrockhelp  for the switch / key / region / model commands."
  info "Note: WebSearch is not available on Bedrock; WebFetch still works."
}

cmd_on() {
  local out; out="$(pyj on)"
  case "$out" in
    ALREADY*) ok "Bedrock is already on"; cmd_status; return ;;
    NOSTATE*) warn "no saved Bedrock setup - running setup"; cmd_setup; return ;;
  esac
  local m; m="$(field "$out" RESTORED)"; [ -n "$m" ] && ok "restored model $m"
  [ -n "$(stored_key)" ] || warn "no Bedrock key stored - run bedrockkey before your next session"
  handle_model_warning "$(field "$out" MODEL)"
  ok "Bedrock is ON"; restart_note
}

cmd_off() {
  local out; out="$(pyj off)"
  case "$out" in ALREADY*) ok "Bedrock is already off"; cmd_status; return ;; esac
  local m; m="$(field "$out" ASIDE)"; [ -n "$m" ] && ok "set aside model $m"
  if [ -n "${CLAUDE_CODE_USE_BEDROCK:-}" ]; then
    warn "CLAUDE_CODE_USE_BEDROCK is exported in your shell and overrides settings.json - remove it from your shell rc file."
  fi
  ok "Bedrock is OFF - Claude Code uses your Claude subscription again"
  info "Your Bedrock region, pins and key are kept (in $CB_STATE). bedrockon switches back."
  info "If Claude Code asks you to sign in, run /login and choose your Claude account."
  restart_note
}

cmd_key() {
  local r="${REGION_OPT:-$(stored_region)}"; check_region "$r"
  say "New Bedrock API key"; read_new_key
  say "Checking it against Bedrock in $r"; fetch_profiles "$KEY" "$r"
  ok "key accepted - $NPROFILES inference profiles visible"
  local out; out="$(CB_KEY="$KEY" pyj setkey)"; [ -n "$(field "$out" INFO)" ] && info "$(field "$out" INFO)"
  ok "key stored ($(mask "$KEY"))"; restart_note full
}

cmd_region() {
  local r="${A1:-$REGION_OPT}"; [ -n "$r" ] || r="$(ask "     New AWS region" "")"
  check_region "$r"
  local key; key="$(stored_key)"; [ -n "$key" ] || fail "no key stored - run bedrockkey first"
  say "Checking Bedrock in $r"; fetch_profiles "$key" "$r"; ok "$NPROFILES inference profiles visible"
  choose_pins "$r" 0
  local out; out="$(CB_REGION="$r" CB_PICKS="$PICKS" pyj setregion)"; [ -n "$(field "$out" INFO)" ] && info "$(field "$out" INFO)"
  ok "region is now $r"; restart_note
}

need_profiles() {  # -> REGION_NOW, profiles loaded
  REGION_NOW="$(stored_region)"
  local key; key="$(stored_key)"; [ -n "$key" ] || fail "no key stored - run bedrockkey first"
  KEY="$key"; fetch_profiles "$key" "$REGION_NOW"
}

cmd_models() {
  need_profiles
  say "Claude models your key can call in $REGION_NOW   (* = pinned)"
  local pinned; pinned="$(for f in ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL; do pyj get "$f"; echo; done)"
  local list; list="$(pyj claude-ids)"
  [ -n "$list" ] || { warn "none - enable them in the Bedrock console (Model catalog > Anthropic)"; return; }
  while IFS= read -r id; do
    if grep -qxF "$id" <<< "$pinned"; then echo "   * $id"; else echo "     $id"; fi
  done <<< "$list"
}

cmd_pin() {
  need_profiles
  local out
  case "${A1:-}" in
    ""|auto|latest) choose_pins "$REGION_NOW" 0; out="$(CB_PICKS="$PICKS" pyj pins)" ;;
    pick) [ "$NON_INTERACTIVE" = 0 ] || fail "bedrockpin pick needs a terminal"
          choose_pins "$REGION_NOW" 1; out="$(CB_PICKS="$PICKS" pyj pins)" ;;
    opus|sonnet|haiku)
      [ -n "$A2" ] || fail "usage: bedrockpin $A1 <profile-id>   (see bedrockmodels)"
      if [ "$A2" = none ]; then out="$(CB_PICKS="$A1=" pyj pins)"; ok "$A1 unpinned"
      else
        [ "$(pyj has "$A2")" = 1 ] || [[ "$A2" == arn:aws:bedrock:* ]] || fail "'$A2' is not a profile your key can call in $REGION_NOW - see bedrockmodels"
        out="$(CB_PICKS="$A1=$A2" pyj pins)"; ok "$A1 pinned to $A2"
      fi ;;
    *) fail "family must be opus, sonnet or haiku (got '$A1')" ;;
  esac
  [ -n "$(field "$out" INFO)" ] && info "$(field "$out" INFO)"
  restart_note
}

cmd_use() {
  [ -n "$A1" ] || fail "usage: bedrockuse <profile-id | opus | sonnet | haiku | default>   (see bedrockmodels)"
  case "$A1" in
    default|none|opus|sonnet|haiku|opusplan|best) ;;
    arn:aws:bedrock:*) ;;
    *) need_profiles; [ "$(pyj has "$A1")" = 1 ] || fail "'$A1' is not a profile your key can call in $REGION_NOW - see bedrockmodels" ;;
  esac
  local out; out="$(pyj use "$A1")"
  case "$out" in
    CLEARED*) ok "default model cleared - sessions start on the pinned Opus (or Claude Code's default)" ;;
    SET*)     ok "sessions start on $(field "$out" SET)" ;;
    SAVED*)   ok "saved $(field "$out" SAVED) as the Bedrock default - applied on the next bedrockon" ;;
  esac
  restart_note
}

cmd_test() {
  local r key id=""; r="$(stored_region)"; key="$(stored_key)"; [ -n "$key" ] || fail "no key stored - run bedrockkey first"
  case "${A1:-}" in
    opus) id="$(pyj get ANTHROPIC_DEFAULT_OPUS_MODEL)" ;;
    sonnet) id="$(pyj get ANTHROPIC_DEFAULT_SONNET_MODEL)" ;;
    haiku) id="$(pyj get ANTHROPIC_DEFAULT_HAIKU_MODEL)" ;;
    "") for v in ANTHROPIC_DEFAULT_HAIKU_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL; do id="$(pyj get "$v")"; [ -n "$id" ] && break; done ;;
    *) id="$A1" ;;
  esac
  [ -n "$id" ] || fail "nothing pinned to test - run bedrockpin, or pass a profile id"
  say "Test call to $id in $r"
  local reply; reply="$(converse "$key" "$r" "$id")"
  [ -n "$reply" ] && ok "model replied: $reply" || fail "the call failed - try bedrockmodels to check the id, or bedrockkey if the key expired"
}

cmd_uninstall() {
  say "Remove the Bedrock setup"
  local key; key="$(stored_key)"
  pyj uninstall >/dev/null
  ok "Bedrock settings removed from settings.json (your Claude subscription is used again)"
  [ -n "$key" ] && ok "the stored Bedrock key was removed with them"
  local f; for f in "$PROFILE_DIR/.zshrc" "$PROFILE_DIR/.bashrc"; do pyj block "$f" remove >/dev/null; done
  ok "helper commands removed from your shell rc files"
  if [ -d "$TOOL_DIR" ]; then rm -rf -- "${TOOL_DIR:?}"; ok "removed $TOOL_DIR"; fi
  info "This repo folder is untouched - delete it yourself if you no longer need it."
}

case "$CMD" in
  setup) cmd_setup ;;
  help) cmd_help ;;
  status) cmd_status ;;
  on) cmd_on ;;
  off) cmd_off ;;
  key) cmd_key ;;
  region) cmd_region ;;
  models) cmd_models ;;
  pin) cmd_pin ;;
  use) cmd_use ;;
  test) cmd_test ;;
  install) install_helpers ;;
  uninstall) cmd_uninstall ;;
  *) warn "unknown command '$CMD'"; cmd_help; exit 2 ;;
esac
