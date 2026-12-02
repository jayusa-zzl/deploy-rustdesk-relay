---
name: deploy-rustdesk-relay
description: 在用户管理的 Linux VPS 上自动部署、复用或验证 RustDesk Server OSS 的 hbbs 和 hbbr。适用于用公网 IPv4、SSH 用户名和交互密码搭建无域名远控中继，配置主机与云防火墙，交付客户端地址、公钥和验证结果。
---

# 部署 RustDesk 自建中继

把用户指定的单台 Linux VPS 配置成可供 RustDesk 客户端使用的 ID 和中继服务器。按本次输入生成地址，从本次服务器读取公钥。部署参考 [自建中继指南](https://github.com/atongrun/rustdesk-relay-guide) 和 [官方 Compose](https://rustdesk.com/oss.yml)。

## 登录目标

1. 读取请求中已有的公网 IPv4 和 Linux 用户名，只询问缺项。默认尝试 SSH 22；若用户指定端口则使用该端口。连接超时时检查实例状态、SSH 入站规则和已知端口。只操作用户指定的目标。
2. 使用可交互的 OpenSSH 终端或已授权的凭据连接器。让用户在 SSH 的隐藏输入提示中键入密码；普通登录用户需要 sudo 权限，可在同一终端按提示提权。密码只交给认证提示，不在聊天、命令参数、环境变量、部署文件或日志中保存。主机密钥首次出现时用云控制台或管理员经独立可信渠道提供的主机指纹核对；若已知指纹变化，先核实实例身份。
3. 在技能目录中执行下列入口，把大写占位符替换为实际值。在 Windows 或 Linux 上均使用 Python 3 和系统 OpenSSH。执行器没有可供用户输入密码的终端时，优先使用已授权且目标明确的云命令助手，在目标上以 root 执行原样的 `scripts/deploy.sh`。云控制台登录由用户在登录界面完成。若执行器既没有安全交互终端也没有云命令助手，可在用户本机可交互的 PowerShell 或终端使用同一入口（Linux 通常为 python3）。
   
   ```text
   python scripts/deploy.py PUBLIC_IPV4 LOGIN_USER
   python scripts/deploy.py PUBLIC_IPV4 LOGIN_USER --port SSH_PORT
   ```

   两行是默认端口和自定义端口的两种调用方式，选择一行。等待退出、检查输出，区分认证失败、软件源失败和服务启动失败。超时后先读容器与任务状态，再决定是否重试。

## 执行部署与配置防火墙

- 执行前确认目标主机运行 Linux、使用 systemd，并检查目标端口、Docker 使用情况和已有 RustDesk 部署。遇到生产服务冲突、已有不同的 Compose、端口被其他服务占用，先查明所有者，再决定是否需要迁移。
- 脚本在缺少依赖时为 Debian、Ubuntu 或适配的 RPM 系安装 Docker 与 Compose。CentOS 8 软件包镜像回退仍校验 Docker 原厂签名。已有可用 Docker 的主机复用现有引擎。旧发行版软件源不可用时，按实际报错核对发行版归档源。
- 脚本下载官方 Compose 至 `/opt/rustdesk-server/compose.yml`，复用 `data/` 和已有容器。Docker Hub 不通时，从 RustDesk 的官方 GHCR 镜像拉取。重试按部署目录和已有容器执行，不覆盖用户定制或重新生成已存在的密钥。脚本输出 `RUSTDESK_PUBLIC_KEY`。
- **主机侧**：用 `ss -lntup`、`systemctl is-active firewalld`、`ufw status`（已安装时）、`iptables -S INPUT` 和 `nft list ruleset`（适用时）核对 IPv4 入站路径。缺少规则时说明并按授权仅放行 TCP 21115–21119 和 UDP 21116。UFW 已启用时可用 `ufw allow 21115:21119/tcp` 和 `ufw allow 21116/udp`。对于已运行的 firewalld，先查 `firewall-cmd --get-active-zones`，确定承载公网流量的区域，对这两个端口规格分别执行 `firewall-cmd --zone=ZONE --add-port=SPEC` 和同一命令加 `--permanent`，再查询运行和持久规则。已有有效放行或入站默认允许时记录现状。保留现有 SSH 访问和其他业务规则。
- **云侧**：优先用已有的已授权控制台会话或云管理连接器匹配公网 IP、地域和实例，读取现有规则。按用户的来源范围添加缺项；需要所有 IPv4 可达时写明来源 `0.0.0.0/0`，依界面和授权要求确认后提交。阿里云轻量实例进入「防火墙 → 添加规则」，TCP 范围填 `21115/21119`，UDP 填 `21116`，回读两行状态。已有规则覆盖时复用。SSH 登录权限与云账号权限独立；公网 IP 和 Linux 密码足以登录获准的主机，修改云侧规则还需要云管理授权。缺少授权时完成主机部分，指出具体实例、两条规则和待验证状态。

## 验证与交付

1. 核对脚本退出码、两个容器状态、五个 TCP 本机连接、UDP 21116 监听和非空公钥。需要单独复查时运行 `python scripts/deploy.py PUBLIC_IPV4 LOGIN_USER --verify`；云命令助手中可用 `bash deploy.sh --verify`（脚本已上传时）。出错时查看 `docker compose -f /opt/rustdesk-server/compose.yml logs --tail 80 hbbs hbbr`，仅摘录相关报错。
2. 有可用的外部网络时，从它测试目标公开的 TCP 端口。UDP 本地监听、云规则已启用和真实客户端注册分别记录。若外部探测环境被限制，注明检测边界。
3. 向用户交付可复制的表格：ID 服务器填本次公网 IPv4，中继服务器填同一 IP 加 `:21117`，API 留空，Key 填刚从 `data/id_ed25519.pub` 读取的完整公钥。私钥 `data/id_ed25519` 留在服务器。
4. 用户提供两台设备并同意测试时，两端填入同一组配置，完全退出再启动，确认就绪；主控连接被控数字 ID，检查远控画面。要验证中继，使用目标 ID 加 `/r` 建立连接并核对会话类型。有一项未实测就准确标注，设备验收可按用户要求暂缓。
