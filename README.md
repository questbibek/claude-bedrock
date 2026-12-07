# Claude Code on Amazon Bedrock

Points Claude Code (the CLI and the VS Code extension) at Amazon Bedrock using a
**Bedrock API key**, and installs small helper commands so you can switch back
to your Claude subscription, rotate the key, change region or pick models at
any time. Run the setup once per machine.

## Setup

**Windows (PowerShell):**
```powershell
powershell -ExecutionPolicy Bypass -File .\bedrock-setup.ps1
```

**macOS / Linux / WSL:**
```bash
bash bedrock-setup.sh
```

The script will:

1. Ask for your Bedrock API key (hidden input; press Enter to keep a stored one)
2. Ask for your region: the one your key was created in
3. Check the key against Bedrock and list the Claude models your account can call
4. Pin the newest Opus, Sonnet and Haiku it finds (or let you choose)
5. Merge everything into `~/.claude/settings.json` (backed up first; nothing else is touched)
6. Make one tiny test call to prove it works
7. Install the `bedrock*` helper commands into your shell profile

Then **fully quit VS Code and reopen it** (a window reload is not enough), and run
`/status` in Claude Code. The provider should read `Amazon Bedrock`.

A key that Bedrock rejects is never saved, so a typo can't replace a working key.

## Helper commands

Open a **new** terminal after setup, then type `bedrockhelp`.

| Command | What it does |
|---|---|
| `bedrockhelp` | List these commands |
| `bedrockstatus` | Which provider is active, plus region, pinned models, key (masked) and default model |
| `bedrockoff` | Switch back to your **Claude subscription**. Bedrock settings are set aside, not deleted |
| `bedrockon` | Switch back to Bedrock with the settings you had before |
| `bedrockkey` | Replace the API key (it is checked before it is saved) |
| `bedrockregion <region>` | Change region, e.g. `bedrockregion us-east-1` |
| `bedrockmodels` | List the Claude models your key can call (`*` = pinned) |
| `bedrockpin` | Re-pin the newest Opus / Sonnet / Haiku |
| `bedrockpin pick` | Choose each pin from a menu |
| `bedrockpin sonnet <id>` | Pin one family to a specific model, e.g. `global.anthropic.claude-sonnet-4-6` |
| `bedrockpin sonnet none` | Remove one pin (Claude Code falls back to its own default) |
| `bedrockuse <id\|opus\|sonnet\|haiku>` | Set the model new sessions start with, e.g. `bedrockuse global.anthropic.claude-fable-5-2` |
| `bedrockuse default` | Clear it again |
| `bedrocktest [family\|id]` | Send one tiny test request |
| `bedrocksetup` | Rerun the full setup |
| `bedrockuninstall` | Remove the Bedrock settings, the helpers and `~/.claude-bedrock` |

After any change, start a new Claude Code session (VS Code: **Ctrl/Cmd+Shift+P →
Developer: Reload Window**). After `bedrockon` / `bedrockoff` a full VS Code restart
is the safest option.

`pin` and `use` also work while Bedrock is off. The change is saved and applied on
the next `bedrockon`.

### Switching back to your Claude subscription

```
bedrockoff
```

Then restart VS Code. If Claude Code asks you to sign in, run `/login` and pick
your Claude account. `bedrockon` brings Bedrock back with the same key, region and
pins.

### Without the helpers

They are thin wrappers. You can call the script directly:

```powershell
.\bedrock-setup.ps1 status            # Windows; any command from the table, minus "bedrock"
.\bedrock-setup.ps1 pin sonnet global.anthropic.claude-sonnet-4-6
```
```bash
bash bedrock-setup.sh off             # macOS / Linux
```

### Git Bash on Windows

The Windows setup also adds the helpers to `~/.bashrc`, so they work in Git Bash
too (they call the PowerShell script). Run `bedrocksetup` from PowerShell, since
it is interactive.

## Setup options

| PowerShell | Bash | What it does |
|---|---|---|
| `-Region ap-southeast-1` | `--region ap-southeast-1` | Skip the region prompt |
| `-FromConfig path\config.json` | `--from-config path/config.json` | Read the key from a JSON file (`apiKey` field) instead of pasting it |
| `-KeyOnly` | `--key-only` | Replace the key only (same as `bedrockkey`) |
| `-NoTest` | `--no-test` | Skip the test call |
| `-NoHelpers` | `--no-helpers` | Don't install the helper commands |
| `-NonInteractive` | `--non-interactive` | No prompts (use with `-FromConfig`) |

## Getting a key

AWS console → **Amazon Bedrock** → **API keys** → create one in the region you
work in. Keys are region-scoped.

The first time an AWS account uses Claude, someone must enable the models:
Bedrock console → **Model catalog** → pick an Anthropic model → submit the
use-case form. Access is granted immediately. Do this once per AWS account.

The key needs these IAM permissions:

```
bedrock:InvokeModel
bedrock:InvokeModelWithResponseStream
bedrock:ListInferenceProfiles
bedrock:GetInferenceProfile
```

## What goes where

| OS | Key | Why |
|---|---|---|
| Windows | User environment variable `AWS_BEARER_TOKEN_BEDROCK` | Seen by every app you launch, VS Code included. Not in any file. |
| macOS / Linux | `env` block of `~/.claude/settings.json`, `chmod 600` | Apps opened from the macOS Dock never read `~/.zshrc`, so an exported variable would not reach VS Code. |

- `~/.claude/settings.json`: the Bedrock settings while Bedrock is on (backups next to it, newest 5 kept)
- `~/.claude-bedrock/state.json`: the set-aside Bedrock settings while it is off (on macOS/Linux this includes the key; the file is `chmod 600`)
- `~/.claude-bedrock/bedrock.ps1` / `bedrock.sh`: the copy the helpers run
- Shell profile: one block between `# >>> claude-bedrock >>>` and `# <<< claude-bedrock <<<`.
  - Windows: `Documents\PowerShell\profile.ps1`, `Documents\WindowsPowerShell\profile.ps1` and `~/.bashrc`.
  - macOS/Linux: `~/.zshrc` and/or `~/.bashrc`.

**Never commit the key.** Keep it in `~/.claude/settings.json` (your home folder),
never in a project's `.claude/settings.json`, which gets committed with the repo.

## Troubleshooting

**`The provided model identifier is invalid`**: your settings have a bare
`"model": "claude-..."` line. Claude Code turns it into the wrong regional
profile, such as `us.anthropic.claude-opus-5`, which your account doesn't have.
Run `/model default` in Claude Code, or `bedrockuse default`.

**`/status` doesn't show the provider you expect**: VS Code wasn't fully
restarted. Quit every window (Cmd+Q on macOS) and reopen it. Run `bedrockstatus`
to see what the settings say. If it warns that `CLAUDE_CODE_USE_BEDROCK` is set in
your environment, remove that variable, because it overrides the settings file.

**`bedrockhelp` is not found**: open a new terminal. On Windows, if PowerShell
refuses to load profiles, run
`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

**`403` from the script**: wrong region for the key, an expired key, or missing
permissions (see above).

**Only old Claude 3.x models found**: this happens in regions such as
`ap-southeast-1`, where the regional `apac.*` profiles carry only old models.
The current ones are on `global.*`. The script prefers `global.*` when it
exists and sets `ANTHROPIC_BEDROCK_REGION_PREFIX=global` for you.

## Limits on Bedrock

- **WebSearch is not available**; WebFetch still works.
- `/login` and `/logout` don't apply while Bedrock is on. Authentication is the key.
