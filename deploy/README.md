# Deployment — Aliyun (ECS + ApsaraDB MongoDB + ApsaraDB Redis)

本目录是为"**比赛期间短时拉起**"部署设计的可复用底座。生产只跑 backend + frontend
两个进程；MongoDB 与 Redis 用 ApsaraDB 托管实例，**不在容器里跑**。

## 资源约定

| 角色 | 阿里云产品 | 备注 |
|---|---|---|
| 后端 Go server | 云服务器 ECS（华东/华北） | 跑 `rcthub-backend` 容器，1.5 GB 内核足够 |
| 前端 Next.js | 云服务器 ECS（同上） | 跑 `rct-hub` standalone server |
| 数据库 | 云数据库 MongoDB | **必须选副本集**（matchcommand 用事务） |
| 缓存 / Session | 云数据库 Tair/Redis 社区版 | 1 GB 起步 |
| 静态资源 | DCDN / CDN（可选） | 国内备案域名解析 |
| TLS | Caddy 或 Nginx + Certbot | 同台 ECS |

## 目录

```
deploy/
├── README.md                       — 你正在看的总览
├── mongodb/healthcheck.js          — mongosh 自检脚本（docker compose 用）
├── env/
│   ├── backend.env.example         — 后端生产 env 模板（填阿里云值）
│   └── frontend.env.example        — 前端生产 env 模板
├── nginx/rct.conf                  — 反向代理 + WebSocket（裸 nginx 路径）
├── baota/                          — 宝塔面板专用：站点反代片段
│   ├── README.md                   — 宝塔操作步骤
│   ├── rct-backend.conf            — api.example.com 站点「配置文件」
│   └── rct-frontend.conf           — www.example.com 站点「配置文件」
└── scripts/
    ├── deploy.sh                   — 一键拉起 / 升级 / 回滚
    ├── inspect.sh                  — 验证 ECS → Mongo / Redis 可达 + 端口占用
    ├── backup.sh                   — mongodump 打包（比赛 archive）
    ├── restore.sh                  — mongo restore
    └── wait-for-it.sh              — tcp/port 健康等待
```

## 一次性准备（首次部署）

1. 在阿里云控制台：
   - 买一台 ECS（建议 c7 2C4G + 5 Mbps 公网），分配弹性 IP
   - 装宝塔面板（推荐）；宝塔自带 nginx + Docker CE 插件
   - 买 ApsaraDB for MongoDB 副本集（至少 1 主 1 备 + 1 投票，1 个月包月）
   - 买 ApsaraDB for Redis 社区版 1 GB，**和 ECS 同一 VPC**
2. ECS 安全组放开 80/443（公网入站）；宝塔面板默认 8888（建议改非标 + IP 白名单）
3. MongoDB / Redis 白名单 ECS 私网 IP；**不要把 27017 / 6379 暴露公网**
4. 在 osu! OAuth 控制台把 callback 改到 `https://api.example.com/auth/osu/callback`

> 在执行第 1 步前先读 [`aliyun-prerequisites.md`](aliyun-prerequisites.md)：
> 涵盖 MongoDB / Redis 的购买参数、白名单、账号、TLS、可选公网访问（仅一次性迁移用），
> 以及 SSH 隧道替代公网访问的标准做法。
>
> ECS 已装宝塔的话，直接读 [`baota/README.md`](baota/README.md)：
> 宝塔站点、反代、SSL、Docker CLI 走法都齐了。

## 部署流水线

```bash
# 1. 拷贝模板并填阿里云值（手动）
cp deploy/env/backend.env.example  deploy/env/backend.env
cp deploy/env/frontend.env.example deploy/env/frontend.env
$EDITOR deploy/env/*.env

# 2. 验证可达（不会改任何东西）
bash deploy/scripts/inspect.sh

# 3. 首次：初始化数据库（创建集合/索引/校验器）
make deploy-build
docker run --rm \
  --env-file deploy/env/backend.env \
  --network host \
  rcthub-backend:prod \
  initdb -seed -admin-id=<your osu id>

# 4. 起后端 + 前端
docker compose -f docker-compose.deploy.yml \
  --env-file deploy/env/backend.env up -d

# 5. 宝塔站点反代（详见 deploy/baota/README.md）
#    网站 → api.example.com / www.example.com → 设置 → 反向代理 → 粘贴对应 conf

# 6. 宝塔 SSL（Let's Encrypt 一键）
```

# 6. 上线证书（Caddy 或 Certbot）
```

## 比赛期常用命令

```bash
make deploy-tail          # 实时看日志
make deploy-ps            # 容器状态
make deploy-shell         # 进容器（distroless 内无 shell，会报错，按需 exec alpine）
make deploy-backup        # mongodump 到 ./backups/
bash deploy/scripts/inspect.sh   # 连通性 + Mongo 副本集 + Redis ping
```

## 比赛后（30 分钟收尾）

```bash
# 1. 排空 SLB（新流量不再进来）
# 2. 备份
make deploy-backup

# 3. 停服 + 释放资源
make deploy-down
# 阿里云控制台释放 ECS（按量）/ Redis（按量）
# MongoDB 包月可以继续保留当开发环境
```

## 升级流程（in-place rolling）

```bash
git pull
make deploy-build
make deploy-up
make deploy-tail
# 一旦看到 "server started"，执行下面这条确认健康：
curl -fsS https://api.example.com/health
```

## 注意事项

- `JWT_SECRET` 一旦生成不要换，否则旧 token 全部失效（race 后用户掉登录）
- 修改 `AUTH_COOKIE_DOMAIN` 会让已发 cookie 失效，要挑比赛窗口外变更
- 比赛窗口外保存 `make deploy-backup` 输出到 OSS，以便回滚后比对
- 多 ECS 实例时**所有实例必须连接同一个 ApsaraDB Redis**（README §配置里有这一约束，
  跟 Bancho IRC 的"单飞 ACK"锁有关）
