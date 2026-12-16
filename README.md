**English** | [简体中文](README.zh-CN.md)

# claude-statusline

A two-line status line for Claude Code that shows **what the session actually costs** — priced
with your rates, read straight from the transcript.

<img width="1197" height="93" alt="image" src="https://github.com/user-attachments/assets/b6e4bc8a-2979-469f-9df9-b03ce8b3c610" />


Line 1 is the current turn. Line 2 is the whole session for the current model.

## Why

Claude Code prices every model with its built-in Anthropic table. Ask it about a model it
doesn't know — a gateway alias, a model Anthropic doesn't sell — and it falls back to the Opus
tier, **$5 / $25 / $0.50** per million tokens.

In one real session, that turned a **$1.01** gateway bill into **$47.41** on the `/usage` page.
The token counts were right; only the prices were wrong. This reads the transcript directly and
applies your price table instead.

## Install

Put this directory on the machine — clone the repository or unpack the archive — then from
inside it:

```sh
chmod +x install_statusline.sh   # only if it is not executable already
./install_statusline.sh
```

Restart Claude Code. That's it — `install_statusline.sh` is self-contained; no other file is
needed. It writes `statusline.sh` into the Claude config directory (`~/.claude`, or
`$CLAUDE_CONFIG_DIR` if you set one), backs up what it replaces, and merges into `settings.json`
without touching your other keys. If you installed under the old name, it
upgrades in place.

| Flag | Effect |
|---|---|
| `--print` | print the script instead of installing |
| `--uninstall` | remove it and its `settings.json` entry |
| `--force`, `-y` | never ask |

## Set your prices

Read this section even if the defaults look usable: the built-in table covers three models, and
a wrong row is worse than a missing one — it prices a whole session at the wrong rate and the
result looks perfectly normal.

### 1. Find the model id

Line 1 starts with the id in brackets:

```
[deepseek-v4.1-flash-1017] 上下文 41% (82.1K/200.0K) ｜ 本轮缓存命中 96.2% ｜ …
```

`deepseek-v4.1-flash-1017` — the text inside the brackets, as printed — is the string that gets
matched. Copy it rather than typing it from memory; gateway suffixes are easy to get wrong.

### 2. Write the file

| When | The file is |
|---|---|
| `CLAUDE_STATUSLINE_PRICES` is set | `$CLAUDE_STATUSLINE_PRICES` |
| otherwise `CLAUDE_CONFIG_DIR` is set | `$CLAUDE_CONFIG_DIR/statusline.prices` |
| otherwise | `~/.claude/statusline.prices` |

One line per model, five fields separated by `|`, USD per **million** tokens:

```sh
# prefix|input|output|cache_read|cache_write
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

| # | Field | `usage` counter | What goes there |
|---|---|---|---|
| 1 | `prefix` | — | the start of the model id |
| 2 | `input` | `input_tokens` | price of a normal prompt token |
| 3 | `output` | `output_tokens` | price of a generated token |
| 4 | `cache_read` | `cache_read_input_tokens` | price of a cache **hit** |
| 5 | `cache_write` | `cache_creation_input_tokens` | price of writing into the cache |

`cache_write` is not a second input rate: most vendors charge a premium for it (1.25× input on
Anthropic), some charge the input rate, and it is a separate column for exactly that reason.

Things that bite:

- **Exactly five fields.** A short row is accepted and the missing rates become `0` —
  `glm-5|0.98` makes output and cache free and quietly understates the total. Extra fields are
  not rejected either, but don't rely on it.
- **No spaces around `|`.** `glm-5 | 0.98` never matches. No tabs, no trailing spaces either.
- **Matching is a raw, case-sensitive prefix test**, first match wins. `DeepSeek-V4` does not
  match `deepseek-v4`. Put longer prefixes first — `deepseek-v4.1-flash` before `deepseek-v4`.
- Blank lines and lines whose first character is `#` are skipped.

### 3. Check it

No restart needed: the file is read on every render, so the next prompt redraws the bar.

- a `$` figure → one of your rows matched;
- `n/a` → nothing matched (a typo in the prefix, or the file is empty / comments only).

### What the file replaces

The file **replaces** the built-in table wholesale; it does not extend it. That is deliberate —
mixing your rates with a fallback for the models you forgot produces totals that are wrong in a
way nobody can see. The installer never writes this file, so it survives reinstalls and
upgrades.

| State | Prices used |
|---|---|
| no file at all | the built-in table below |
| file exists, no row matches the model | none → `n/a` |
| file exists, a row matches | that row only |

Built-in defaults — a fallback for people who never create the file, not a recommendation:

```
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

Cost is `(input·p_in + output·p_out + cache_read·p_cr + cache_write·p_cw) / 1e6`.

### Worked example

With the `deepseek-v4.1-flash` row above, a session whose line 2 reads 1.0M input, 0.2M output,
30M cache read and 2.0M cache write costs

```
1.0·0.21 + 0.2·0.84 + 30·0.0042 + 2.0·0.21 = 0.21 + 0.168 + 0.126 + 0.42 = $0.924
```

The 30M cache reads are 90% of the tokens and 14% of the bill — the contrast this whole thing
exists to show.

### When the number looks wrong

1. `echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline.prices"` — is that the file you edited?
   A `CLAUDE_CONFIG_DIR` you forgot about is the usual cause.
2. Check that the file is readable by the user Claude Code runs as: an unreadable file is
   ignored, and you silently fall back to the built-in table.
3. Compare the row's prefix with the id in brackets on line 1, character by character.
4. `awk -F'|' '/^#/ {next} NF && NF != 5 {print NR": "NF" fields"}' <file>` — anything it
   prints has the wrong number of fields.
5. `$0.000000` in a session that clearly burned tokens: check for a short row first (missing
   rates are zero), then check that `transcript_path` from the payload is readable.

## What the two lines say

- **Turn** — assistant messages after the user message whose `promptId` matches the payload,
  falling back to the last real user message (tool results and meta messages don't count).
- **Session** — every assistant message for the current model, sub-agents included, because
  they're billed too.
- **Cache hit** — `cache_read / (input + cache_read + cache_write)`.

One row per `message.id`: the transcript writes a placeholder row per response, and counting
those too would inflate the cost 24×. The one caveat is compaction — Claude Code's own ledger
never rolls back, so after a compaction it drifts above the transcript. Before one, they agree
to the cent.

## Requirements

`bash` 3.2+, `jq`, `awk`, `grep`, `tail`, `head`, `stat`. No network, no API keys.

## Performance

`grep` prefilter → one streaming `jq` pass → one `awk` pass, with a row cache keyed on
device+inode and size. A warm render is ~30 ms even on a 50 MB transcript.

## Uninstall

```sh
./install_statusline.sh --uninstall
```

## Files

`install_statusline.sh` is the whole project: installer and status line in one file, so there is
no second source copy to keep in step. `--print` dumps the exact script that would be installed,
which is also the easiest way to diff two versions.

MIT.
