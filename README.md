# Altare 新加坡链式节点测试包（只准备，未部署）

目标链路：**蓝天云香港专线 → Altare 新加坡（VLESS+WS）→ 东京家宽出口**。
同时保留现有 New API 中转站（ai.fafa888.uk）不受影响。

## 架构

Altare 只有一个应用位，现在跑 `calciumion/new-api:latest`（端口 3000，
数据 /data）。本包做一个多进程镜像替换它：

```text
Altare 边缘 (ai.fafa888.uk:443 TLS)
  -> Caddy :3000 (APP_PORT, Altare 暴露端口)
       /jpws*  -> Xray VLESS+WS 入站 127.0.0.1:10000
       /*      -> New API 127.0.0.1:3001 (数据仍在 /data)
  Xray 出站 -> 东京家宽 SOCKS5 43.251.184.116:7085 (凭据 env 注入)
```

选 Caddy 不选 nginx 的理由：单静态二进制、多阶段 COPY 即可，不用在
Debian 基础镜像里装 nginx 全家桶；WebSocket 升级自动处理；配置只有
十几行。New API 的 SSE 流式输出用 `flush_interval -1` 关缓冲。

已核实（2026-12-12，Docker Hub / GHCR registry 配置）：
`calciumion/new-api` Entrypoint 为 `/new-api`、Workdir `/data`、暴露
3000；`ghcr.io/xtls/xray-core` 二进制在 `/usr/local/bin/xray`。

## 文件清单

| 文件 | 作用 |
|---|---|
| `Dockerfile` | 多阶段：官方 Xray 镜像 + Caddy 镜像 + new-api 基础镜像 + jq |
| `entrypoint.sh` | env 生成 Xray 配置；拉起 Xray（自重启）/ New API / Caddy；链式 env 缺失时只跑中转站 |
| `Caddyfile` | /jpws 分流到 Xray，其余到 New API |
| `.github/workflows/build.yml` | 手动触发构建并推 GHCR（本机无 docker 的构建路线） |
| `client-templates/` | Clash 链式片段 + vless 链接模板（占位符，无凭据） |

## 凭据口径

镜像、代码、workflow 里**没有任何凭据**，公开镜像也可拉取。部署时在
Altare 控制台新增环境变量（值由主 agent 从现有配置/台账取，不进聊天）：

| 变量 | 必填 | 说明 |
|---|---|---|
| `CHAIN_UUID` | 是 | 新生成的 VLESS UUID，客户端配置用同一个 |
| `TOKYO_SOCKS_USER` | 是 | 东京家宽 SOCKS5 用户名（来源：现有 ipdeep 配置文件） |
| `TOKYO_SOCKS_PASS` | 是 | 东京家宽 SOCKS5 密码（同上） |
| `CHAIN_WS_PATH` | 否 | 默认 `/jpws`，改了客户端 path 要同步改 |
| `TOKYO_SOCKS_HOST` | 否 | 默认 `43.251.184.116` |
| `TOKYO_SOCKS_PORT` | 否 | 默认 `7085` |

现有变量（`SESSION_SECRET`、`TZ` 等）原样保留，不要删。`PORT` 若
Altare 有注入，entrypoint 会让 Caddy 绑它、New API 内部改 3001，
不用手动改。

## 构建路线（本机无 docker）

1. 把本目录推到一个 GitHub 仓库（私有仓库也可；镜像本身无凭据，
   GHCR package 建议设为 public，否则 Altare 拉取私有镜像需要
   registry 凭据，Altare 是否支持未核实）。
2. 在 Actions 页手动运行 `build-image` workflow（workflow_dispatch，
   不会自动跑）。它先做脚本语法 + 占位符配置生成校验，再构建
   `linux/amd64` 并推送：
   - `ghcr.io/<owner>/altare-sg-chain:latest`
   - `ghcr.io/<owner>/altare-sg-chain:<commit-sha>`（回滚锚点）
3. 备选：DockerHub 同理，把 workflow 的 registry/login/tags 换掉即可。

## 部署步骤（主 agent / 用户在 Altare 控制台操作）

1. **先备份**：导出/快照 New API 数据（/data 里的 SQLite），记下当前
   镜像名 `calciumion/new-api:latest` 和全部现有 env 变量名。
2. 新增上表 3 个必填 env（+可选 3 个）。
3. 把应用镜像改为 `ghcr.io/<owner>/altare-sg-chain:<sha>`（用 sha
   标签，不用 latest，方便回滚定位），端口保持 3000，域名绑定不动。
4. 重新部署，看应用日志：应出现
   `[entrypoint] chain node enabled: ws path=/jpws ...` 和
   `starting Caddy on :3000`。若出现 `chain node disabled` 警告，
   说明 env 没填全，中转站仍正常、节点没起来。
5. 先验中转站：打开 https://ai.fafa888.uk/ 正常登录、发一条测试
   对话（流式输出不断）。这一步不过，立刻回滚，不要继续测节点。

## 验证方法（节点）

1. Clash 订阅里加入 `client-templates/clash-chain-snippet.yaml`
   的节点（UUID 换成 CHAIN_UUID 的值，`香港入口` 组为现有蓝天云
   香港 url-test 组），选「日本家宽-新加坡线」测延迟。
2. 出口验证：浏览器查出口 IP，应为东京家宽 `43.251.184.116`；
   不是这个 IP 就说明链没走通，不要交付。
3. 对照组：同一时间测现有「蓝天云香港 → 香港机 → 东京」链延迟，
   记录两条链的延迟差（预期新加坡线慢约 60ms）。
4. 直连对照（可选）：去掉 dialer-proxy 直连新加坡节点测一次，
   得到服务器预置版的真实延迟。
5. 稳定性：挂 24 小时看 Altare 应用日志和中转站巡检有无异常、
   有无风控警告。

## 回滚

1. Altare 控制台把镜像改回 `calciumion/new-api:latest`，重新部署。
2. 新增的 CHAIN_*/TOKYO_* env 可以留着（原镜像忽略它们），也可删。
3. 数据在 /data，换镜像不丢；若部署后中转站数据异常，用第 1 步的
   备份恢复。
4. 客户端订阅里删掉「日本家宽-新加坡线」节点即可，现有订阅其余
   节点不受影响。

## 风险

- **封号连带**：免费托管跑代理可能触发 Altare 风控，账号被封则
  AI 中转站一起下线。建议先只自用测试，不并入付费订阅。
- **无 SLA**：免费档节点会中断、条款可能变；流量额度未核实。
- **WS 限制**：只有 TCP over WS，无 UDP；游戏/语音类 UDP 流量
  走不了这条链。Xray 26.x 已把 WS 传输标记为 deprecated（本地
  `xray run -test` 实测有此警告、配置仍通过），将来大版本可能移除，
  长期用要迁 XHTTP；本次测试不受影响。
- **延迟预期**：香港→新加坡→东京是三角形绕路，预期比现有香港链
  慢约 60ms；价值在验证服务器预置版可行性，不是提速。
- **凭据面**：东京家宽账号密码会进入 Altare env；平台侧可见性
  按「服务商能看到」对待，测试结束若弃用，建议轮换家宽密码。
