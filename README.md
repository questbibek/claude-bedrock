# Claude Code on Amazon Bedrock

Points Claude Code (the CLI and the VS Code extension) at Amazon Bedrock with a
**Bedrock API key**, and gives you one `bedrock` command to switch back to your
Claude subscription, rotate the key, change region or pick models at any time.

## ⚡ Setup: one line (Windows)

Open **PowerShell** and paste:

```powershell
irm https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1 | iex
```

It walks you through everything in the terminal:

1. Installs **Git** if it is missing
2. Puts this repo in `%USERPROFILE%\claude-bedrock` (or updates it if it is already there)
3. **API key**: copy your key, then just press **Enter**. It is read from the clipboard and
   never shown. Pasting it at the prompt works too.
4. **Region**: the one your key was created in. Press Enter to keep the current one.
5. Checks the key against Bedrock. If Bedrock says no, you can re-enter the key or try
   another region. A key Bedrock rejects is never saved.
6. **Models**: pins the newest Opus, Sonnet and Haiku your account can call, or lets you choose
7. Saves your settings to `%USERPROFILE%\claude-bedrock\.env` and applies them
8. Makes one tiny test call, and puts the `bedrock` command on your PATH

Then **fully quit VS Code and reopen it** (a window reload is not enough) and run
`/status` in Claude Code. The provider should read `Amazon Bedrock`.

**Re-running it is safe.** It keeps everything you set and only asks you to confirm or change it.

**One-shot** (no questions; uses what `.env` already holds):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1))) -Yes
```

> Prefer to look first? Download it, read it, then run it:
> ```powershell
> curl.exe -L -o setup.ps1 https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1
> powershell -ExecutionPolicy Bypass -File .\setup.ps1
> ```

## The `bedrock` command

Open a **new** terminal after setup (PowerShell, cmd or Git Bash) and type `bedrock` for the menu:

```
=== Claude Code on Amazon Bedrock ===
     Now: Amazon Bedrock (ap-southeast-1)

  1) Switch to my Claude subscription
  2) Status
  3) Change API key
  4) Change region
  5) Choose models
  6) Test call
  7) Edit .env in Notepad
  8) Run the full setup again
  9) Update this tool
  0) Quit
```

Or call a command directly:

| Command | What it does |
|---|---|
| `bedrock` | The menu |
| `bedrock help` | List every command with a one-line description |
| `bedrock setup` | Walk through key, region and models again (keeps what you set) |
| `bedrock status` | Which provider Claude Code uses, plus region, models and key (masked) |
| `bedrock on` | Use Amazon Bedrock |
| `bedrock off` | Back to your **Claude subscription**. Your Bedrock settings stay in `.env` |
| `bedrock key` | Replace the API key (checked against Bedrock before it is saved) |
| `bedrock region <region>` | Change region and re-pin the models there, e.g. `bedrock region us-east-1` |
| `bedrock models` | List the Claude models your key can call (`*` = pinned) |
| `bedrock pin` | Re-pin the newest Opus / Sonnet / Haiku |
| `bedrock pin pick` | Choose each pin from a list |
| `bedrock pin sonnet <id>` | Pin one family to a specific model, e.g. `global.anthropic.claude-sonnet-4-6` |
| `bedrock pin sonnet none` | Remove one pin (Claude Code falls back to its own default) |
| `bedrock use <id\|opus\|sonnet\|haiku>` | The model new sessions start on, e.g. `bedrock use global.anthropic.claude-fable-5-2` |
| `bedrock use default` | Clear it again |
| `bedrock test [family\|id]` | Send one tiny test request |
| `bedrock edit` | Open `.env` in Notepad, then apply it |
| `bedrock apply` | Apply `.env` after editing it by hand |
| `bedrock update` | Get the latest version (`git pull`) |
| `bedrock uninstall` | Remove the Bedrock settings, the command and (if you say so) the key |

Add `-Yes` to any command to skip its questions.

After any change, start a new Claude Code session (VS Code: **Ctrl+Shift+P →
Developer: Reload Window**). After `bedrock on` / `bedrock off` or a new key, fully
restart VS Code.

### Switching away from Bedrock

Claude Code can run on one of three providers. It picks them in this order:

1. **Amazon Bedrock**, when `CLAUDE_CODE_USE_BEDROCK=1` (what `bedrock on` sets)
2. **Anthropic API key**, when an `ANTHROPIC_API_KEY` variable is set
3. **Claude subscription** (Pro / Max / Team), the account you signed in to with `/login`

So switching away from Bedrock always starts with turning it off.

#### Step 1: turn Bedrock off

```
bedrock off
```

(or `bedrock` → **1) Switch to my Claude subscription**)

This sets `CLAUDE_CODE_USE_BEDROCK=0` in `.env` and removes the Bedrock region and model
settings from `~/.claude/settings.json`. Nothing is deleted: your key, region and models
stay in `.env`.

Then **fully quit VS Code and reopen it**. A window reload is not enough.

#### Step 2a: use your Claude subscription

In Claude Code, run `/login` and choose your **Claude account** (claude.ai). Usage counts
against your plan.

#### Step 2b: or use an Anthropic API key (pay as you go)

Create a key at [console.anthropic.com](https://console.anthropic.com) → **API keys**. Then
do one of the following:

- **Sign in**: run `/login` in Claude Code and choose **Anthropic Console**. Nothing to set by hand.
- **Set the key as a variable**: in PowerShell run
  ```powershell
  [Environment]::SetEnvironmentVariable('ANTHROPIC_API_KEY', 'sk-ant-...', 'User')
  ```
  then fully restart VS Code so it picks up the variable.

> An `ANTHROPIC_API_KEY` variable **takes priority over your subscription login**. To go
> back to the subscription later, remove it:
> ```powershell
> [Environment]::SetEnvironmentVariable('ANTHROPIC_API_KEY', $null, 'User')
> ```
> and restart VS Code. This tool never sets or removes `ANTHROPIC_API_KEY`.

#### Step 3: check

```
bedrock status
```

The first line shows which provider Claude Code will use: `Amazon Bedrock`,
`Anthropic API key (ANTHROPIC_API_KEY)` or `Claude subscription (your /login account)`.
In Claude Code, `/status` should show the same.

#### Going back to Bedrock

```
bedrock on
```

Then fully restart VS Code. Your saved key, region and models are used again; there is
nothing to re-enter. Bedrock takes priority over an API key or a subscription login, so
you don't need to undo those.

#### Removing Bedrock for good

```
bedrock uninstall
```

This removes the Bedrock settings from `~/.claude/settings.json`, takes the `bedrock`
command off your PATH and, if you say yes, deletes the key variable and `.env`. To remove
the tool itself, close the terminal and delete `%USERPROFILE%\claude-bedrock`.

## Your settings: `%USERPROFILE%\claude-bedrock\.env`

Setup writes it for you. You can also edit it (`bedrock edit`, or any editor followed by
`bedrock apply`):

```dotenv
# 1 = Claude Code uses Amazon Bedrock, 0 = your Claude subscription
CLAUDE_CODE_USE_BEDROCK=1

# Bedrock API key: AWS console > Amazon Bedrock > API keys
AWS_BEARER_TOKEN_BEDROCK=ABSK...

# The region the key was created in (keys are region-scoped)
AWS_REGION=ap-southeast-1

# Models behind /model opus, sonnet and haiku (empty = Claude Code's default)
ANTHROPIC_DEFAULT_OPUS_MODEL=global.anthropic.claude-opus-...
ANTHROPIC_DEFAULT_SONNET_MODEL=global.anthropic.claude-sonnet-...
ANTHROPIC_DEFAULT_HAIKU_MODEL=global.anthropic.claude-haiku-...

# Model new sessions start on (empty = the pinned Opus)
ANTHROPIC_MODEL=
```

### What goes where

| What | Where | Why |
|---|---|---|
| Everything you set | `%USERPROFILE%\claude-bedrock\.env` | One file to read, edit and keep. Git ignores it. |
| The key | Windows user variable `AWS_BEARER_TOKEN_BEDROCK` | Every app you launch sees it, VS Code included |
| On/off, region, models | `env` block of `~/.claude/settings.json` | Reaches Claude Code only. As user variables, `AWS_REGION` would also change the AWS CLI's region. Backed up before each change (newest 5 kept); nothing else in the file is touched |
| The `bedrock` command | `%USERPROFILE%\claude-bedrock\bin`, on your user PATH | Works in PowerShell, cmd and Git Bash; no profile scripts |

**Never commit the key.** Keep it in `.env` in your profile folder, never in a project's
`.claude/settings.json`, which gets committed with the repo.

Coming from the older `bedrock-setup.ps1`? Just run the one-liner. It reads your old
settings into `.env` and removes the old `bedrock*` helpers from your profiles.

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

## Troubleshooting

**`no key entered` / the key won't paste**: copy the key, then press Enter at the
prompt with nothing typed. Setup reads it from the clipboard.

**`The provided model identifier is invalid`**: run `bedrock status`. If a start model
or a `"model"` line is set to something your region doesn't have, run `bedrock use default`
(or `/model default` in Claude Code).

**`/status` doesn't show the provider you expect**: VS Code wasn't fully restarted.
Quit every window and reopen it. `bedrock status` shows what the settings say and warns
if anything is out of step (fix: `bedrock apply`).

**`bedrock` is not found**: open a new terminal. PATH changes only reach terminals
opened after setup.

**`403` during setup**: wrong region for the key, an expired key, or missing
permissions (see above). Setup lets you re-enter the key or pick another region.

**Only old Claude 3.x models found**: this happens in regions such as
`ap-southeast-1`, where the regional `apac.*` profiles carry only old models.
The current ones are on `global.*`. Setup prefers `global.*` when it exists and sets
`ANTHROPIC_BEDROCK_REGION_PREFIX=global` for you.

## macOS / Linux / WSL

```bash
git clone https://github.com/questbibek/claude-bedrock.git && cd claude-bedrock
bash bedrock-setup.sh
```

This keeps the earlier flow: the key goes in the `env` block of `~/.claude/settings.json`
(`chmod 600`), because apps opened from the macOS Dock never read `~/.zshrc`. After setup,
open a new terminal and type `bedrockhelp`. Its commands are named `bedrockon`,
`bedrockoff`, `bedrockkey`, `bedrockregion`, `bedrockmodels`, `bedrockpin`, `bedrockuse`,
`bedrocktest`, `bedrocksetup` and `bedrockuninstall`. Options: `--region`,
`--from-config path/config.json`, `--no-test`, `--no-helpers`, `--non-interactive`.

## Limits on Bedrock

- **WebSearch is not available**; WebFetch still works.
- `/login` and `/logout` don't apply while Bedrock is on. Authentication is the key.
