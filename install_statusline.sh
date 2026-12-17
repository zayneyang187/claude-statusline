
#!/usr/bin/env bash
# claude-statusline installer.
#
# Writes the status line script and points settings.json at it, in one step:
#   ./install_statusline.sh            install (or upgrade)
#   ./install_statusline.sh --print    dump the script to stdout, change nothing
#   ./install_statusline.sh --uninstall
#
# Options: --force (never ask), --help
# Overrides: CLAUDE_CONFIG_DIR (default ~/.claude), CLAUDE_STATUSLINE_NO_CACHE
#
# Requires: bash, jq, grep, awk, stat, tail, head
set -uo pipefail

TARGET_NAME="statusline.sh"
FORCE=0
MODE=install

usage() {
    cat <<'USAGE'
claude-statusline installer

Usage:
  install_statusline.sh              install or upgrade
  install_statusline.sh --print      print the statusline script, change nothing
  install_statusline.sh --uninstall  remove it and restore settings.json
  install_statusline.sh --force      never ask for confirmation
  install_statusline.sh --help       this text

Environment:
  CLAUDE_CONFIG_DIR          config directory (default: ~/.claude)
  CLAUDE_STATUSLINE_CACHE_DIR  where parsed rows are cached
  CLAUDE_STATUSLINE_NO_CACHE   set to disable the cache
USAGE
}

for arg in "$@"; do
    case "$arg" in
        --help|-h) usage; exit 0 ;;
        --print) MODE=print ;;
        --uninstall) MODE=uninstall ;;
        --force|-y) FORCE=1 ;;
        *) echo "unknown option: $arg (try --help)" >&2; exit 2 ;;
    esac
done

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TARGET="$CLAUDE_DIR/$TARGET_NAME"
SETTINGS="$CLAUDE_DIR/settings.json"
PRICES="${CLAUDE_STATUSLINE_PRICES:-$CLAUDE_DIR/statusline.prices}"

die() { echo "error: $*" >&2; exit 1; }

emit_script() {
    cat <<'STATUSLINE_SCRIPT_EOF'
#!/usr/bin/env bash
# claude-statusline: model | context | turn usage | session usage
# Requires: bash 3.2+, jq, awk, grep, tail, head, stat

export LC_ALL=C

# USD per million tokens; matched by model-name prefix, first match wins.
# prefix|input|output|cache_read|cache_write
# Keep your own table in ~/.claude/statusline.prices (see README): it survives
# reinstalling, while editing this file does not.
PRICE_TABLE='
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
'
DEFAULT_PRICE=''

# A prices file replaces the built-in table wholesale: an empty one means
# "no rates", which shows n/a rather than silently mixing two tables.
PRICES_FILE="${CLAUDE_STATUSLINE_PRICES:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline.prices}"
if [[ -f "$PRICES_FILE" && -r "$PRICES_FILE" ]]; then
    CUSTOM_PRICE_TABLE=""
    while IFS= read -r _line || [[ -n "$_line" ]]; do
        case "$_line" in
            ''|'#'*) continue ;;
        esac
        CUSTOM_PRICE_TABLE+="$_line"$'\n'
    done < "$PRICES_FILE"
    PRICE_TABLE="$CUSTOM_PRICE_TABLE"
fi

# Palette: one hue per kind of number, so the same measurement is the same
# colour on line 1 and line 2. Only context keeps a severity ramp, because it
# is the one value that is bad when it climbs. Cost is a single gold: a $0.40
# turn and a $12 session are the same kind of number, not two severities.
RESET='\033[0m'
BOLD='\033[1m'
ACCENT='\033[38;5;111m'   # model name
GREEN='\033[38;5;114m'    # context < 50%
YELLOW='\033[38;5;221m'   # context >= 50%
ORANGE='\033[38;5;215m'   # context >= 70%
RED='\033[38;5;203m'      # context >= 85%
CYAN='\033[38;5;116m'     # cache hit rate (both lines)
INPUT='\033[38;5;110m'    # input tokens (both lines)
OUTPUT='\033[38;5;141m'   # output tokens (both lines)
CACHE_IO='\033[38;5;109m' # cache read + write tokens (one category)
MONEY='\033[38;5;179m'    # cost (both lines, always)
REQ='\033[38;5;66m'       # request counts (both lines)
LABEL='\033[38;5;245m'    # labels
MUTED='\033[38;5;240m'    # separators

# Tolerate JSON written with or without spaces after the colon.
RE_LINES='"type"[[:space:]]*:[[:space:]]*"(assistant|user)"'

# jq: filtered transcript lines -> "A\tid\tordinal\ti\to\tcr\tcw\tplaceholder\tmodel"
# or "U\tpromptId\tordinal\tisPrompt". $base is the ordinal offset for appended data.
PARSE_JQ='
def row($v; $n):
  if $v.type == "assistant" then
    $v.message.usage as $u
    | if $u == null then empty
      else ["A",
            ($v.message.id // $v.uuid // ("row:" + ($n | tostring))),
            $n,
            ($u.input_tokens // 0),
            ($u.output_tokens // 0),
            ($u.cache_read_input_tokens // 0),
            ($u.cache_creation_input_tokens // 0),
            (if ($v.message.stop_reason // null) == null then 1 else 0 end),
            ($v.message.model // $v.model // "unknown")] | @tsv
      end
  elif $v.type == "user" then
    (if ((($v.isMeta // false) | not)
         and (((($v.message.content | type) == "string")
               or ([($v.message.content // [])[]
                    | select(type == "object" and .type? == "text")] | length > 0)))) then 1 else 0 end) as $real
    | ["U", ($v.promptId // ""), $n, $real] | @tsv
  else empty end;

foreach inputs as $l ({i: $base};
  .i += 1;
  .i as $n | (try ($l | fromjson) catch null) as $v
  | if $v == null or ($v | type) != "object" then empty else row($v; $n) end)
'

# awk: parsed rows -> the twelve values the bar renders.
# One row per message.id: a real row (stop_reason set or output tokens > 0)
# beats a placeholder, and among equals the larger token total wins.
AGG_AWK='
function fmt(x) {
    if (x >= 1000000) return sprintf("%.2fM", x / 1000000)
    if (x >= 1000) return sprintf("%.1fK", x / 1000)
    return sprintf("%d", x)
}
# Match the payload model against the model recorded in a transcript row.
# Exact equality fails on gateway aliases and on dated suffixes
# (deepseek-v4.1-flash vs deepseek-v4.1-flash-1017), which used to zero out
# every number silently. Compare normalized names (lowercase, alphanumerics
# only) by containment, so "Sonnet 4.5" still matches
# claude-sonnet-4-5-20250929. With no usable model from the payload, trust the
# transcript instead of filtering everything out.
function norm(s) {
    s = tolower(s)
    gsub(/[^a-z0-9]/, "", s)
    return s
}
function model_ok(s) {
    if (model == "" || model == "unknown") return 1
    if (s == model) return 1
    ns = norm(s)
    if (ns == "" || nm == "") return 0
    return index(ns, nm) > 0 || index(nm, ns) > 0
}
function better(k, tok, real) {
    if (!(k in bt)) return 1
    if (real && !breal[k]) return 1
    if (real == breal[k] && tok > bt[k]) return 1
    return 0
}
BEGIN { nm = norm(model) }
$1 == "A" {
    if (!model_ok($9)) next
    k = $2; tok = $4 + $5 + $6 + $7
    # $8 == 1 means stop_reason is null; with no output tokens it is a placeholder
    real = ($8 == 0 || $5 + 0 > 0) ? 1 : 0
    if (better(k, tok, real)) {
        bt[k] = tok; breal[k] = real; bn[k] = $3 + 0
        bi[k] = $4 + 0; bo[k] = $5 + 0; br[k] = $6 + 0; bw[k] = $7 + 0
    }
    next
}
$1 == "U" {
    if ($2 != "" && (!($2 in fp) || $3 + 0 < fp[$2])) fp[$2] = $3 + 0
    if ($4 + 0 == 1 && $3 + 0 > lp) lp = $3 + 0
    next
}
END {
    if (pid != "" && (pid in fp)) st = fp[pid]; else st = lp
    for (k in bt) {
        if (!breal[k]) continue
        si += bi[k]; so += bo[k]; sc += br[k]; sw += bw[k]; sn++
        if (st == 0 || bn[k] > st) {
            ti += bi[k]; to += bo[k]; tc += br[k]; tw += bw[k]; tn++
        }
    }
    si_total = si + sc + sw
    ti_total = ti + tc + tw
    thit = (ti_total > 0) ? sprintf("%.1f", tc / ti_total * 100) : "0.0"
    shit = (si_total > 0) ? sprintf("%.1f", sc / si_total * 100) : "0.0"
    printf "%s\t%s\t%s\t%d\t%.6f\t%s\t%s\t%s\t%s\t%s\t%.6f\t%d\n",
        thit, fmt(ti_total), fmt(to), tn, (ti*pi + to*po + tc*pr + tw*pw) / 1000000,
        fmt(si), fmt(so), fmt(sc), fmt(sw), shit,
        (si*pi + so*po + sc*pr + sw*pw) / 1000000, sn
}
'

PAYLOAD=$(cat)
TMPD="${TMPDIR:-/tmp}"
if [[ -n "${CLAUDE_STATUSLINE_DEBUG:-}" ]]; then
    printf '%s' "$PAYLOAD" > "$TMPD/claude_statusline_payload.json"
fi

# One jq call for every scalar. \037 keeps empty fields intact.
SEP=$'\037'
FIELDS=$(printf '%s' "$PAYLOAD" | jq -r --arg sep "$SEP" '
    [ (.model.id // .model.display_name // "unknown"),
      (.transcript_path // ""),
      (.prompt_id // ""),
      (.context_window.used_percentage // ""),
      (.context_window.total_input_tokens // ""),
      (.context_window.context_window_size // "") ] | join($sep)
' 2>/dev/null)

MODEL="unknown"; TRANSCRIPT=""; PROMPT_ID=""
CTX_USED=""; CTX_TOKENS=""; CTX_SIZE=""
if [[ -n "$FIELDS" ]]; then
    IFS="$SEP" read -r MODEL TRANSCRIPT PROMPT_ID CTX_USED CTX_TOKENS CTX_SIZE <<< "$FIELDS"
fi
[[ -n "$MODEL" ]] || MODEL="unknown"

# --- price (no subprocess) ---
P_IN=""; P_OUT=""; P_CR=""; P_CW=""
while IFS='|' read -r _p _i _o _r _w; do
    [[ -z "$_p" ]] && continue
    if [[ "$MODEL" == "$_p"* ]]; then
        P_IN="$_i"; P_OUT="$_o"; P_CR="$_r"; P_CW="$_w"
        break
    fi
done <<< "$PRICE_TABLE"

if [[ -z "$P_IN" && -n "$DEFAULT_PRICE" ]]; then
    IFS='|' read -r P_IN P_OUT P_CR P_CW <<< "$DEFAULT_PRICE"
fi

COST_KNOWN=1
if [[ -z "$P_IN" ]]; then
    COST_KNOWN=0
    P_IN=0; P_OUT=0; P_CR=0; P_CW=0
fi

# --- transcript rows, cached between renders ---
ROWS=""
TMP_ROWS=""
AGG=""

if [[ -n "$TRANSCRIPT" && -f "$TRANSCRIPT" ]]; then
    if [[ -n "${CLAUDE_STATUSLINE_CACHE_DIR:-}" ]]; then
        CACHE="$CLAUDE_STATUSLINE_CACHE_DIR"
        mkdir -p "$CACHE" 2>/dev/null
    elif [[ -z "${CLAUDE_STATUSLINE_NO_CACHE:-}" ]]; then
        CACHE="$TMPD/claude-statusline-$UID"
        (umask 077 && mkdir -p "$CACHE") 2>/dev/null
    else
        CACHE=""
    fi

    CUR_ID=$(stat -c '%d-%i' "$TRANSCRIPT" 2>/dev/null)
    CUR_SIZE=$(stat -c %s "$TRANSCRIPT" 2>/dev/null)
    if [[ -z "$CUR_ID" || -z "$CUR_SIZE" ]]; then
        CUR_ID=$(stat -f '%d-%i' "$TRANSCRIPT" 2>/dev/null)
        CUR_SIZE=$(stat -f %z "$TRANSCRIPT" 2>/dev/null)
    fi

    CACHE_OK=0
    if [[ -n "$CACHE" && -d "$CACHE" && -w "$CACHE" && -n "$CUR_ID" \
          && "$CUR_SIZE" =~ ^[0-9]+$ ]]; then
        CACHE_OK=1
    fi

    if [[ "$CACHE_OK" == "1" ]]; then
        KEY=$(printf '%s' "$TRANSCRIPT" | cksum | tr ' ' '-')
        ROWS="$CACHE/$KEY.rows"
        META="$CACHE/$KEY.meta"
        RESULT="$CACHE/$KEY.result"

        # Everything that can change the twelve numbers: the file identity and
        # size, the model filter, the turn boundary and the prices. A render
        # repeats many times within one turn, and this makes repeats O(1).
        RKEY="$CUR_ID $CUR_SIZE $MODEL $PROMPT_ID $P_IN $P_OUT $P_CR $P_CW"
        if [[ -f "$RESULT" ]]; then
            RKEY_HIT=""; RKEY_VAL=""
            IFS=$'\t' read -r RKEY_HIT RKEY_VAL < "$RESULT" 2>/dev/null
            if [[ "$RKEY_HIT" == "$RKEY" && -n "$RKEY_VAL" ]]; then
                AGG="$RKEY_VAL"
            fi
        fi
    fi

    if [[ -n "$ROWS" && -z "$AGG" ]]; then
        VALID=0
        CACHED_SIZE=""; CACHED_LINES=""
        if [[ -f "$META" && -f "$ROWS" ]]; then
            OLD_ID=""; META_ROWS=""
            read -r OLD_ID CACHED_SIZE CACHED_LINES META_ROWS < "$META" 2>/dev/null
            if [[ "$OLD_ID" == "$CUR_ID" ]] \
               && [[ "$CACHED_SIZE" =~ ^[0-9]+$ ]] && [[ "$CACHED_LINES" =~ ^[0-9]+$ ]] \
               && [[ "$CUR_SIZE" -ge "$CACHED_SIZE" ]] \
               && [[ "$(wc -l < "$ROWS" 2>/dev/null)" == "${META_ROWS:-x}" ]]; then
                VALID=1
            fi
        fi

        if [[ "$VALID" == "1" ]]; then
            :   # cache already covers every line of the transcript
        else
            NEWROWS="$CACHE/$KEY.$RANDOM.new"
            CHUNK="$CACHE/$KEY.$RANDOM.chunk"
            grep -E "$RE_LINES" "$TRANSCRIPT" 2>/dev/null > "$CHUNK"
            jq -r -R -n --argjson base 0 "$PARSE_JQ" < "$CHUNK" > "$NEWROWS" 2>/dev/null
            if [[ $? -eq 0 ]]; then
                # commit only on success, so a broken parse never poisons the cache
                mv "$NEWROWS" "$ROWS" 2>/dev/null
                CACHED_LINES=$(wc -l < "$TRANSCRIPT" 2>/dev/null || echo 0)
                CACHED_SIZE=$CUR_SIZE
                printf '%s %s %s %s\n' "$CUR_ID" "$CACHED_SIZE" "$CACHED_LINES" \
                    "$(wc -l < "$ROWS" 2>/dev/null || echo 0)" > "$META" 2>/dev/null
            else
                # parse failed: drop the cache and rescan without it below
                rm -f "$NEWROWS" 2>/dev/null
                rm -f "$META" 2>/dev/null
                ROWS=""
                VALID=0
            fi
            rm -f "$CHUNK" 2>/dev/null
        fi

        # The transcript grew: parse only the new lines and extend the cache.
        if [[ "$CACHED_SIZE" =~ ^[0-9]+$ && "$CUR_SIZE" -gt "$CACHED_SIZE" ]]; then
            NOW_LINES=$(wc -l < "$TRANSCRIPT" 2>/dev/null || echo 0)
            ADD=$((NOW_LINES - CACHED_LINES))
            if [[ "$ADD" -gt 0 ]]; then
                TAILROWS="$CACHE/$KEY.$RANDOM.tail"
                CHUNK="$CACHE/$KEY.$RANDOM.chunk"
                tail -n "+$((CACHED_LINES + 1))" "$TRANSCRIPT" 2>/dev/null \
                    | head -n "$ADD" | grep -E "$RE_LINES" > "$CHUNK" 2>/dev/null
                jq -r -R -n --argjson base "$CACHED_LINES" "$PARSE_JQ" < "$CHUNK" > "$TAILROWS" 2>/dev/null
                if [[ $? -eq 0 ]]; then
                    cat "$TAILROWS" >> "$ROWS" 2>/dev/null
                    printf '%s %s %s %s\n' "$CUR_ID" "$CUR_SIZE" "$NOW_LINES" \
                        "$(wc -l < "$ROWS" 2>/dev/null || echo 0)" > "$META" 2>/dev/null
                else
                    rm -f "$META" 2>/dev/null
                fi
                rm -f "$TAILROWS" "$CHUNK" 2>/dev/null
            fi
        fi
    fi

    if [[ -z "$ROWS" ]]; then
        # No usable cache (or the cached parse failed): scan into a private file.
        TMP_ROWS="$TMPD/claude-statusline.$$.rows"
        CHUNK="$TMP_ROWS.chunk"
        grep -E "$RE_LINES" "$TRANSCRIPT" 2>/dev/null > "$CHUNK"
        jq -r -R -n --argjson base 0 "$PARSE_JQ" < "$CHUNK" > "$TMP_ROWS" 2>/dev/null
        rm -f "$CHUNK" 2>/dev/null
        ROWS="$TMP_ROWS"
    fi
fi

if [[ -n "$ROWS" && -s "$ROWS" ]]; then
    if [[ -z "$AGG" ]]; then
        AGG=$(awk -F'\t' -v pid="$PROMPT_ID" -v model="$MODEL" \
                  -v pi="$P_IN" -v po="$P_OUT" -v pr="$P_CR" -v pw="$P_CW" \
                  "$AGG_AWK" "$ROWS" 2>/dev/null)
        # cache the result only when the rows are known to match this file state
        if [[ -n "$AGG" && -n "${RESULT:-}" ]]; then
            printf '%s\t%s\n' "$RKEY" "$AGG" > "$RESULT.$$" 2>/dev/null \
                && mv -f "$RESULT.$$" "$RESULT" 2>/dev/null
            rm -f "$RESULT.$$" 2>/dev/null
        fi
    fi
fi
[[ -n "$TMP_ROWS" ]] && rm -f "$TMP_ROWS" 2>/dev/null

TURN_HIT="0.0"; TURN_IN="0"; TURN_OUT="0"; TURN_REQ=0; TURN_COST="0.000000"
SESSION_IN="0"; SESSION_OUT="0"; SESSION_CR="0"; SESSION_CW="0"
SESSION_HIT="0.0"; SESSION_COST="0.000000"; SESSION_REQ=0
if [[ -n "$AGG" ]]; then
    IFS=$'\t' read -r TURN_HIT TURN_IN TURN_OUT TURN_REQ TURN_COST \
                    SESSION_IN SESSION_OUT SESSION_CR SESSION_CW \
                    SESSION_HIT SESSION_COST SESSION_REQ <<< "$AGG"
fi

if [[ "$COST_KNOWN" == "1" ]]; then
    TURN_COST_DISPLAY="\$${TURN_COST}"
    SESSION_COST_DISPLAY="\$${SESSION_COST}"
else
    TURN_COST_DISPLAY="n/a"
    SESSION_COST_DISPLAY="n/a"
fi

# --- context: payload figure first, raw token counts as fallback ---
is_num() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }
is_pos() { is_num "$1" && [[ ! "$1" =~ ^0([.]0*)?$ ]]; }

fmt_tokens() {
    awk -v n="${1:-0}" 'BEGIN {
        if (n >= 1000000) printf "%.2fM", n / 1000000
        else if (n >= 1000) printf "%.1fK", n / 1000
        else printf "%d", n
    }'
}

if ! is_pos "$CTX_USED"; then
    if [[ "$CTX_TOKENS" =~ ^[0-9]+$ && "$CTX_SIZE" =~ ^[0-9]+$ ]] &&
       [[ "${CTX_TOKENS:-0}" -gt 0 && "${CTX_SIZE:-0}" -gt 0 ]]; then
        CTX_PCT=$(( (CTX_TOKENS * 100 + CTX_SIZE / 2) / CTX_SIZE ))
        CTX_USED=$CTX_PCT
    fi
fi

if is_pos "$CTX_USED"; then
    if [[ "$CTX_USED" =~ ^[0-9]+$ ]]; then
        CTX_PCT="$CTX_USED"
    else
        CTX_PCT=$(awk -v p="$CTX_USED" 'BEGIN {printf "%.0f", p}')
    fi
    CTX_DISPLAY="${CTX_PCT}%"
    CTX_DETAIL=""

    if [[ "$CTX_TOKENS" =~ ^[0-9]+$ && "$CTX_SIZE" =~ ^[0-9]+$ ]]; then
        CTX_DETAIL=" ($(fmt_tokens "$CTX_TOKENS")/$(fmt_tokens "$CTX_SIZE"))"
    fi

    if [[ "$CTX_PCT" -ge 85 ]]; then CONTEXT_COLOR="$RED"
    elif [[ "$CTX_PCT" -ge 70 ]]; then CONTEXT_COLOR="$ORANGE"
    elif [[ "$CTX_PCT" -ge 50 ]]; then CONTEXT_COLOR="$YELLOW"
    else CONTEXT_COLOR="$GREEN"; fi
else
    CTX_DISPLAY="--"
    CTX_DETAIL=""
    CONTEXT_COLOR="$LABEL"
fi

printf '%b[%s]%b ' "${BOLD}${ACCENT}" "$MODEL" "$RESET"
printf '%b上下文 %b%s%b%s%b' "$LABEL" "$CONTEXT_COLOR" "$CTX_DISPLAY" "$LABEL" "$CTX_DETAIL" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b本轮缓存命中 %b%s%%%b' "$LABEL" "$CYAN" "$TURN_HIT" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b本轮 %b↑%s %b↓%s %b(%b%d%b 次)%b' "$LABEL" "$INPUT" "$TURN_IN" \
    "$OUTPUT" "$TURN_OUT" "$LABEL" "$REQ" "$TURN_REQ" "$LABEL" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b本轮费用 %b%s%b\n' "$LABEL" "$MONEY" "$TURN_COST_DISPLAY" "$RESET"

printf '%b累计输入 %b%s%b' "$LABEL" "$INPUT" "$SESSION_IN" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b累计输出 %b%s%b' "$LABEL" "$OUTPUT" "$SESSION_OUT" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b缓存 读 %b%s %b写 %b%s%b' "$LABEL" "$CACHE_IO" "$SESSION_CR" \
    "$LABEL" "$CACHE_IO" "$SESSION_CW" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b命中 %b%s%%%b' "$LABEL" "$CYAN" "$SESSION_HIT" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b累计费用 %b%s%b' "$LABEL" "$MONEY" "$SESSION_COST_DISPLAY" "$RESET"
printf ' %b｜%b ' "$MUTED" "$RESET"
printf '%b%b%d%b 次请求%b\n' "$LABEL" "$REQ" "$SESSION_REQ" "$LABEL" "$RESET"
STATUSLINE_SCRIPT_EOF
}

if [[ "$MODE" == "print" ]]; then
    emit_script
    exit 0
fi

# --- dependency check -------------------------------------------------------
command -v jq >/dev/null 2>&1 || die "jq is required (https://jqlang.github.io/jq/)"
command -v awk >/dev/null 2>&1 || die "awk is required"

# --- settings.json helpers --------------------------------------------------
# Claude Code accepts JSON with comments and trailing commas. jq does not, so
# strip them first; a string-aware scan keeps values that merely contain "//".
strip_jsonc() {
    awk '
    BEGIN { instr = 0; esc = 0; i = 1 }
    {
        line = $0; out = ""; n = length(line)
        for (i = 1; i <= n; i++) {
            c = substr(line, i, 1)
            nxt = substr(line, i + 1, 1)
            if (instr) {
                out = out c
                if (esc) { esc = 0 }
                else if (c == "\\") { esc = 1 }
                else if (c == "\"") { instr = 0 }
            } else if (c == "\"") {
                instr = 1; out = out c
            } else if (c == "/" && nxt == "/") {
                break
            } else if (c == "/" && nxt == "*") {
                # block comment: skip to the closing marker on this line
                rest = substr(line, i + 2)
                if (match(rest, /\*\//)) { i = i + 1 + RSTART + 1 }
                else { i = n }
            } else {
                out = out c
            }
        }
        printf "%s\n", out
    }'
}

# --- load settings.json -----------------------------------------------------
NORMALIZED=""
JSONC_SEEN=0
# jq -c would rewrite settings.json as one long line, which is what people
# complain about first. Match the indentation the file already uses instead;
# 2 spaces when it cannot be determined.
INDENT=2

detect_indent() { # $1 = raw settings text
    local n
    n=$(printf '%s\n' "$1" | awk '
        /^ +"/ {
            match($0, /^ +/)
            print (RLENGTH > 7 ? 7 : RLENGTH)
            exit
        }')
    case "$n" in
        ''|0|*[!0-9]*) echo 2 ;;
        *) echo "$n" ;;
    esac
}

load_settings() {
    [[ -f "$SETTINGS" ]] || { NORMALIZED="{}"; return 0; }
    local raw
    raw=$(cat "$SETTINGS" 2>/dev/null) || die "cannot read $SETTINGS"

    if NORMALIZED=$(printf '%s' "$raw" | jq -c '.' 2>/dev/null); then
        INDENT=$(detect_indent "$raw")
        return 0
    fi
    if NORMALIZED=$(printf '%s' "$raw" | strip_jsonc | jq -c '.' 2>/dev/null); then
        JSONC_SEEN=1
        INDENT=$(detect_indent "$raw")
        return 0
    fi
    die "$SETTINGS is not valid JSON; fix it first (its comments/trailing commas could not be stripped)"
}

backup_file() {
    # $1 = path, $2 = label printed on failure
    local src="$1"
    [[ -f "$src" ]] || return 0
    local dst="$src.bak.$(date +%s)"
    cp -p "$src" "$dst" 2>/dev/null || die "could not back up $src"
    echo "  backup: $dst"
}

confirm() {
    # $1 = question; returns 0 for yes
    [[ "$FORCE" == "1" ]] && return 0
    if [[ -t 0 ]]; then
        local reply
        printf '%s [y/N] ' "$1"
        read -r reply
        [[ "$reply" =~ ^([yY]|yes|YES)$ ]]
        return
    fi
    # non-interactive without --force: refuse rather than change things silently
    echo "refusing to continue: $1 (re-run with --force to accept)" >&2
    return 1
}

current_command() {
    # statusLine is normally an object, but old configs (or hand edits) may hold
    # a plain string; never let that abort the run.
    printf '%s' "$NORMALIZED" | jq -r '
        .statusLine
        | if type == "object" then (.command // empty)
          elif type == "string" then .
          else empty end' 2>/dev/null
}

# statusLine.command is run through a shell, so a path with spaces or shell
# metacharacters has to be quoted. Plain paths stay bare for readability.
shell_quote() {
    case "$1" in
        *[!A-Za-z0-9._/:-]*)
            printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
            ;;
        *) printf '%s' "$1" ;;
    esac
}

# Recognise our own settings entry. The stored value may be bare, shell-quoted
# (paths with spaces), or double-quoted by hand; a different spelling of the
# same file counts too.
cmd_matches_target() {
    local c="$1"
    [[ -z "$c" ]] && return 1
    [[ "$c" == "$TARGET" ]] && return 0
    [[ "$c" == "$(shell_quote "$TARGET")" ]] && return 0
    [[ "$c" == "\"$TARGET\"" ]] && return 0
    # Another spelling of the same file: /c/Users/me vs C:/Users/me (MSYS
    # rewrites path arguments for native jq), or an 8.3 short name. Same
    # inode wins, so upgrades and uninstall still recognise their own entry.
    [[ -f "$c" && "$c" -ef "$TARGET" ]] && return 0
    return 1
}

# Line 2 of the generated script is a fixed marker. Use it to tell our own
# install from an unrelated statusline.sh that happens to sit at $TARGET.
is_our_script() {
    local l1="" l2=""
    [[ -f "$1" ]] || return 1
    { IFS= read -r l1; IFS= read -r l2; } < "$1" 2>/dev/null
    [[ "$l2" == *"claude-statusline: model | context"* ]]
}

# --- uninstall --------------------------------------------------------------
if [[ "$MODE" == "uninstall" ]]; then
    load_settings
    cur=$(current_command)
    removed_cfg=0
    if cmd_matches_target "$cur"; then
        backup_file "$SETTINGS"
        if printf '%s' "$NORMALIZED" \
           | jq --indent "$INDENT" 'del(.statusLine)' > "$SETTINGS.tmp.$$" 2>/dev/null; then
            mv "$SETTINGS.tmp.$$" "$SETTINGS"
            echo "removed statusLine from $SETTINGS"
            removed_cfg=1
        else
            rm -f "$SETTINGS.tmp.$$"
            die "could not update $SETTINGS"
        fi
    elif [[ -n "$cur" ]]; then
        echo "left $SETTINGS alone: statusLine points at $cur, not $TARGET"
    else
        echo "nothing to remove from $SETTINGS"
    fi
    # Never delete a file we did not install: only when settings pointed at it
    # or the marker line proves it came from this installer.
    if [[ -f "$TARGET" ]]; then
        if [[ "$removed_cfg" == "1" ]] || is_our_script "$TARGET"; then
            rm -f "$TARGET" && echo "removed $TARGET"
        else
            echo "kept $TARGET: it is not the status line this installer wrote"
        fi
    fi
    echo "restart Claude Code to drop the status line."
    exit 0
fi

# --- install ----------------------------------------------------------------
command -v grep >/dev/null 2>&1 || die "grep is required"
command -v stat >/dev/null 2>&1 || die "stat is required"

mkdir -p "$CLAUDE_DIR" || die "cannot create $CLAUDE_DIR"

# quit early on a broken settings.json, before touching anything else
load_settings

if [[ "$JSONC_SEEN" == "1" ]]; then
    echo "warning: $SETTINGS contains comments or trailing commas." >&2
    echo "         jq cannot write them back; the values are kept, the comments are not." >&2
    if [[ "$FORCE" != "1" && ! -t 0 ]]; then
        die "re-run with --force to accept losing comments in $SETTINGS"
    fi
fi

# confirmation is only needed when something would actually be replaced
need_confirm=""
if [[ -f "$TARGET" ]]; then
    if ! emit_script | cmp -s - "$TARGET" 2>/dev/null; then
        need_confirm="$TARGET already exists and differs from the bundled script"
    fi
fi
old_cmd=$(current_command)
if [[ -n "$old_cmd" ]] && ! cmd_matches_target "$old_cmd"; then
    need_confirm="${need_confirm:+$need_confirm; }settings.json statusLine currently runs $old_cmd"
fi

if [[ -n "$need_confirm" ]]; then
    printf 'about to replace:\n  %s\n' "$need_confirm" >&2
    confirm "continue and keep backups?" || exit 1
fi

# script
if [[ -f "$TARGET" ]] && emit_script | cmp -s - "$TARGET" 2>/dev/null; then
    chmod +x "$TARGET" 2>/dev/null
else
    if [[ -f "$TARGET" ]]; then
        backup_file "$TARGET"
    fi
    tmp_script="$TARGET.tmp.$$"
    emit_script > "$tmp_script" || { rm -f "$tmp_script"; die "cannot write $TARGET"; }
    chmod +x "$tmp_script" 2>/dev/null || { rm -f "$tmp_script"; die "cannot make $TARGET executable"; }
    mv "$tmp_script" "$TARGET" || die "cannot install $TARGET"
fi

# A prices file is optional: without it the script uses the table built into it.
# Seed one on a fresh install so the rates are visible and editable, and never
# overwrite an existing file — it is the user's.
prices_created=0
if [[ ! -f "$PRICES" ]]; then
    if printf '%s\n' \
        '# USD per million tokens: prefix|input|output|cache_read|cache_write' \
        '# Matched by model-name prefix, first match wins. Copy the model id from' \
        '# the [brackets] at the start of the status line.' \
        'deepseek-v4.1-flash|0.21|0.84|0.0042|0.21' \
        'deepseek-v4-pro|0.924|2.772|0.0308|0.924' \
        'glm-5|0.98|3.08|0.182|0.98' \
        > "$PRICES.$$" 2>/dev/null; then
        mv "$PRICES.$$" "$PRICES" 2>/dev/null && prices_created=1
    fi
    rm -f "$PRICES.$$" 2>/dev/null
fi

# settings.json: merge, so padding / refreshInterval / hideVimModeIndicator survive
# statusLine.command goes through a shell: quote it when needed
COMMAND=$(shell_quote "$TARGET")

tmp_settings="${SETTINGS}.tmp.$$"
if printf '%s' "$NORMALIZED" | jq --indent "$INDENT" \
       --arg cmd "$COMMAND" \
       '.statusLine = ((if (.statusLine | type) == "object" then .statusLine else {} end)
                      + {type:"command", command:$cmd})' \
       > "$tmp_settings" 2>/dev/null; then
    if printf '%s' "$NORMALIZED" | jq -c -e \
         --arg cmd "$COMMAND" \
         '.statusLine.type == "command" and .statusLine.command == $cmd' \
         > /dev/null 2>&1; then
        # already pointing here: leave the file (and its comments) untouched
        rm -f "$tmp_settings"
    else
        [[ -f "$SETTINGS" ]] && backup_file "$SETTINGS"
        mv "$tmp_settings" "$SETTINGS" || { rm -f "$tmp_settings"; die "cannot write $SETTINGS"; }
    fi
else
    rm -f "$tmp_settings"
    die "could not update $SETTINGS (the status line script is installed; fix settings.json or re-run)"
fi

echo
echo "installed:  $TARGET"
echo "configured: $SETTINGS -> statusLine.command = $TARGET"
if [[ -n "$old_cmd" ]] && ! cmd_matches_target "$old_cmd"; then
    echo "replaced:   $old_cmd"
fi
echo
echo "restart Claude Code to pick it up."
if [[ "$prices_created" == "1" ]]; then
    echo "pricing: created $PRICES from the built-in rates; edit it to match your provider."
elif [[ -f "$PRICES" ]]; then
    echo "pricing: left your $PRICES alone."
else
    echo "pricing: could not create $PRICES; the built-in rates are in use."
fi
#echo "cache:   parsed rows live in \${TMPDIR:-/tmp}/claude-statusline-\$UID; set CLAUDE_STATUSLINE_NO_CACHE=1 to disable."
