# 盘丝洞

> 筋斗云系列 · 把全球的网线都盘进来。
> 基于 [Aimilibot/X-MILI](https://github.com/Aimilibot/X-MILI) 二次开发，许可证 GPL-3.0，保留原作者署名与 LICENSE 文件。
> 出自《八戒哥科技》：筋斗云装了代理没走通？先拿盘丝洞顶上。

盘丝洞是精简版 3X-UI 面板＋VPNGate 模块：你现成的 Xray 节点进去，出来就套上住宅 IP。本版只做一件事——**让装筋斗云没走通的小白，也能装得上、验得出、卡住知道为什么**。

- 官网频道：《八戒哥科技》 https://www.youtube.com/@bajiegekeji
- 交流群： https://t.me/bajiewankeji
- 本仓库： https://github.com/cncabc-sketch/pansidong
- 同系列主项目：**筋斗云**（多出口代理池＋驱动 API，进阶版） https://github.com/cncabc-sketch/jindouyun

## 本版与原版的差异（二次开发说明）

### 面板
| 改动 | 说明 |
| --- | --- |
| 国家后显示 IP 数量 | VPNGate 固定连接的国家列表里，每个国家后面标当前可用 IP 数（如 `Japan (JP) · 93 个IP`），不用点进去数 |
| 火眼金睛检测 | VPNGate 面板新增「火眼金睛检测」按钮：点一下**批量检测列表里全部节点**（走 ip-api 批量接口，一次请求查完），表格多一列「纯净度」徽章（优/良/差），先验货再挑最干净的连；同时对当前出口 IP 校验**实际出口国家与所选国家是否一致**，不一致直接标出来 |
| 一键导出 Clash 订阅 | 入站菜单新增「导出 - Clash 订阅（一键导入）」；客户端二维码弹窗里多了一个 Clash 订阅码，点一下复制链接，导入 Clash 即用（原版有 Clash 订阅服务但入口藏得深，本版把它拎到明面上） |
| 联系方式换成我们的 | 侧边栏删掉原作者的 GitHub/Telegram 按钮，底部换成我们的 GitHub、YouTube、TG 群 |
| 删除「产品推荐」 | 原作者的 VPS 带货页（菜单、路由、页面）整页移除 |
| 改名「盘丝洞」 | 侧边栏品牌、登录页、安装脚本、管理菜单统一改名盘丝洞 |

### 脚本与仓库
| 改动 | 说明 |
| --- | --- |
| 修安装坑 | `DockerInit.sh`、`DockerEntrypoint.sh` 补上可执行权限；`install-docker.sh` 克隆源码后自动 `chmod +x`，再也不会报权限错 |
| 装前自检 | 安装开始先查可用内存、根分区空间、`/dev/net/tun`，不够当场提醒，不让装到一半瞎猜 |
| 装完小抄 | 安装成功后终端直接打出下一步：放行安全组端口 → VPNGate 连日本节点 → 路由指到 vpngate → 导出 Clash 订阅 → `ml check` 自检 |
| `ml check` 自检命令 | 一键查容器、TUN、VPNGate 连接，再自动探测本机测试入站查真实出口 IP，给简易纯净度评级（与面板火眼金睛同一套 ip-api 逻辑） |
| 下载源换成盘丝洞仓库 | `install.sh`、`install-docker.sh`、`update.sh`、`x-ui.sh` 里的源码/更新地址全部指向本仓库，不再从原仓库拉取 |
| 低内存构建 | Dockerfile 加了依赖分层缓存与构建缓存挂载，并给 Go 编译加串行＋内存上限（GOFLAGS=-p=1、GOMEMLIMIT）：原版在 1–2G 内存的小 VPS 上冷构建会把编译器 OOM 杀掉（实测 2G 机必挂），本版稳过 |
| 移除 `features_cc.b64` | 原仓库根目录一个约 45KB 的 base64 文件，解码后是 Chromium 2018 年的 `net/base/features.cc`（网络功能开关列表）；全仓没有任何代码、脚本、Dockerfile 引用它，面板运行完全不需要。已审计定性并从本版移除，不影响构建与运行 |

## 待更新（计划中）

- **HY2 高速入站做进一键安装**：Reality 走 TCP，国内到海外这段容易被压速；计划让安装脚本自动旁挂一个独立的 Hysteria2 服务（UDP 8444），流量经本地 socks 喂回 VPNGate 隧道，出口仍是住宅 IP，并提醒用户在云厂商安全组放行 UDP 端口。注：面板内置的 hysteria 入站与 Clash/mihomo 客户端不互通（认证报 404），所以走独立服务——该方案已在作者的悉尼实例上手工部署并实测跑通（2026-12-07），下一版并入安装脚本。

## 一键安装（Docker 版，推荐）

```bash
bash <(curl -Ls https://raw.githubusercontent.com/cncabc-sketch/pansidong/main/install-docker.sh)
```

要求：root、能跑 Docker 的 Linux VPS（Debian/Ubuntu/CentOS 等都行）；VPS 需支持 TUN/TAP（OpenVZ/LXC 机先在服务商面板开 TUN）。

安装时会问语言（选简体中文）、面板账号密码端口（直接回车随机生成，更安全）。装完终端会打出面板地址、账号、密码和下一步小抄，收好。

## 装完四步（跟着视频走）

1. **放行端口**：去云服务器安全组，放行安装完成时输出的面板端口。
2. **连 VPNGate**：打开面板 → 落地节点 → VPNGate → 拉取节点列表 → 选日本节点 → 点连接。等 OpenVPN 连上；顺手点「火眼金睛检测」验一下纯净度和出口国家。
3. **加路由**：在出站规则里把你的入站（比如 443 那个）指到 `vpngate` 出站，保存。**这一步不做，流量不会走住宅出口**——最容易忘。
4. **导出订阅**：订阅节点页 → 入站菜单 →「导出 - Clash 订阅（一键导入）」，把链接导入 Clash，完事。

然后跑自检：

```bash
ml check
```

它会告诉你 TUN 通不通、VPNGate 连没连、出口是哪个国家的什么运营商、纯净度优/良/差。纯净度是 ip-api 多信号简易自检（住宅/机房/代理标记），不是权威评分，仅供判断「这个节点能不能拿去注册养号」参考。

## 八戒实测翻车清单（装不通先对这张表）

| 症状 | 原因 | 办法 |
| --- | --- | --- |
| 构建失败，报 `DockerInit.sh: Permission denied` | 原版脚本没给执行权限 | 本版已修；用原版的话先 `chmod +x DockerInit.sh` |
| 面板打不开 | 安全组/防火墙没放行面板端口 | 去云服务器安全组放行安装输出的那个端口 |
| VPNGate 连接失败 | VPS 没开 TUN | 确认 `/dev/net/tun` 存在；OpenVZ/LXC 机去服务商面板开 TUN |
| 连上了但出口还是机房 IP | 路由忘了指到 vpngate | 出站规则里把入站指到 `vpngate` 出站，保存配置 |
| 火眼金睛显示出口国家不一致 | 实际出口跟所选国家对不上（节点虚标或已漂移） | 换一个节点重连，再检测 |
| `ml check` 说找不到测试入站 | 没建测试入站 | 面板加一个 Mixed 测试入站（比如 11080，仅本机用，**不要在安全组放行**），路由指到 vpngate |

## 常用命令

```bash
ml            # 打开管理菜单
ml check      # 自检：TUN、VPNGate、出口 IP、简易纯净度
ml status     # 查看状态
ml log        # 查看日志
ml update     # 更新到盘丝洞最新版
ml uninstall  # 卸载（数据目录保留）
```

## 服务器推荐

本项目一台 VPS 就能跑。以下为博主在用的商家推荐链接，通过链接购买博主可获得少量返佣，不影响你的价格。

| 商家 | 特点 | 链接 |
| --- | --- | --- |
| 搬瓦工 BandwagonHost | 老牌 VPS 商家，有 CN2 GIA 等对国内友好的线路，低价入门款就够跑本项目 | [进入官网](https://bandwagonhost.com/aff.php?aff=86437) |

## 实话实说

- 它是筋斗云的简易版：单出口、换节点手动点、没有纯净度数据库打分（只有 ip-api 简易自检）、没有多出口池、不会掉线自动切换。胜在装得快、用得简单。
- 住宅出口实测速度就几兆：看视频别想，注册、养号够用。
- VPNGate 是志愿者公益节点，IP 会轮换、节点会下线，掉了就换一个重连。
- 基于 Aimilibot/X-MILI（GPL-3.0）二次开发；3X-UI、Xray、VPNGate 等上游项目的权利归各自作者。
