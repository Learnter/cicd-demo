# 从零搭建 CI/CD：GitHub + 腾讯云服务器 + Docker

> 本文记录了一套真实跑通的 CI/CD 流程，包括每一步做了什么、为什么这样做，以及实际踩过的坑。
> 按本文从零开始，可以完整复现。

---

## 一、最终效果

```
你在本地改代码
    ↓
git push 到 GitHub
    ↓
GitHub Actions 自动：
   1. 构建 Docker 镜像
   2. 推送到腾讯云镜像仓库
   3. SSH 登录服务器
   4. docker compose pull + up -d
   5. 健康检查，失败则 Actions 标红
    ↓
刷新浏览器，新版本已经在跑
```

全程只需要执行 `git push`，不需要登录服务器。

---

## 二、先理解几个概念

| 概念 | 大白话解释 |
|---|---|
| **CI（持续集成）** | 每次提交代码后，自动检查代码能不能构建成功 |
| **CD（持续部署）** | 构建成功后，自动把新版本部署到服务器 |
| **Docker 镜像** | 把你的程序 + 运行环境打包成一个"盒子"，到哪都能原样运行 |
| **镜像仓库** | 存放镜像的地方，类似代码的 GitHub。服务器从这里拉镜像 |
| **Docker Compose** | 用一个 YAML 文件描述"服务器上怎么跑这个镜像" |
| **GitHub Actions** | GitHub 提供的免费构建机器，在云端跑你的流水线 |

**为什么需要镜像仓库这个中间站？**
服务器不能直接从 GitHub 拿镜像，需要一个它拉得动、速度快的仓库。镜像放那里，服务器只管 `pull`。

**为什么用腾讯云的镜像仓库，不用 GitHub 自带的 ghcr.io？**
国内服务器拉取 `ghcr.io` 和 Docker Hub 经常很慢甚至超时。腾讯云 TCR 个人版免费，且与服务器同区域，拉取是秒级的。

---

## 三、本套配置的实际参数

| 项目 | 值 |
|---|---|
| GitHub 仓库 | `github.com/Learnter/cicd-demo` |
| 服务器 | 腾讯云轻量/CVM，`106.55.199.219`，登录用户 `ubuntu` |
| 镜像仓库 | 腾讯云 TCR 个人版，`ccr.ccs.tencentyun.com/crns/cicd-demo` |
| 访问端口 | `8080`（容器内 Nginx 的 80 映射到宿主机 8080） |
| 演示项目 | 一个静态 Nginx 页面，镜像约 20MB |

---

## 四、仓库结构

```
cicd-demo/
├── Dockerfile                    # 怎么把代码打包成镜像
├── docker-compose.yml            # 服务器上怎么跑这个镜像（放到服务器）
├── .github/workflows/
│   ├── deploy.yml                # push 到 main → 构建 + 部署
│   └── ci.yml                    # PR 时只构建不部署
├── site/index.html               # 演示页面
├── .dockerignore
├── .gitignore
├── README.md                     # 通用配置说明
└── TUTORIAL.md                   # 本文
```

### Dockerfile

```dockerfile
FROM nginx:1.27-alpine

ARG APP_VERSION=dev
RUN echo "${APP_VERSION}" > /usr/share/nginx/html/version.txt

COPY site/ /usr/share/nginx/html/

EXPOSE 80
```

说明：`APP_VERSION` 由流水线传入提交号，写进页面可以直观确认部署的版本。

### docker-compose.yml（放在服务器 `/opt/apps/cicd-demo/`）

```yaml
services:
  web:
    image: ${IMAGE:?请在 .env 中设置 IMAGE}
    container_name: cicd-demo-web
    restart: unless-stopped
    ports:
      - "8080:80"
```

同目录的 `.env`：

```bash
IMAGE=ccr.ccs.tencentyun.com/crns/cicd-demo:latest
```

### .github/workflows/deploy.yml

```yaml
name: Build and Deploy

on:
  push:
    branches: [main]
  workflow_dispatch:

env:
  IMAGE: ${{ vars.REGISTRY }}/${{ vars.IMAGE_NAME }}

jobs:
  build:
    name: Build and push image
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Log in to registry
        uses: docker/login-action@v3
        with:
          registry: ${{ vars.REGISTRY }}
          username: ${{ secrets.REGISTRY_USERNAME }}
          password: ${{ secrets.REGISTRY_PASSWORD }}

      - name: Build and push
        uses: docker/build-push-action@v6
        with:
          context: .
          push: true
          tags: |
            ${{ env.IMAGE }}:latest
            ${{ env.IMAGE }}:${{ github.sha }}
          build-args: |
            APP_VERSION=${{ github.sha }}

  deploy:
    name: Deploy via SSH
    needs: build
    runs-on: ubuntu-latest
    steps:
      - name: Pull and restart on server
        uses: appleboy/ssh-action@v1
        with:
          host: ${{ secrets.SSH_HOST }}
          username: ${{ secrets.SSH_USER }}
          key: ${{ secrets.SSH_KEY }}
          port: ${{ secrets.SSH_PORT || 22 }}
          script: |
            set -e
            cd /opt/apps/cicd-demo
            docker compose pull
            docker compose up -d --remove-orphans
            for i in $(seq 1 15); do
              if curl -fsS http://127.0.0.1:8080/version.txt >/dev/null; then
                echo "health check passed"
                exit 0
              fi
              sleep 2
            done
            echo "health check failed, recent logs:"
            docker compose logs --tail=50
            exit 1
```

`ci.yml` 只是在 PR 时 `docker build` 一次，不推送、不部署，用于提前发现问题。

---

## 五、一次性搭建步骤

### 第 1 步：开通腾讯云容器镜像服务（TCR 个人版）

1. 腾讯云控制台搜索"容器镜像服务" → 进入 → 选择**个人版**
2. 点右上角 **初始化密码**，设置登录密码
3. 左侧 **命名空间** → 新建，例如 `crns`
4. 左侧 **镜像仓库** → 新建，命名空间选 `crns`，仓库名 `cicd-demo`，类型选私有

最终地址：`ccr.ccs.tencentyun.com/crns/cicd-demo`

> 用户名是你的腾讯云**账号 ID**（右上角头像 → 账号信息，形如 `100012345678`），密码是初始化时设置的。

### 第 2 步：服务器准备

SSH 登录服务器（本机已配置 `~/.ssh/config` 的可以直接 `ssh cr-server`，实际是 `ubuntu@106.55.199.219`）：

```bash
docker compose version                      # 确认是 v2 插件
docker login ccr.ccs.tencentyun.com         # 账号ID + 初始化密码

sudo mkdir -p /opt/apps/cicd-demo
sudo chown ubuntu:ubuntu /opt/apps/cicd-demo

cd /opt/apps/cicd-demo
echo 'IMAGE=ccr.ccs.tencentyun.com/crns/cicd-demo:latest' > .env
```

把仓库里的 `docker-compose.yml` 传到 `/opt/apps/cicd-demo/`：

```bash
scp -i ~/.ssh/cicd_deploy docker-compose.yml ubuntu@106.55.199.219:/opt/apps/cicd-demo/
```

### 第 3 步：生成部署专用 SSH 密钥

在本地电脑执行（不要用日常登录密钥）：

```bash
ssh-keygen -t ed25519 -C "github-actions-deploy" -f ~/.ssh/cicd_deploy -N ""
```

把公钥装到服务器（用现有的登录密钥上传）：

```bash
ssh -i ~/Desktop/tencent_server_key.pem ubuntu@106.55.199.219 \
  "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys" < ~/.ssh/cicd_deploy.pub
```

验证免密登录：

```bash
ssh -i ~/.ssh/cicd_deploy ubuntu@106.55.199.219
```

### 第 4 步：GitHub 仓库配置

仓库 → **Settings** → **Secrets and variables** → **Actions**

**Variables（明文）**

| 名称 | 值 |
|---|---|
| `REGISTRY` | `ccr.ccs.tencentyun.com` |
| `IMAGE_NAME` | `crns/cicd-demo` |

**Secrets（加密）**

| 名称 | 值 |
|---|---|
| `SSH_HOST` | `106.55.199.219` |
| `SSH_USER` | `ubuntu` |
| `SSH_KEY` | `~/.ssh/cicd_deploy` 私钥全文 |
| `SSH_PORT` | `22` |
| `REGISTRY_USERNAME` | 腾讯云账号 ID |
| `REGISTRY_PASSWORD` | 镜像仓库初始化密码 |

### 第 5 步：推代码

```bash
cd ~/Projects/cicd-demo
git init
git add .
git commit -m "init: CI/CD demo"
git branch -M main
git remote add origin git@github.com:Learnter/cicd-demo.git
git push -u origin main
```

### 第 6 步：放行端口

腾讯云控制台 → 轻量应用服务器 → 实例 → **防火墙**（CVM 则是安全组）：

- 协议：TCP
- 端口：`8080`
- 来源：`0.0.0.0/0`

### 第 7 步：验证

1. 仓库 **Actions** 页，两个 job 都变绿
2. 浏览器访问 `http://106.55.199.219:8080`
3. 页面显示的版本号应等于最近一次提交的 SHA

看到版本号对上，整条链路就真正通了。

---

## 六、日常使用

```bash
git add .
git commit -m "改点东西"
git push
```

推送后自动构建部署，大约 1~2 分钟。打开 Actions 页可以看进度。

验证新版本：刷新页面，版本号会变成新的提交 SHA。

---

## 七、回滚

每次构建都推送了 `commit SHA` 标签，镜像仓库里能查到历史版本。

在服务器上：

```bash
cd /opt/apps/cicd-demo
# 把 .env 里的 :latest 改成要回滚的提交 SHA
docker compose pull
docker compose up -d
```

**注意**：回滚后 `.env` 仍指向旧标签，下次 push 触发的流水线也会拉这个旧标签。所以确认修复后，要把 `.env` 改回 `:latest`。

---

## 八、实际踩过的坑（重点）

### 坑 1：第一次部署卡在 `pushing layers` 很久

- **现象**：构建几秒完成，但"推送镜像"阶段卡了 15 分钟以上，日志一直停在 `#9 pushing layers`
- **原因**：GitHub 的构建机在海外，往腾讯云仓库上传镜像走跨国线路，第一次要传完整镜像，容易卡住
- **处理**：耐心等待或取消重跑；后续部署只传改动的层，一般 1 分钟内完成
- **终极备选**：如果频繁卡死，可以改成"服务器本地构建"方案（见第十节），彻底绕开跨国传镜像

### 坑 2：`docker login` 失败导致整个流水线失败

- **现象**：第一次运行在 `Log in to registry` 步骤报红
- **原因**：镜像仓库的用户名/密码填错（用户名是腾讯云账号 ID，不是昵称；密码是"初始化密码"，不是登录密码）
- **处理**：到 TCR 控制台核对，重新设置 Secrets

### 坑 3：`sudo echo ... > .env` 报 Permission denied

- **现象**：`-bash: .env: Permission denied`
- **原因**：`sudo` 只提升 `echo` 命令的权限，`>` 重定向仍由当前用户执行
- **正确写法**：
  ```bash
  echo '...' | sudo tee /opt/apps/cicd-demo/.env
  ```
  或者先把目录 `chown` 给自己，再普通写入

### 坑 4：页面从外网打不开

- **现象**：服务器本机 `curl 127.0.0.1:8080` 正常，但浏览器访问公网 IP 打不开
- **原因**：云厂商的防火墙/安全组没放行 8080（服务器内的 ufw 是关着的）
- **处理**：在腾讯云控制台放行 TCP 8080

### 坑 5：服务器登录用户不是 root

- 腾讯云 Ubuntu 镜像默认用户是 `ubuntu`，`/opt` 需要 sudo
- GitHub Secrets 里 `SSH_USER` 必须填 `ubuntu`，否则 SSH 部署会失败
- 这条密钥和"Mac ↔ GitHub"的密钥是两回事，别混用

### 坑 6：国内拉 Docker Hub 基础镜像慢

- 本地构建验证时 `FROM nginx:1.27-alpine` 超时
- GitHub Actions 的构建机在海外，不受影响
- 如果以后在服务器本地构建，需要配置国内镜像加速

---

## 九、常见问题

**Q：为什么镜像要打两个标签？**
`:latest` 是服务器拉取用的；`:提交SHA` 用于追溯和回滚。两者指向同一个镜像。

**Q：`docker compose pull` 每次都拉全量吗？**
不是。Docker 按层比对，只下载变化的层。第一次之后通常很快。

**Q：服务器 2G 内存够吗？**
够。构建在 GitHub 上进行，服务器只负责拉取和运行容器，几乎不吃 CPU。

**Q：如何只看部署日志？**
GitHub → Actions → 点进某次运行 → 点 `Deploy via SSH` job，里面能看到服务器上执行的命令输出。

---

## 十、备选方案：服务器本地构建（方案 A）

如果镜像推送长期被跨国网络卡住，可以改成：

```
你 push 代码 → GitHub Actions SSH 登录服务器：
   cd /opt/apps/cicd-demo/src
   git pull
   docker compose build
   docker compose up -d
```

特点：

- 服务器上保存一份代码clone，GitHub 仍是唯一源头
- 跨国只传代码改动（几 KB），不再传镜像
- 代价：构建占用服务器 CPU；回滚需要切回旧提交重新 build
- 服务器需要能拉取基础镜像（可配腾讯云 Docker 加速器）

本项目的镜像很小，第一次部署成功后传输已正常，暂不需要切换。

---

## 十一、后续可以加的东西

| 方向 | 做法 |
|---|---|
| 域名 + HTTPS | 服务器装 Nginx 反代到 `127.0.0.1:8080`，certbot 申请证书 |
| 数据库 | compose 加 `db` 服务 + 数据卷，部署前备份 |
| 通知 | 部署结果推送到企业微信/钉钉 |
| 分支策略 | `dev` 分支自动部署测试环境，`main` 部署生产 |
| 多项目 | 每个项目一个 `/opt/apps/<项目名>/` 目录，复用同一套 workflow 模板 |

---

## 十二、安全注意事项

- 所有密钥只放 GitHub **Secrets**，不要写进代码
- `.env` 已在 `.gitignore` 中，不要提交
- 部署私钥 `~/.ssh/cicd_deploy` 只用于部署，泄露了随时可以换
- 镜像仓库设为私有，服务器执行 `docker login` 后凭据保存在服务器本地
- 8080 只是演示用；正式项目建议只监听 `127.0.0.1`，用 Nginx 对外提供 80/443

---

*文档基于 2026-12-11 的实际搭建过程整理。*
