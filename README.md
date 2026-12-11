# CI/CD 演示模板

一个最小的、能真实跑通的 CI/CD 模板：

```
git push main
   → GitHub Actions 构建 Docker 镜像
   → 推送到国内镜像仓库（阿里云 ACR / 腾讯云 TCR）
   → SSH 登录服务器，docker compose pull + up -d
   → 健康检查，失败则 Actions 标红
```

这个演示项目是一个 Nginx 静态页，镜像很小（约 50MB），适合先把链路跑通。跑通后，把 `Dockerfile` 和 `site/` 换成你自己的项目即可，流水线文件基本不用改。

## 目录说明

| 文件 | 作用 |
|---|---|
| `Dockerfile` | 把 `site/` 打包成 Nginx 镜像，并把提交号写进 `version.txt` |
| `docker-compose.yml` | 服务器上怎么跑这个镜像（端口 8080） |
| `.github/workflows/deploy.yml` | 主流水线：push 到 main 时构建 + 部署 |
| `.github/workflows/ci.yml` | PR 时只构建不部署，用于提前发现错误 |
| `site/index.html` | 演示页面，会显示当前部署的版本号 |

---

## 一次性配置（大约 30 分钟）

### 第 1 步：创建镜像仓库

选你服务器所在云的免费个人版镜像仓库，二者选一：

**阿里云容器镜像服务 ACR（个人版，免费）**
1. 登录阿里云 → 容器镜像服务 → 创建个人版实例
2. 创建命名空间（如 `myns`）和镜像仓库（如 `cicd-demo`）
3. 记下仓库地址，形如 `registry.cn-hangzhou.aliyuncs.com/myns/cicd-demo`
4. 在控制台设置"镜像仓库登录密码"（独立密码，不是阿里云登录密码）

**腾讯云容器镜像服务 TCR（个人版，免费）**
1. 登录腾讯云 → 容器镜像服务 → 个人版
2. 创建命名空间和仓库
3. 记下仓库地址，形如 `ccr.ccs.tencentyun.com/myns/cicd-demo`
4. 控制台会给出登录用户名和密码

> 建议镜像仓库地域和服务器地域一致，拉取最快。

### 第 2 步：服务器准备

SSH 登录服务器，执行：

```bash
# 确认 docker compose 可用（v2 插件，输出类似 v2.x）
docker compose version

# 登录镜像仓库（输入第 1 步的用户名和密码）
docker login registry.cn-hangzhou.aliyuncs.com

# 创建部署目录
mkdir -p /opt/apps/cicd-demo
cd /opt/apps/cicd-demo
```

把仓库里的 `docker-compose.yml` 传到 `/opt/apps/cicd-demo/`，然后新建 `.env`：

```bash
# /opt/apps/cicd-demo/.env
IMAGE=registry.cn-hangzhou.aliyuncs.com/myns/cicd-demo:latest
```

> `.env` 里的地址换成你自己的仓库地址。`docker compose` 会用它来拉镜像。

### 第 3 步：生成部署专用 SSH 密钥

在**你本地电脑**执行（不要用你的日常登录密钥）：

```bash
ssh-keygen -t ed25519 -C "github-actions-deploy" -f ~/.ssh/cicd_deploy -N ""

# 把公钥装到服务器
ssh-copy-id -i ~/.ssh/cicd_deploy.pub root@你的服务器IP
```

验证能免密登录：

```bash
ssh -i ~/.ssh/cicd_deploy root@你的服务器IP
```

### 第 4 步：在 GitHub 仓库里配置密钥

打开仓库 → Settings → Secrets and variables → Actions。

**Secrets（加密，看不到）**

| 名称 | 值 |
|---|---|
| `SSH_HOST` | 服务器公网 IP |
| `SSH_USER` | 登录用户，如 `root` |
| `SSH_KEY` | 私钥全文：`cat ~/.ssh/cicd_deploy` 的输出（含 BEGIN/END 行） |
| `SSH_PORT` | SSH 端口，默认 `22` |
| `REGISTRY_USERNAME` | 镜像仓库登录用户名 |
| `REGISTRY_PASSWORD` | 镜像仓库登录密码 |

**Variables（明文，方便查看）**

| 名称 | 值 |
|---|---|
| `REGISTRY` | 仓库域名，如 `registry.cn-hangzhou.aliyuncs.com` |
| `IMAGE_NAME` | 命名空间/仓库名，如 `myns/cicd-demo` |

---

## 第一次部署

```bash
cd ~/Projects/cicd-demo
git init
git add .
git commit -m "init: CI/CD demo"
git remote add origin git@github.com:你的用户名/cicd-demo.git
git push -u origin main
```

push 后打开 GitHub 仓库的 **Actions** 页，会看到 `Build and Deploy` 在跑：

1. `Build and push image` 构建并推送镜像
2. `Deploy via SSH` 登录服务器拉取并重启容器

两个都变绿后，浏览器访问：

```
http://你的服务器IP:8080
```

页面显示的版本号应该等于这次提交的 commit SHA（在 GitHub 提交记录里能看到）。**看到这个 SHA，说明整条链路真的通了。**

改一下 `site/index.html` 里的文字，再 commit + push，刷新页面，看到新文字即为成功。

## 日常使用

```bash
git add .
git commit -m "改点东西"
git push
```

推送后自动构建 + 部署，不用再手动登服务器。

## 回滚

每次构建都推送了 `commit SHA` 标签，镜像仓库里能找到历史版本。

在服务器上：

```bash
cd /opt/apps/cicd-demo
# 把 .env 里的 :latest 改成要回滚的 commit SHA，然后：
docker compose up -d
```

想恢复最新版，把 `.env` 改回 `:latest` 再执行一次即可。

## 换成你自己的项目

| 你的项目类型 | 要改的 |
|---|---|
| 前端（React/Vue） | `Dockerfile` 加构建阶段，把 `dist/` 拷进 Nginx 镜像；或直接 `COPY` 已构建产物 |
| Node 后端 | `Dockerfile` 用 `node:20-alpine`，`CMD ["node","server.js"]`；`site/` 删掉 |
| Java / Go | 多阶段构建：先编译，再把产物拷进运行时镜像 |
| 需要数据库 | 在 `docker-compose.yml` 里加 `db` 服务，用 `depends_on` 和健康检查 |

流水线 `deploy.yml` 基本不用动，因为它只关心"镜像名 + compose 目录"。

## 常见问题

**Q: 为什么不用 GitHub 自带的 `ghcr.io`？**
国内服务器拉取经常很慢甚至超时。阿里云/腾讯云的免费个人版仓库和服务器同区域，拉取是秒级的。

**Q: Actions 报 `docker compose: command not found`？**
服务器上的 Docker Compose 是 v1（`docker-compose`）。装 v2 插件即可，现在各大云镜像源都有。

**Q: 健康检查失败怎么办？**
Actions 日志里会带上 `docker compose logs` 的尾部。最常见原因是端口冲突（8080 被占用）或服务器登录镜像仓库失败（`docker login` 过期了，重新登录一次）。

**Q: 8080 端口从外部访问不到？**
检查云厂商控制台的**安全组/防火墙**有没有放行 8080。这个演示为了方便直接暴露了 8080，正式项目建议只在服务器本机监听，再用 Nginx 转发 80/443。

**Q: 服务器 SSH 端口不是 22？**
改 GitHub Secrets 里的 `SSH_PORT` 即可，流水线会自动用这个端口。

## 下一步可以加的

- 域名 + HTTPS：服务器装 Nginx 反代到 `127.0.0.1:8080`，用 certbot 申请证书
- 部署前备份：在 compose 里加数据库卷，部署前 `docker compose exec db pg_dump`
- 通知：部署结果推送到企业微信/钉钉/邮件
- 分支策略：`dev` 分支自动部署到测试环境，`main` 部署到生产
