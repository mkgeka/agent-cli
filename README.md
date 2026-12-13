# agent-cli

A command-line coding and DevOps assistant that runs on **Amazon Bedrock**. One self-contained
binary for **macOS on Apple Silicon (arm64)**. No Python, no Node, nothing else to install.

It can read and edit files, run shell commands, use git, fetch web pages and (optionally) search the
web. You can use it in a terminal or inside an editor such as Zed.

## Why agent-cli?

Most AI coding assistants send your source code, terminal output and sometimes your secrets to a closed
model that a vendor runs. agent-cli is built for teams and individuals who cannot, or do not want to, do that.

![How agent-cli works: your Mac sends prompts and file excerpts only to open-weight models in your own AWS account, the model developers have no data path, and private data center support is planned](assets/agent-cli-architecture.png)

*Your code stays on your Mac and in your own AWS account. The model only suggests actions; agent-cli runs them on
your machine after you approve. Private data center support (dashed) is planned for a future release.*

- **It uses open-weight models.** The default models, DeepSeek V3.2 and Qwen3-32B, have publicly released
  weights. That means they are not tied to one vendor's service: the same models can run on infrastructure
  you control, including a **private data center** (support for that is planned; see the disclaimer below),
  and their behaviour can be pinned and inspected rather than changing under you. Among the models Bedrock
  offers, the model is a setting (`AGENT_CLI_MODEL_ID`), not hard-coded.
- **Your data stays in your own cloud account.** Today the models are served by Amazon Bedrock inside the
  AWS account and region you choose. Access is controlled by your own IAM permissions, usage shows up in your own
  AWS monitoring (for example CloudWatch metrics per model), and you can reach Bedrock over [VPC endpoints (AWS PrivateLink)](https://aws.amazon.com/bedrock/security-compliance/)
  so traffic does not cross the public internet. Your prompts are not sent to the companies that built the models.
  AWS documents that Bedrock does not share your prompts and completions with model providers and does not use
  them to train models; see AWS's [data retention](https://docs.aws.amazon.com/bedrock/latest/userguide/data-retention.html)
  page for the details of what it may keep.
- **Built so the model can be moved to a private data center.** Because the models are open-weight, they can
  be hosted on your own hardware, for example with Ollama, vLLM or llama.cpp. Every model request in agent-cli
  goes through just two functions on a single client object, so pointing it at such a server means adding one
  translation layer for the model API (Ollama and most similar servers speak an OpenAI-compatible protocol).
  The agent loop, the tools and the safety checks do not need to change.
  > **Disclaimer: planned for a future release, not available today.** This release talks to Amazon Bedrock
  > only and cannot connect to Ollama or any other self-hosted model server. Support for private
  > data-center models is planned and will be added in a future release; no date is committed. It is a piece
  > of development work, not a setting you can switch on.

  When it arrives, expect to pick a model that supports tool calling well and to size your hardware for its
  context window; smaller local models are noticeably less reliable at multi-step tool use.
- **Small and auditable.** One binary that you can checksum, no background service, no accounts, no telemetry.
  Everything it keeps (settings, history, notes, logs) is a plain file in your home folder, and every tool
  call is recorded in a local trace so you can review exactly what it did.
- **Guardrails by default.** It asks before it edits files or runs commands, keeps file tools inside the
  project folder, refuses to fetch local or private network addresses, and stops when it detects it is stuck
  in a loop.
- **Lower cost.** Open models are typically much cheaper per token than top closed models, and
  they run on your existing AWS bill (and credits where they apply).

**The trade-off:** open models can be less reliable than the best closed models at judgement calls, such as
knowing when to stop and ask. Keep the permission prompts on, review changes before you commit them, and
avoid `-y` on anything you cannot afford to have changed.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/mkgeka/agent-cli/main/install.sh | bash
```

Prefer to read the script first?

```bash
curl -fsSL https://raw.githubusercontent.com/mkgeka/agent-cli/main/install.sh -o install.sh
less install.sh
bash install.sh
```

The installer checks your Mac and your AWS credentials, downloads the binary, **verifies its SHA-256
checksum**, installs it to `~/.local/bin/agent-cli` (no `sudo`) and adds that folder to your `PATH`.
Open a new terminal afterwards. Options: `--version TAG`, `--skip-aws-check`, `--no-path`, `--uninstall`.

## Requirements

| Requirement | Details |
|---|---|
| Mac | Apple Silicon (M1 or newer). Intel Macs and Rosetta terminals are not supported. |
| macOS | **26 or newer** (the binary is built on macOS 26). |
| Internet | HTTPS access to AWS Bedrock. Web fetch and search need general HTTPS access. |
| AWS account | With credentials configured (see below). **Every request goes to Bedrock, so the agent cannot work without them.** |
| Bedrock models | `deepseek.v3.2` (main model) and `qwen.qwen3-32b-v1:0` (small helper model) must be available to your account in your region. The default region is `us-east-1`. |
| Disk | About 26 MB for the binary plus about 65 MB for an unpacked copy in `~/.cache/agent-cli/<version>/` (created on first launch). |
| Tools used by the agent | `zsh` and `git` (both ship with macOS / Xcode Command Line Tools). Optional: the AWS CLI, only if you want the installer to verify your credentials. |
| Optional | A Gemini API key, to enable `web_search`. |

### AWS credentials

Any normal AWS credential source works: environment variables, `~/.aws/credentials`, an AWS SSO or
role profile, or an instance/container role.

```bash
aws configure                                   # access keys (needs the AWS CLI: brew install awscli)
aws configure sso && aws sso login --profile NAME && export AWS_PROFILE=NAME
```

Credentials are **never** stored in `settings.json`. The agent uses the standard AWS credential chain.

### Minimal IAM permissions

The agent only needs to invoke the two models. Replace the region if you use a different one:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"],
      "Resource": [
        "arn:aws:bedrock:us-east-1::foundation-model/deepseek.v3.2",
        "arn:aws:bedrock:us-east-1::foundation-model/qwen.qwen3-32b-v1:0"
      ]
    }
  ]
}
```

### Cost note

You pay Bedrock's normal per-token price for the models you configure. The agent sends the whole
conversation on each step, so long sessions use many input tokens. `!status` shows the token totals for
the current session. Be careful before changing the model IDs: some Bedrock models (for example Anthropic
models bought through AWS Marketplace) are billed separately and may not be covered by AWS credits.

## First run

The first launch takes about 10 seconds (the app unpacks itself once). After that it starts in
about 0.1 seconds. The first run also creates these folders in your home directory:

| Path | What it is |
|---|---|
| `~/.agent-cli/config/settings.json` | Your settings (see below). Created once, never overwritten. |
| `~/.agent-cli/skills/` | Built-in command files (`!init`, `!architecture`, `!python-style`). Your edits are kept. |
| `~/.agent-cli/sessions/` | Saved conversations for editor integrations. |
| `~/.agent-cli/memory/` | Per-project notes the agent saves about your projects. One plain-text file per project, safe to edit or delete. |
| `~/.agent-cli/logs/` | One trace file per run (every tool call). The newest 20 are kept. |
| `~/.cache/agent-cli/` | The unpacked copy of the app. Safe to delete; it is recreated on the next launch. |

## Using it

```bash
agent-cli                     # interactive session
agent-cli -p "your prompt"    # run one prompt, then exit
agent-cli -y                  # auto-approve every tool call (no confirmation prompts)
agent-cli --acp               # editor integration over stdio (for example Zed)
```

Without `-y`, the agent asks before it edits files, runs commands or contacts the network. **`-y`
lets the model run shell commands without asking. Use it only in a project and an environment you are
happy to let it change.**

In a session, anything starting with `!` is a command:

| Command | What it does |
|---|---|
| `!status` | Token usage and context size for this session (no AI call). |
| `!compact` | Summarise older conversation to free up context. |
| `!init` | Write an `AGENT.md` describing the current project. |
| `!architecture` | Write a detailed `ARCHITECTURE.md`. |
| `!python-style` | Review Python code against a style checklist. |

To use it in Zed, add this to `~/.config/zed/settings.json`:

```json
"agent_servers": {
  "agent-cli": { "type": "custom", "command": "/Users/YOU/.local/bin/agent-cli", "args": ["--acp"] }
}
```

### Visual Studio Code

There are two ways to use agent-cli in VS Code.

**Option 1: the integrated terminal (simplest).** Open your project folder in VS Code, open the terminal
(`` Ctrl+` ``) and run `agent-cli`. The agent works in that folder, exactly as in a normal terminal.

**Option 2: chat inside VS Code with the "ACP Client" extension.** VS Code has no built-in support for
the Agent Client Protocol (the way agent-cli talks to editors), so you need a third-party extension.
The one documented here is [ACP Client](https://marketplace.visualstudio.com/items?itemName=formulahendry.acp-client)
(`formulahendry.acp-client`, [source](https://github.com/formulahendry/vscode-acp)). It needs VS Code 1.85
or newer, and its README also lists Node.js 18+ as a requirement.

1. Install the extension: open the Extensions view (`Cmd+Shift+X`), search for **ACP Client**, click
   **Install**. (Or from a terminal: `code --install-extension formulahendry.acp-client`.)
2. Open the **ACP** icon in the Activity Bar and click **+** in the Agents view
   (or run **ACP: Add Agent Configuration** from the Command Palette, `Cmd+Shift+P`).
   Follow its prompts, using the name `agent-cli`, the full path to the program as the command (for
   example `/Users/YOU/.local/bin/agent-cli`; do not use `~`) and the argument `--acp`.
3. Or add it by hand: open **Preferences: Open User Settings (JSON)** and add

   ```json
   "acp.agents": {
     "agent-cli": {
       "command": "/Users/YOU/.local/bin/agent-cli",
       "args": ["--acp"],
       "env": { "AWS_PROFILE": "default", "AWS_REGION": "us-east-1" }
     }
   }
   ```

4. Click **agent-cli** in the Agents view to connect, then chat in the panel (`Cmd+Shift+A` opens it).
   Use the same `!` commands as in the terminal (`!status`, `!compact`, `!init`, ...).

Tips:

- **Use the full path in `command`.** VS Code started from the Dock or Spotlight does not read your
  shell profile, so `~/.local/bin` may not be on its `PATH`. (The extension's README says agents must be on
  the `PATH` or run through `npx`; a full path should also work, but the extension does not document it.
  If it does not, start VS Code from a terminal with `code .`.)
- **Use the `env` block for AWS settings.** VS Code launched from the Dock does not inherit environment
  variables from your shell either. Credentials in `~/.aws/` and SSO sessions are found automatically; a
  profile or region you normally `export` must be set here.
- **Keep permission prompts on.** The extension's setting `acp.autoApprovePermissions` is `ask` by default,
  so you approve file edits and shell commands. `allowAll` is the same as running `agent-cli -y`.
- The agent's file tools are limited to the folder VS Code gives it (the open workspace, or
  `acp.defaultWorkingDirectory` if you set one).
- To see what is being exchanged, run **ACP: Show Log** from the Command Palette.

## settings.json

Location: `~/.agent-cli/config/settings.json` (created on first run with mode `600`, because it can
hold an API key). Use a different file with `AGENT_CLI_SETTINGS_FILE=/path/to/file.json`.

**Order of precedence for every setting:** environment variable, then `settings.json`, then the
built-in default. The keys in the file use exactly the same names as the environment variables.

The file has two sections, `chat` (models and keys) and `agent` (behaviour limits). This is what the
first run writes; the `agent` section starts empty, which means "use the defaults":

```json
{
  "chat": {
    "AGENT_CLI_MODEL_ID": "deepseek.v3.2",
    "AGENT_CLI_LITE_MODEL_ID": "qwen.qwen3-32b-v1:0",
    "AGENT_CLI_MAX_OUTPUT_TOKENS": "8192",
    "AGENT_CLI_CONTEXT_TOKEN_BUDGET": "150000",
    "GEMINI_API_KEY": "",
    "GEMINI_SEARCH_MODEL": "gemini-3.8-flash"
  },
  "agent": {}
}
```

Values are normally written as strings. Numbers and `true` / `false` also work.

### `chat` section: models and keys

| Key | Default | Meaning |
|---|---|---|
| `AGENT_CLI_MODEL_ID` | `deepseek.v3.2` | The main model that does the work. Use the bare Bedrock model ID (no `us.` prefix for DeepSeek or Qwen). |
| `AGENT_CLI_LITE_MODEL_ID` | `qwen.qwen3-32b-v1:0` | A smaller, cheaper model used for small subtasks, conversation summaries and the memory check. |
| `AGENT_CLI_MAX_OUTPUT_TOKENS` | `8192` | Maximum length of one reply. Lower it if you switch to a model with a smaller output limit. |
| `AGENT_CLI_CONTEXT_TOKEN_BUDGET` | `150000` | How much conversation to keep before older tool output is trimmed and then summarised. The default fits a 160K-token model. |
| `GEMINI_API_KEY` | empty | Enables `web_search` (Google Search grounding through the Gemini API). **With no key, `web_search` is disabled** and no request is made. `web_fetch` needs no key. |
| `GEMINI_SEARCH_MODEL` | `gemini-3.8-flash` | Gemini model used for `web_search`. |

### `agent` section: behaviour limits

All optional. Leave them out to use the defaults.

| Key | Default | Meaning |
|---|---|---|
| `AGENT_CLI_AUTO_APPROVE` | `false` | `true` is the same as always passing `-y`: no confirmation prompts. **Use with care.** |
| `AGENT_CLI_AUTO_PLAN` | `true` | For fixes and large changes, first write a plan and wait for your approval. Set `false` to skip the planning step (for example in scripts). |
| `AGENT_CLI_MAX_TOOL_ITERS` | `150` | Maximum model/tool steps in one turn. |
| `AGENT_CLI_MAX_CONSECUTIVE_TOOL_FAILURES` | `3` | Stop when the same tool keeps failing on the same target. |
| `AGENT_CLI_MAX_DUPLICATE_TOOL_CALLS` | `3` | Stop when the identical call repeats this many times. |
| `AGENT_CLI_MAX_AUTO_RESCUE_PER_PATH` | `2` | How many automatic recovery attempts a failing file edit gets. |
| `AGENT_CLI_MAX_TASKS_PER_TURN` | `25` | Cap on task-list entries per turn. |
| `AGENT_CLI_EDIT_REGRESSION_CHECK` | `true` | After editing a Python file, run the project's `pytest` suite and undo the edit if it breaks more tests than before. Set `false` for large or slow test suites. |
| `AGENT_CLI_EDIT_REGRESSION_TIMEOUT` | `60` | Seconds allowed for that test run. |
| `AGENT_CLI_LOG_ROTATION_KEEP` | `20` | How many trace files to keep in `~/.agent-cli/logs/`. |

### Old or unknown keys

Keys that are not listed in the two tables above are **ignored**, so a `settings.json` from an earlier
version keeps working and you can delete anything you do not recognise. For example, the old
local-model settings (`AGENT_CLI_LOCAL_MODE`, `AGENT_CLI_LOCAL_MODEL_ID`, `AGENT_CLI_OLLAMA_BASE_URL`,
`AGENT_CLI_OLLAMA_NUM_CTX`) are no longer used: this release always runs on Bedrock and cannot connect to Ollama or other local model
servers yet (see "Why agent-cli?" for how that could be added).

Updating the app never rewrites your `settings.json`. New settings simply use their defaults until you add
them to the file. To start again from the defaults, delete the file and run `agent-cli` once.

### Environment-only settings

These are read from the environment and cannot be set in `settings.json`:

| Variable | Default | Meaning |
|---|---|---|
| `AWS_REGION` | `us-east-1` | Bedrock region. The models must be available there. |
| `AWS_PROFILE` | none | Which AWS profile to use. |
| `AGENT_CLI_WORKSPACE_ROOT` | current folder | The folder the file tools are confined to. |
| `AGENT_CLI_SETTINGS_FILE` | `~/.agent-cli/config/settings.json` | Use a different settings file. |
| `AGENT_CLI_SHELL` | `zsh` | Shell used for the `run_bash` tool. |
| `AGENT_CLI_LOG_DIR`, `AGENT_CLI_SESSIONS_DIR`, `AGENT_CLI_SKILLS_DIR`, `AGENT_CLI_MEMORY_DIR` | under `~/.agent-cli/` | Move any of those folders. |

### Examples

Use a different AWS region for one run:

```bash
AWS_REGION=us-west-2 agent-cli
```

Turn on web search, permanently, by adding a key to the file (keep the file private; it is created with
mode `600`):

```json
"GEMINI_API_KEY": "your-key-here"
```

Run non-interactively in a script, with no plan step:

```bash
AGENT_CLI_AUTO_PLAN=false agent-cli -y -p "run the tests and summarise failures"
```

## Privacy and safety

- Your prompts and the contents of the files and command output the agent reads are sent to AWS Bedrock.
  The agent has no telemetry of its own.
- `web_search` (only when you set a Gemini key) sends your search query to Google. `web_fetch` makes a
  plain request to the URL you or the model ask for, and refuses local and private network addresses.
- File tools are confined to the workspace folder. **Shell commands are not:** they run as you. Read what
  it asks to run, or work in a throwaway folder or container when you use `-y`.
- Never put secrets in prompts or project files you do not want sent to a model.

## Updating and uninstalling

Update by running the installer again (the previous version is kept as `~/.local/bin/agent-cli.previous`).

```bash
bash install.sh --uninstall      # removes the binary; keeps ~/.agent-cli
rm -rf ~/.agent-cli ~/.cache/agent-cli   # also remove your settings, history and the unpacked app
```

## Troubleshooting

| Symptom | Fix |
|---|---|
| `No AWS credentials found` | Configure credentials (see above) and run the installer again. |
| `AccessDeniedException` or "model not available" | Enable the two models for your account and region in Bedrock, and check the IAM permissions above. |
| `ExpiredToken` / SSO errors | Run `aws sso login --profile NAME` again, then retry. |
| `agent-cli: command not found` | Open a new terminal, or run `export PATH="$HOME/.local/bin:$PATH"`. |
| macOS says the app cannot be opened (unidentified developer) | The installer clears the download flag for you. If you copied the file by hand: `xattr -d com.apple.quarantine ~/.local/bin/agent-cli`. |
| It says it needs macOS 26 | This build only runs on macOS 26 or newer. |
| `web_search is disabled: no Gemini API key` | Add `GEMINI_API_KEY` to `settings.json` (or set it as an environment variable). |
| VS Code: the agent will not connect, or reports missing AWS credentials | Use the full path in `command`, put `AWS_PROFILE` / `AWS_REGION` in the agent's `env` block, or start VS Code from a terminal with `code .` (see the VS Code section). Check **ACP: Show Log**. |
| Very long sessions get slow or expensive | Run `!compact`, or start a new session. |

## For maintainers: publishing a release

1. Build on an Apple Silicon Mac: `./build-nuitka.sh` produces `dist/agent-cli-nuitka`.
2. Name and checksum the files:

   ```bash
   cp dist/agent-cli-nuitka agent-cli-macos-arm64
   shasum -a 256 agent-cli-macos-arm64 > agent-cli-macos-arm64.sha256
   ```

3. Upload **both** files as assets of a release (on [github.com/mkgeka/agent-cli/releases](https://github.com/mkgeka/agent-cli/releases) choose **Draft a new release**, or run `gh release create vX.Y.Z agent-cli-macos-arm64 agent-cli-macos-arm64.sha256 --repo mkgeka/agent-cli`).
4. `DEFAULT_REPO` at the top of `install.sh` is already set to `mkgeka/agent-cli`. Publish the script in that repo,
   together with this `README.md` and the `assets/` folder (the README shows `assets/agent-cli-architecture.png`;
   keep the same relative path or the image will not display).
   For another host, users can set `AGENT_CLI_BASE_URL=https://host/path` (the folder holding both files).

Always publish a fresh `.sha256` with every build: the installer refuses to install a file whose checksum
does not match.
