[English](README.md) | **简体中文**

# claude-statusline

Claude Code 的两行状态栏：这个会话到底花了多少钱。价格由你定，数字直接从 transcript 里算。

<img width="1226" height="97" alt="image" src="https://github.com/user-attachments/assets/6f6e1b0d-56aa-4dc4-8225-b54a70eb610c" />


第一行是本轮，第二行是当前模型的整个会话。

## 为什么需要它

Claude Code 用内置的 Anthropic 价目表给每个模型计价。碰到不认识的模型，比如中转站给模型起的
别名、或者 Anthropic 根本不卖的模型，它按 Opus 档收费：每百万 $5 / $25 / $0.50。

假设有一个真实会话，中转站的账单是 $1.01，但是`/usage` 上显示 $47.41。token 数是对的，价格是错的。
使用这个脚本后，会用你写的价格重新算一遍，在下方显示真实的价格 $1.01。

## 安装

把仓库 clone 到目标机器上（或者解压压缩包），然后进目录：

```sh
chmod +x install_statusline.sh   # 只有文件没有执行权限时才需要
./install_statusline.sh
```

重启 Claude Code。`install_statusline.sh` 里带着完整脚本，不需要别的文件。它把
`statusline.sh` 写进 Claude 的配置目录（默认 `~/.claude`，设了 `CLAUDE_CONFIG_DIR` 就用那个），
覆盖已有文件前先备份，改 `settings.json` 时只动 `statusLine` 这一项。

| 参数 | 作用 |
|---|---|
| `--print` | 只打印脚本，不安装 |
| `--uninstall` | 删除脚本和 `settings.json` 里的条目 |
| `--force`、`-y` | 不询问 |

## 配置价格

装完会生成 `~/.claude/statusline.prices`，里面是脚本内置的默认价格。用之前改成你自己的价格，
一行一个模型，单位是每百万 token：

```sh
# prefix|input|output|cache_read|cache_write
deepseek-v4.1-flash|0.21|0.84|0.0042|0.21
deepseek-v4-pro|0.924|2.772|0.0308|0.924
glm-5|0.98|3.08|0.182|0.98
```

第一个字段是模型 id 的开头，就是第一行方括号里那个，原样复制别手敲。剩下四个依次是 input、
output、cache_read、cache_write 的单价；`cache_write` 单独一列，因为写缓存通常比普通输入贵。

几个要点：

- 五个字段必须写全。少写不报错，缺的按 0 算，总额会悄悄偏低。
- `|` 两边不能有空格。前缀区分大小写，先命中先用，长前缀写在前面。
- 空行和 `#` 开头的行会被跳过。

发下一句话就会重读这个文件，不用重启。显示 `$` 数字说明命中了，显示 `n/a` 说明一行都没匹配上。
不修改价格文件也能用，只是走脚本里那张内置表。文件存在就整体替换内置表，不是叠加；安装器只在
文件不存在时生成，从不会改你写过的内容。

费用 = `(input·p_in + output·p_out + cache_read·p_cr + cache_write·p_cw) / 1e6`。

## 两行是什么意思

- **本轮** —— payload 里 `promptId` 对应用户消息之后的 assistant 消息；找不到时退回最后一条
  真实用户消息（tool result 和 meta 消息不算）。
- **会话** —— 当前模型的全部 assistant 消息，包含子代理，因为子代理也要付钱。
- **缓存命中** —— `cache_read / (input + cache_read + cache_write)`。

另外要注意压缩（compaction）：Claude Code 自己的 ledger 不会回滚，压缩之后它会比 transcript 高；
没压缩过的话，两者分毫不差。

## 依赖

不联网，不需要 API key。

## 性能

`grep` 预过滤 → 一次流式 `jq` → 一次 `awk`，加一层按 device+inode 和文件大小校验的行缓存。
热路径约 30 ms，50 MB 的 transcript 也一样。

## 卸载

```sh
./install_statusline.sh --uninstall
```

## 文件

`install_statusline.sh` 就是整个项目：安装器和状态栏在同一个文件里，没有第二份源码需要同步。
`--print` 会原样打印将要安装的脚本，比对两个版本时最省事。

MIT。
