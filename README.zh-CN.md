[English](README.md) | **简体中文**

# claude-statusline

Claude Code 的两行状态栏：**这个会话到底花了多少钱** —— 直接读 transcript，用你自己的价格算。

<img width="1197" height="93" alt="image" src="https://github.com/user-attachments/assets/6a67f3c1-0fbc-4d68-84bd-e8b445c642dd" />


第一行是本轮，第二行是当前模型的整个会话。

## 为什么需要它

Claude Code 用内置的 Anthropic 价目表给每个模型计价。遇到它不认识的模型 —— 网关别名、Anthropic
不卖的模型 —— 它会退回 Opus 档：每百万 **$5 / $25 / $0.50**。

在一个真实会话里，这把网关 **$1.01** 的账单显示成了 `/usage` 上的 **$47.41**。token 数没算错，
错的只是价格。本项目直接读 transcript，套用你自己的价目表。

## 安装

把这个目录放到目标机器上（clone 仓库或解压压缩包），然后进入目录：

```sh
chmod +x install_statusline.sh   # 只有文件没有执行权限时才需要
./install_statusline.sh
```

重启 Claude Code 即可。`install_statusline.sh` 自包含，不需要别的文件；它把 `statusline.sh` 写进
Claude 配置目录（默认 `~/.claude`，设了 `CLAUDE_CONFIG_DIR` 就用那个），覆盖前会备份，合并
`settings.json` 时不动其它键。之前用旧名字装过的话，会原地升级。

| 参数 | 作用 |
|---|---|
| `--print` | 只打印脚本，不安装 |
| `--uninstall` | 删除脚本和 `settings.json` 里的条目 |
| `--force`、`-y` | 不询问 |

## 配置价格

即使内置价格看起来够用，也请读完这一节：内置表只覆盖三个模型；而填错一行比不填更糟 —— 整个
会话会按错误单价算出一个看起来完全正常的数字。

### 1. 先找到模型 id

第一行开头方括号里的就是：

```
[deepseek-v4.1-flash-1017] 上下文 41% (82.1K/200.0K) ｜ 本轮缓存命中 96.2% ｜ …
```

`deepseek-v4.1-flash-1017`，方括号内的原文，就是要匹配的字符串。直接复制，别凭记忆敲 —— 网关
后缀很容易记错。

### 2. 写文件

| 如果 | 文件位置 |
|---|---|
| 设置了 `CLAUDE_STATUSLINE_PRICES` | `$CLAUDE_STATUSLINE_PRICES` |
| 否则设置了 `CLAUDE_CONFIG_DIR` | `$CLAUDE_CONFIG_DIR/statusline.prices` |
| 都没有 | `~/.claude/statusline.prices` |

一行一个模型，五个字段用 `|` 分隔，单位是每**百万** token 的美元价：

```sh
# prefix|input|output|cache_read|cache_write
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

| # | 字段 | 对应 `usage` 里的 | 填什么 |
|---|---|---|---|
| 1 | `prefix` | — | 模型 id 的开头 |
| 2 | `input` | `input_tokens` | 普通输入 token 单价 |
| 3 | `output` | `output_tokens` | 输出 token 单价 |
| 4 | `cache_read` | `cache_read_input_tokens` | 缓存**命中**的单价 |
| 5 | `cache_write` | `cache_creation_input_tokens` | 写入缓存的单价 |

`cache_write` 不是第二个输入价：多数厂商写入缓存比输入贵（Anthropic 是输入的 1.25 倍），也有
厂商按输入价收，所以它单独一列。

几条会踩的坑：

- **必须五个字段。** 字段少了不会报错，缺的价格按 `0` 算 —— `glm-5|0.98` 会让输出和缓存变成
  免费，总额悄悄偏低。多写字段同样不会报错，但别依赖这种行为。
- **`|` 两边不要空格。** `glm-5 | 0.98` 永远匹配不上；也别用 tab，行尾别留空格。
- **匹配是原样、区分大小写的前缀比较**，先命中先用。`DeepSeek-V4` 匹配不到 `deepseek-v4`。
  前缀长的放前面：`deepseek-v4.1-flash` 要在 `deepseek-v4` 之前。
- 空行和以 `#` 开头的行会被跳过，`#` 必须是行首第一个字符。

### 3. 验证

不用重启 —— 每次重绘都会重新读这个文件，发下一句话就会刷新：

- 显示 `$` 数字 = 命中了你的行；
- 显示 `n/a` = 一行都没命中（前缀打错，或者文件是空的、只有注释）。

### 这个文件会替换什么

它**整体替换**内置表，不是往上叠加。这是故意的：把你的价格和内置价格混在一起，算出来的总额错
在哪里谁都看不出来。安装器从不写这个文件，所以重装、升级都不会弄丢它。

| 状态 | 用的价格 |
|---|---|
| 根本没有这个文件 | 下面的内置表 |
| 文件存在，但没有一行匹配当前模型 | 没有 → `n/a` |
| 文件存在，且命中一行 | 只用那一行 |

内置默认值 —— 给"从没建过这个文件"的人兜底，不是推荐价：

```
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

费用 = `(input·p_in + output·p_out + cache_read·p_cr + cache_write·p_cw) / 1e6`。

### 举个算例

按上面的 `deepseek-v4.1-flash` 行，第二行显示累计输入 1.0M、输出 0.2M、缓存读 30M、缓存写 2.0M：

```
1.0·0.21 + 0.2·0.84 + 30·0.0042 + 2.0·0.21 = 0.21 + 0.168 + 0.126 + 0.42 = $0.924
```

30M 缓存读占了 90% 的 token，却只占 14% 的账 —— 这个反差正是它存在的理由。

### 数字不对时

1. `echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/statusline.prices"` —— 你改的是这个文件吗？
   忘了自己设过 `CLAUDE_CONFIG_DIR` 是最常见的原因。
2. 看一眼文件权限：Claude Code 运行的那个用户要能读 —— 读不到时不会报错，而是悄悄退回内置表。
3. 把那一行的前缀和第一行方括号里的 id 逐字符对一遍。
4. `awk -F'|' '/^#/ {next} NF && NF != 5 {print NR": "NF" fields"}' <file>` —— 它打印出来的行
   字段数不对。
5. 明明用了很多 token 却显示 `$0.000000`：先查是不是有行少写了字段（缺的价格按 0 算），再确认
   payload 里的 `transcript_path` 能读到。

## 两行是什么意思

- **本轮** —— payload 里 `promptId` 对应用户消息之后的 assistant 消息；找不到时退回最后一条真实
  用户消息（tool result 和 meta 消息不算）。
- **会话** —— 当前模型的全部 assistant 消息，包含子代理，因为它们也要付钱。
- **缓存命中** —— `cache_read / (input + cache_read + cache_write)`。

每个 `message.id` 只留一行：transcript 会为每次响应写一行占位记录，两行都算会让费用虚高 24 倍。
唯一要注意的是压缩（compaction）—— Claude Code 自己的 ledger 不会回滚，所以压缩之后它会比
transcript 高；压缩之前两者分毫不差。

## 依赖

`bash` 3.2+、`jq`、`awk`、`grep`、`tail`、`head`、`stat`。不联网，不需要 API key。

## 性能

`grep` 预过滤 → 一次流式 `jq` → 一次 `awk`，加一层按 device+inode 和文件大小校验的行缓存。
热路径约 30 ms，50 MB 的 transcript 也一样。

## 卸载

```sh
./install_statusline.sh --uninstall
```

## 文件

`install_statusline.sh` 就是整个项目：安装器和状态栏在同一个文件里，没有第二份源码需要同步。
`--print` 会原样打印将被安装的脚本，也是比对两个版本最省事的办法。

MIT。
