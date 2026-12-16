# claudecode-costline
Two-line Claude Code status line that prices the session at your own gateway rates, not Anthropic list price.

**English** | [简体中文](README.zh-CN.md)

# claude-statusline

A two-line status line for Claude Code that shows **what the session actually costs** —
computed from the transcript with *your* prices — plus context usage, cache hit rate and
per-turn token counts.

```
[deepseek-v4.1-flash-1017] 上下文 43% (85.1K/200.0K) ｜ 本轮缓存命中 97.5% ｜ 本轮 ↑205.6K ↓150 (3 次) ｜ 本轮费用 $0.002039
累计输入 5.1K ｜ 累计输出 150 ｜ 缓存 读200.5K 写0 ｜ 命中 97.5% ｜ 累计费用 $0.002039 ｜ 3 次请求
```

Line 1 is the current turn: context fill, cache hit rate, tokens and cost since you hit
enter. Line 2 is the whole session for the current model. (These two lines are from
`tests/fixtures/placeholder.jsonl`, a three-request session, which is why both costs are
identical.)

One file installs everything: `install-statusline.sh` writes `~/.claude/statusline.sh`,
wires it into `settings.json`, and leaves the rest of your config alone.

---

## Why

Claude Code shows its own `$cost` figure, but it prices every model with its built-in
Anthropic price table. If you run through a gateway, a proxy, or a model Anthropic doesn't
sell, that number is not your bill.

In one real session of this repo's author, Claude Code's ledger reported **$17.105312** for
`deepseek-v4.1-flash-1017`. The same token counts at $5 / $25 / $0.50 per million — Opus
rates — come to exactly that figure, to the cent. At the gateway's rates they come to
**$0.45**, about 38× less. Claude Code was not wrong about the tokens; it was charging
DeepSeek at Opus prices.

This status line reads the transcript directly and applies *your* price table, so the
number on screen is the one you would be invoiced for.

## Quick start

```sh
git clone <repo-url> claude-statusline
cd claude-statusline
./install-statusline.sh
```

Restart Claude Code. That's it.

`install-statusline.sh` carries a copy of the script it installs, so it is the only file you
need to copy to another machine.

Useful flags:

| Flag | Effect |
|---|---|
| `--print` | print the script instead of installing it |
| `--uninstall` | remove `statusLine` from settings and delete the script |
| `--force`, `-y` | non-interactive; accept replacements |
| `--help` | usage |

The installer:

- backs up an existing `statusline.sh` before replacing it (`statusline.sh.bak.<epoch>`),
  and does nothing at all if the file already matches the bundled script;
- warns before replacing a `statusLine` that points somewhere else;
- merges into `settings.json` instead of replacing the object, so `padding`,
  `refreshInterval` and `hideVimModeIndicator` survive;
- tolerates a `settings.json` with `//` and `/* */` comments, and refuses cleanly — without
  leaving temp files behind — if the JSON is broken;
- quotes the command when the path contains spaces or shell metacharacters (Claude Code
  runs `statusLine.command` through a shell);
- honours `CLAUDE_CONFIG_DIR`.

## Requirements

`bash` 3.2+, `jq`, `awk`, `grep`, `tail`, `head`, `stat`. No other dependencies; no network
access; no API keys.

## Configuring prices

Prices live in the installed script, at the top:

```sh
# USD per million tokens; matched by model-name prefix, first match wins.
# prefix|input|output|cache_read|cache_write
PRICE_TABLE='
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
'
DEFAULT_PRICE=''      # prefix|in|out|cache_read|cache_write, or empty for none
```

- The model id from the payload (`model.id`) is matched against each prefix with
  `"$MODEL" == "$prefix"*`; the first hit wins, so put the longer prefix first.
  `deepseek-v4.1-flash-1017` matches the `deepseek-v4.1-flash` row.
- `DEFAULT_PRICE` is used when nothing matches. Leave it empty and the cost becomes `n/a`
  instead of a misleading `$0.000000`.
- Edit the table in place and restart Claude Code. Re-running the installer would overwrite
  your table, so only do that when you want to update the script itself.

Cost is `(input·p_in + output·p_out + cache_read·p_cr + cache_write·p_cw) / 1e6`, the same
arithmetic Claude Code uses for its ledger.

## What the two lines mean

**Turn** — assistant messages after the user message whose `promptId` matches the
payload's `prompt_id`. If that id can't be found, it falls back to the last user message
that is not `isMeta` and carries real text (as opposed to a `tool_result`).

**Session** — every assistant message in the transcript for the current model, including
sub-agents (`isSidechain: true`), because sub-agents are billed too.

Within a turn the two lines disagree; at the end of a single-turn session they match.

`缓存命中` is `cache_read / (input + cache_read + cache_write)`, i.e. the share of prompt
tokens that were served from cache. It is not the same as "cache read ÷ all tokens
including output", which is why it differs from numbers some other tools print.

Context comes from `context_window.used_percentage`; if that is missing or zero it is
derived from `total_input_tokens / context_window_size`. The colour thresholds are 50%,
70% and 85%.

## Correctness

The transcript is written by the client as the response streams, which produces two rows
per API response:

```json
{"message":{"id":"m1","stop_reason":null, "usage":{"input_tokens":100000,"output_tokens":0, ...}}}
{"message":{"id":"m1","stop_reason":"end_turn","usage":{"input_tokens":2000,"output_tokens":50,...}}}
```

The first is a placeholder holding the estimated prompt size and no output. Counting both
inflates the cost of the `placeholder` fixture from `$0.002039` to `$0.048239` — 24×. This
script keeps **one row per `message.id`**, prefers the row with a `stop_reason` (or nonzero
output), and breaks ties by the larger token total.

That rule reproduces the ledger exactly on a clean session: with Opus prices in
`PRICE_TABLE`, this script returns `$0.094545` and `$0.442754` for the two models in a test
session, and the transcript's own `cost.total_cost_usd` ledger gives the same two numbers.
The sum of per-turn costs equals the session cost.

One caveat, found by comparing against real sessions: the ledger is accumulated
client-side and is never rolled back by **compaction**, while the transcript is rewritten to
drop the compacted turns. After a compaction the two drift apart — in a test session with 6
compactions the ledger showed 11.83M cache-read tokens against 11.70M in the transcript,
and with 10 compactions 71.01M against 69.31M. Before any compaction the two agree exactly.
The status line always shows what the transcript holds, which is what the next request is
billed against.

`tests/run.sh` checks the arithmetic without trusting the implementation: each fixture is
also aggregated by an independent jq expression, and the two costs must agree. Golden
outputs for every fixture/prompt-id combination are committed, so any change in behaviour
shows up as a diff.

```sh
tests/run.sh              # correctness, cache, performance
tests/run.sh --no-perf    # skip the timing assertions
tests/run.sh --update     # re-bless the golden outputs
```

Fixtures: `placeholder` (duplicate rows), `mixed` (two models + a sidechain), `toolresult`
(tool results and meta messages must not count as user turns).

## Performance

The status line runs on every event, so it has to stay out of the way.

- A single `grep` prefilters the transcript to `assistant`/`user` lines (tolerating
  `"type": "assistant"` with a space) before `jq` sees anything; one streaming `jq` pass
  turns them into a compact row file; one `awk` pass does all the aggregation, formatting
  and pricing.
- The row file is cached in `${TMPDIR:-/tmp}/claude-statusline-$UID` (mode `700`) and
  validated with device+inode and size. When the transcript grows, only the new lines are
  parsed and appended.
- The twelve output values are memoised against the file identity and size, the model, the
  turn id and the price row, so repeated renders within one turn do no work at all.

Measured on this machine (`/usr/bin/time`, gawk 4.2):

| Transcript | Old script | Cold | Warm |
|---|---|---|---|
| 20 MB real, 5.2k lines | 0.45 s | 0.33 s | **0.03 s** |
| 52 MB synthetic, 60k lines | 1.46 s | 1.75 s | **0.03 s** |
| 20 MB, one appended message | — | — | 0.07 s |

The cold column is a full rebuild, which happens once per transcript; warm is every render
after that. Cold is only faster when the prefilter actually skips lines — a real transcript
is ~55% metadata, the synthetic one is 100% assistant rows, so there the prefilter is pure
overhead and the streaming parse costs about what the old `jq -s` did but with 50× less
memory (3 MB vs 176 MB). Warm is 15–50× faster than the old script in every case, and warm
is what you see on screen.

## Environment variables

| Variable | Effect |
|---|---|
| `CLAUDE_STATUSLINE_NO_CACHE=1` | bypass both caches and scan every time |
| `CLAUDE_STATUSLINE_CACHE_DIR=/path` | put the cache somewhere else (e.g. a tmpfs) |
| `CLAUDE_STATUSLINE_DEBUG=1` | save the last payload to `$TMPDIR/claude_statusline_payload.json` |

You can also set `refreshInterval` in `settings.json` to re-render on a timer (seconds,
minimum 1); the installer preserves it. Without it the line updates on events only.

## Known limits

- **One model at a time.** The cost covers the model in the payload. A session that switches
  models shows only the current model's numbers; the previous model's spend is still in the
  transcript but not on the line.
- **Estimated prompt rows.** If a response is interrupted before its real row is written,
  the placeholder is the only row for that id and its input count is based on an estimate.
- **In-place rewrite.** Cache invalidation uses device+inode and size, so a transcript
  rewritten in place to exactly the same size with different contents would serve a stale
  render. Appending, truncating and replacing the file are all detected.
- **Very long transcripts.** Cold renders scale with transcript size; a 50 MB transcript
  takes a couple of seconds the first time and is instant afterwards. The status line is
  aborted by Claude Code if you type while it runs.
- **Locale.** The script sets `LC_ALL=C` so number formatting and regex classes don't change
  under other locales.

## Uninstall

```sh
./install-statusline.sh --uninstall
```

Removes `statusLine` from `settings.json` (only if it points at this script), backs up the
settings first, then deletes the script. It never touches any other key.

## Layout

```
install-statusline.sh   single-file installer; embeds statusline.sh
statusline.sh           the status line itself (installed to ~/.claude/statusline.sh)
tests/run.sh            correctness + cache + perf suite
tests/fixtures/         transcripts covering the tricky cases
tests/expected/         golden output per fixture
PLAN.md                 design notes and the release checklist
```

**Why two scripts?** `install-statusline.sh` is self-contained — it carries the whole script
inside it, so a user needs exactly one file to install. `statusline.sh` is the editable source
used during development: you edit it, run the tests, then sync it into the installer.
`tests/run.sh` extracts the embedded copy and asserts it is byte-identical to
`statusline.sh`, so the two can't drift apart silently. If you only want to install, ignore
`statusline.sh`.

## License

MIT. See `LICENSE`.
