# Aliyun ApsaraDB Prerequisites — MongoDB & Redis

This runbook covers the **one-time Aliyun console steps** before the deployment
overlay in `deploy/README.md` can be applied. Every step assumes the operator
already has:

- An Alibaba Cloud (国际版 / 国内版) 主账号 or RAM 子账号 with
  `AliyunMongoDBFullAccess` + `AliyunKvStoreFullAccess` + ECS permissions.
- The intended deployment region picked (e.g. `华东1（杭州）`).
- A VPC + vSwitch ready in that region (recommended: create one named
  `rct-prod` with a `/24` CIDR).

> All IPs in examples are illustrative. Substitute your real values.

---

## 0. Read the security stance first

| Topology | Recommended network path |
|---|---|
| ECS, MongoDB, Redis same region & VPC | **Private VPC + IP whitelist** — public access off |
| Different regions | **CEN transit gateway** (see `deploy/README.md`) |
| Operator's laptop | **SSH tunnel through a bastion ECS**, NOT public Mongo/Redis |
| One-off migration | Public access **on for ≤30 min, then off** |

Production rule: keep 27017 / 6379 off the public internet whenever possible.

---

# 1. ApsaraDB for MongoDB

## 1.1 Buy the instance

Console: `云数据库 MongoDB 版` → `创建实例`.

Settings that matter for this project:

| Field | Recommended |
|---|---|
| 地域 | Same region as the ECS (`华东1` etc.) |
| 网络类型 | **专有网络（VPC）** |
| VPC + 交换机 | Pick the `rct-prod` VPC + a vSwitch in **two availability zones** |
| 副本集 | **三节点**（1 主 + 1 备 + 1 投票）；this is required by `VerifySchema` |
| 规格 | 1C2G 起步够用 |
| 数据库版本 | MongoDB 7.0 |
| 存储 | ESSD PL1, 20 GB |
| root 密码 | Generate with `openssl rand -base64 32` and store in 1Password |
| 备份 | 7 天保留默认 |

After creation the console shows:

- **内网连接地址**: `dds-xxx1.mongodb.rds.aliyuncs.com:3717,dds-xxx2:3717`
- **replicaSet name**: `rs-xxx`

Save both — they form the basis of `MONGODB_URI`.

## 1.2 Whitelist the ECS

```
实例 → 数据安全性 → 白名单 → 添加
  - 名称: rct-ecs
  - IP地址段: <ECS 私网 IP>/32  (NOT 0.0.0.0/0)
```

For multiple ECS instances add each one, or whitelist the whole vSwitch CIDR
(`/24` is fine inside a private VPC).

Verify the whitelist is wired correctly:

```bash
# From inside the ECS
(echo > /dev/tcp/dds-xxx1.mongodb.rds.aliyuncs.com/3717) 2>/dev/null \
    && echo "✓ mongo TCP 3717 reachable"
```

If it fails: check (1) ECS is in the same VPC, (2) security group allows
outbound 3717, (3) the whitelist contains the ECS' actual private IP (not the
public NAT IP).

## 1.3 Create the application account

**Do NOT use `root` for the backend.** Create a dedicated account:

```javascript
// via mongosh from the ECS (after auth with root)
use admin
db.createUser({
  user: "rct_app",
  pwd: "<paste-strong-pwd>",
  roles: [
    { role: "readWrite", db: "rcthub" }
  ]
})

// sanity
db.auth("rct_app", "<strong-pwd>")
```

Or via console:

```
实例 → 账号管理 → 创建账号
  账号名: rct_app
  密码:   <strong-pwd>  (32+ chars; reuse the openssl rand output)
  授权库: rcthub
  角色:   readWrite
```

Optional: a read-only account for backup / BI.

```javascript
db.createUser({
  user: "rct_ro",
  pwd: "<another-pwd>",
  roles: [{ role: "read", db: "rcthub" }]
})
```

## 1.4 Enable TLS (optional but recommended)

```
实例 → 数据安全性 → SSL 加密 → 立即开通
  → 等待几分钟生效
  → 顶部「下载 CA 证书」 → 保存为 deploy/certs/mongo-ca.pem
```

The TLS toggle is free and the certificate covers the cluster's
DNS names. Wire it into the backend via
`MONGODB_TLS_CA_FILE=/etc/ssl/rcthub/mongo-ca.pem` (see
`deploy/env/backend.env.example`).

Verify with `openssl`:

```bash
echo | openssl s_client -connect dds-xxx1.mongodb.rds.aliyuncs.com:3717 \
    -CAfile deploy/certs/mongo-ca.pem -verify_return_error -no_ign_eof \
    2>&1 | grep -E 'Verify return code|subject='
# expect: Verify return code: 0 (ok)
```

## 1.5 Public access — temporary only

Skip this section in production. Use it only when:

- Migrating from outside Alibaba Cloud
- Running ad-hoc queries from a developer laptop
- The ECS is in a different account and you have not set up CEN yet

```
实例 → 数据安全性 → 公网连接地址 → 申请
  → 等待生成: dds-xxx.mongodb.public.rds.aliyuncs.com:3717
实例 → 数据安全性 → 白名单 → 添加 → 当前公网 IP /32
```

Test:

```bash
mongosh "mongodb://rct_app:PWD@dds-xxx.mongodb.public.rds.aliyuncs.com:3717
         /?replicaSet=rs-xxx&authSource=admin&tls=true&tlsCAFile=/path/ca.pem"
```

**Turn it off when done** (`实例 → 数据安全性 → 公网连接 → 关闭` and clear
the whitelist). Public bandwidth is throttled to 5 Mbps and exposes the
cluster to the open internet.

### SSH tunnel alternative (preferred over public access)

```bash
# From your laptop, after adding the bastion ECS to the whitelist
ssh -N -L 27017:dds-xxx1.mongodb.rds.aliyuncs.com:3717 \
       -L 6379:r-xxxx.redis.rds.aliyuncs.com:6379 \
       bastion@<bastion-public-ip>

# In another terminal
mongosh "mongodb://rct_app:PWD@127.0.0.1:27017/?replicaSet=rs-xxx&authSource=admin"
redis-cli -h 127.0.0.1 -p 6379 -a <pwd>   # then AUTH
```

## 1.6 Final URI shape

```ini
MONGODB_URI=mongodb://rct_app:<urlencoded-password>@dds-xxx1.mongodb.rds.aliyuncs.com:3717,dds-xxx2.mongodb.rds.aliyuncs.com:3717/?replicaSet=rs-xxx&authSource=admin&w=majority&readConcernLevel=majority
MONGODB_NAME=rcthub
MONGODB_TLS_CA_FILE=/etc/ssl/rcthub/mongo-ca.pem    # omit line entirely if TLS off
```

URL-encode special chars in the password (e.g. `@` → `%40`, `:` → `%3A`).

---

# 2. ApsaraDB for Redis

## 2.1 Buy the instance

Console: `云数据库 Tair（Redis 企业版）` or `云数据库 Redis 版（社区版）`.

| Field | Recommended |
|---|---|
| 地域 | Same as ECS |
| 网络类型 | 专有网络 |
| 版本 | Redis 7.0 community (or Tair 持久内存版) |
| 规格 | 1 GB 内存足够 |
| 副本数 | 1 主 + 1 备 |
| 架构 | 标准架构；不需要 cluster |

## 2.2 Whitelist the ECS

```
实例 → 白名单 → 修改 → 添加
  - 默认白名单 default 已经包含 127.0.0.1, remove it for production
  - 新增: rct-ecs → <ECS 私网 IP>/32
```

Verify:

```bash
redis-cli -h r-xxxx.redis.rds.aliyuncs.com -p 6379 ping
# expect: (error) NOAUTH — server alive, auth required
```

## 2.3 Set the password

Either at creation time or via `实例 → 账号管理 → 修改密码`. Generate a strong
one with `openssl rand -base64 32`.

## 2.4 ACL (Redis 6+, recommended)

```
实例 → 账号管理 → 创建账号
  账号名: rct_app
  密码:   <strong-pwd>
  默认权限: 读写
  可访问 DB: db0
```

CLI login:

```bash
redis-cli -h r-xxxx.redis.rds.aliyuncs.com -p 6379 --user rct_app -a <pwd>
> AUTH rct_app <pwd>
> ACL WHOAMI
"rct_app"
> PING
PONG
```

For Redis 5 or community-edition without ACL, use the single instance password.

## 2.5 TLS (optional)

Redis community edition: `实例 → SSL 设置 → 立即开通 → 下载证书 → deploy/certs/redis-ca.pem`.

Tair: TLS is built-in once you toggle it on; the same CA file works for all
ports.

```bash
echo | openssl s_client -connect r-xxxx.redis.rds.aliyuncs.com:6379 \
    -CAfile deploy/certs/redis-ca.pem -verify_return_error -no_ign_eof \
    2>&1 | grep -E 'Verify return code|subject='
```

## 2.6 Public access — temporary only

Same rules as MongoDB. Public Redis bandwidth is hard-capped at **1 Mbps**;
don't even think about using it for match-time traffic.

```
实例 → 连接信息 → 申请公网连接地址
实例 → 白名单 → 添加 ECS 公网 IP / 跳板机
```

Always disable when finished.

## 2.7 Final URI shape

```ini
REDIS_ADDR=r-xxxx.redis.rds.aliyuncs.com:6379
REDIS_PASSWORD=<urlencoded-password>     # omit line if using ACL below
REDIS_USER=rct_app                        # omit for Redis 5 / password-only
REDIS_DB=0
REDIS_TLS_CA_FILE=/etc/ssl/rcthub/redis-ca.pem   # omit if TLS off
REDIS_TLS_INSECURE_SKIP_VERIFY=false     # forbidden in production
```

Note: `go-redis/v9` does NOT consume URL-encoded credentials from `REDIS_ADDR`.
If your password has `:` or `@`, URL-encode it inside `REDIS_PASSWORD`. For
Redis 6 ACL mode, pass `--user rct_app` via go-redis `Options.Username`.

---

# 3. Post-checklist

- [ ] MongoDB whitelist contains the ECS private IP only (no 0.0.0.0/0)
- [ ] Redis whitelist contains the ECS private IP only
- [ ] MongoDB `rct_app` account exists with `readWrite` on `rcthub`
- [ ] Redis `rct_app` ACL or instance password is stored in 1Password / KMS
- [ ] CA cert files saved to `deploy/certs/` (NOT committed)
- [ ] `bash deploy/scripts/inspect.sh` exits 0
- [ ] `make deploy-up` + `curl http://127.0.0.1:8080/health` returns 200
- [ ] If public access was used, **public toggle is OFF and whitelist cleared**

If any box is unchecked, do not proceed with `make deploy-up`.

---

# 4. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `connection refused` from ECS to MongoDB | ECS is in different VPC or security group blocks 3717 | Move ECS to same VPC, add rule |
| `NOAUTH Authentication required` | URL didn't carry credentials or password not URL-encoded | Re-build URI; check `REDIS_PASSWORD` URL escaping |
| `bad auth` | Wrong account name for ACL mode | Use `Username` field for ACL; old single-password mode doesn't accept username |
| `x509: certificate signed by unknown authority` | Wrong CA file | Re-download; check the cert is for the right instance cluster |
| `tls: first record does not look like a TLS handshake` | Console SSL toggle off but client enabled | Disable `MONGODB_TLS_CA_FILE`/`REDIS_TLS_CA_FILE`, or enable SSL in console |
| `getaddrinfo ENOTFOUND dds-xxx.mongodb.public.rds.aliyuncs.com` | Public toggle not enabled | Enable in console OR use private address |
| `MongoServerSelectionError: server selection timed out` | Whitelist empty or wrong | Check console → 白名单 |