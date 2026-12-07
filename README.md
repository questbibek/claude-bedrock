# Claude Code on Amazon Bedrock

One-time setup that points Claude Code (CLI and the VS Code extension) at
Amazon Bedrock using a **Bedrock API key**. Run it once per machine.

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
4. Pin the newest Opus, Sonnet and Haiku it finds
5. Merge everything into `~/.claude/settings.json` (backed up first; nothing else is touched)
6. Make one tiny test call to prove it works

Then **fully quit VS Code and reopen it** (a window reload is not enough), and run
`/status` in Claude Code. The provider should read `Amazon Bedrock`.

A key that Bedrock rejects is never saved, so a typo can't replace a working key.

## Rotate the key

```powershell
.\bedrock-setup.ps1 -KeyOnly          # Windows
```
```bash
bash bedrock-setup.sh --key-only      # macOS / Linux
```

Region and model pins stay as they are.

## Options

| PowerShell | Bash | What it does |
|---|---|---|
| `-Region ap-southeast-1` | `--region ap-southeast-1` | Skip the region prompt |
| `-FromConfig path\config.json` | `--from-config path/config.json` | Read the key from a JSON file (`apiKey` field) instead of pasting it |
| `-KeyOnly` | `--key-only` | Replace the key only |
| `-NoTest` | `--no-test` | Skip the test call |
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

## Where the key is stored

| OS | Location | Why |
|---|---|---|
| Windows | User environment variable `AWS_BEARER_TOKEN_BEDROCK` | Seen by every app you launch, VS Code included. Not in any file. |
| macOS / Linux | `env` block of `~/.claude/settings.json`, `chmod 600` | Apps opened from the macOS Dock never read `~/.zshrc`, so an exported variable would not reach VS Code. |

**Never commit the key.** Keep it in `~/.claude/settings.json` (your home folder),
never in a project's `.claude/settings.json`, which gets committed with the repo.

## Troubleshooting

**`The provided model identifier is invalid`**: your settings have a bare
`"model": "claude-..."` line. Claude Code turns it into the wrong regional
profile, such as `us.anthropic.claude-opus-5`, which your account doesn't have.
Run `/model default` in Claude Code, or rerun the setup and answer **y** when it
offers to remove the line.

**`/status` doesn't show Amazon Bedrock**: VS Code wasn't fully restarted.
Quit every window (Cmd+Q on macOS) and reopen it.

**`403` from the script**: wrong region for the key, an expired key, or missing
permissions (see above).

**Only old Claude 3.x models found**: this happens in regions such as
`ap-southeast-1`, where the regional `apac.*` profiles carry only old models.
The current ones are on `global.*`. The script prefers `global.*` when it
exists and sets `ANTHROPIC_BEDROCK_REGION_PREFIX=global` for you.

## Limits on Bedrock

- **WebSearch is not available**; WebFetch still works.
- `/login` and `/logout` don't apply. Authentication is the key.
