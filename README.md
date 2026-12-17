**English** | [简体中文](README.zh-CN.md)

# claude-statusline

A two-line status line for Claude Code that shows **what the session actually costs** — priced
with your rates, read straight from the transcript.

<img width="1226" height="97" alt="image" src="https://github.com/user-attachments/assets/fb4aba34-ac15-416a-b1dd-902f91241aec" />


Line 1 is the current turn. Line 2 is the whole session for the current model.

## Why

Claude Code prices every model with its built-in Anthropic table. Ask it about a model it
doesn't know — a gateway alias, a model Anthropic doesn't sell — and it falls back to the Opus
tier, **$5 / $25 / $0.50** per million tokens.

In one real session, that turned a **$1.01** gateway bill into **$47.41** on the `/usage` page.
The token counts were right; only the prices were wrong. This reads the transcript directly and
applies your price table instead.

## Install

```sh
git clone git@github.com:<your-account>/claude-statusline.git
cd claude-statusline
./install_statusline.sh
```

Restart Claude Code. That's it — `install_statusline.sh` is self-contained; no other file is
needed. It writes `~/.claude/statusline.sh`, backs up what it replaces, and merges into
`settings.json` without touching your other keys.

| Flag | Effect |
|---|---|
| `--print` | print the script instead of installing |
| `--uninstall` | remove it and its `settings.json` entry |
| `--force`, `-y` | never ask |

## Set your prices

The installer creates `~/.claude/statusline.prices` with the built-in rates. Edit it to match
your provider — one line per model, USD per **million** tokens:

```sh
# prefix|input|output|cache_read|cache_write
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

The first field is the start of the model id, the one in `[brackets]` on the status line — copy
it rather than retyping. The rest are the input, output, cache-read and cache-write rates;
`cache_write` is separate because writing a cache usually costs more than plain input.

- All five fields are required. A short row doesn't error; the missing rate counts as `0`, so
  the total quietly comes out low.
- No spaces around `|`. Prefixes are case-sensitive and matched in order, so put longer ones
  first.
- Blank lines and lines starting with `#` are skipped.

The file is re-read on the next render, so no restart is needed. `$` means a row matched; `n/a`
means none did.

You don't have to create the file: without it the script uses the table built into it. When the
file exists it replaces that table wholesale rather than adding to it, and the installer only
writes it when it's missing — your edits are never overwritten.

Cost is `(input·p_in + output·p_out + cache_read·p_cr + cache_write·p_cw) / 1e6`.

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

## More

The whole script is inside `install_statusline.sh`; there is no separate source file to keep in
step. `tests/run.sh` extracts that embedded copy and runs 39 checks against it — golden output,
an independent cost cross-check, cache equivalence, performance budgets. Run it after editing
the installer.

Design notes and the release checklist are in [PLAN.md](PLAN.md).

MIT — see [LICENSE](LICENSE).

