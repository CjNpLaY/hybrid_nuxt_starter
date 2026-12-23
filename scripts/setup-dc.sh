#!/bin/bash

# 初始化脚本：用于在 trae 编辑中实现容器内开发
# 功能：写入 .env 环境变量、生成 ssh 密钥对、创建 Dockerfile、修改 docker-compose 文件、启动容器、清理文件
#
# 为什么要先在 WSL2 环境运行本脚本（为什么必须先运行才能用 trae 开发本项目）：
#
# 1. 本项目的开发环境运行在 Docker 容器内（见 docker-compose.yml 的 node 服务），
#    Trae 采用 SSH 远程开发模式连接 localhost:22222 进入容器开发。
#    但原始 docker-compose.yml 中 node 服务用的是官方 node:24.14.1 镜像，
#    它既没有 SSH 服务（Trae 连不上），也没有 JDK 21 / Android SDK（项目编译依赖缺失）。
#
# 2. 本脚本构建自定义镜像 node-with-ssh（内含 SSH 服务 + JDK 21 + Android SDK），
#    临时把 docker-compose.yml 的 image 替换为该镜像并启动容器，
#    为 Trae 的 SSH 连接准备好入口。所以不先运行本脚本，Trae 就无法远程连入开发环境。
#
# 3. SSH 免密认证依赖密钥对：本脚本生成的公钥被 COPY 进镜像的 authorized_keys，
#    私钥则拷贝到 Windows 用户目录 <用户目录>/.ssh/dev_container_key，
#    供 Windows 侧的 Trae 客户端连接 localhost:22222 时认证使用。
#    拷贝私钥到 /mnt/c、以及用 powershell.exe 读取 Windows 用户名，都必须在 WSL2 内才能完成，
#    这也是脚本强制要求 WSL2 环境的原因。
#
# 4. 容器内还需要一次性配置（脚本会在启动容器后写入，不运行就会缺失）：
#    a) /usr/local/bin/trae wrapper：Nuxt DevTools 点击文件跳转时 launch-editor 会
#       spawn `trae` 命令，而 Trae CN 的 CLI 实际叫 `trae-cn`，wrapper 做转发，
#       否则容器内点击 DevTools 的文件链接会报 ENOENT、无法跳回编辑器；
#    b) /etc/profile.d/project-env.sh：sshd 会重建干净环境，compose 注入的
#       WINDOWS_USERNAME / WSL_PROJECT_PATH 需固化到 SSH 登录会话，供项目内使用。
#
# 综上：不先在 WSL2 下运行本脚本 = 没有带 SSH 的容器 + 没有配对的密钥 + 没有 trae 跳转支持，
# Trae 无法进入容器化开发环境开发本项目。
set -e

# 切换到项目根目录（package.json 所在目录），使后续相对路径与调用方式无关
cd "$(cd "$(dirname "$0")" && pwd)/.."

# 颜色定义
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
RED="\033[0;31m"
CYAN="\033[0;36m"
BOLD="\033[1m"
NC="\033[0m" # No Color

# 输出策略：进行中的步骤用单行进度提示（\r 同行刷新，不累积），警告/错误立即显示；
# 各步骤结果按用途分两组：ACTIONS 是连接所需的行动信息（--verbose 汇总高亮置顶），
# RESULTS 是端口、镜像等参考信息；构建/启动容器的输出默认隐藏
RESULTS=()
ACTIONS=()

progress() { printf '\r\033[K%b' "${GREEN}==> $1 ...${NC}"; }
result()   { RESULTS+=("$1"); }
action()   { ACTIONS+=("$1"); }
warn()     { printf '\r\033[K'; echo -e "${YELLOW}警告：$1${NC}"; }
err()      { printf '\r\033[K'; echo -e "${RED}错误：$1${NC}"; }

# 标记 docker-compose.yml 是否已被 sed 修改，供 trap 判断是否需要恢复
COMPOSE_MODIFIED=false
# 临时 Dockerfile 文件名（提前声明，供 trap 在脚本任意阶段都能正确清理）
DEV_DOCKERFILE="Dockerfile.dev-container"

# 异常退出时自动恢复 docker-compose.yml 并清理临时文件
cleanup() {
    local exit_code=$?
    # 仅在异常退出（非 0）且已修改过 docker-compose.yml 时恢复
    if [[ $exit_code -ne 0 && "$COMPOSE_MODIFIED" = true && -f docker-compose.yml.bak ]]; then
        warn "检测到脚本异常退出，正在恢复 docker-compose.yml ..."
        mv docker-compose.yml.bak docker-compose.yml
    fi
    # 清理临时密钥和 Dockerfile
    rm -f ./temp_ssh_key ./temp_ssh_key.pub ./"$DEV_DOCKERFILE" 2>/dev/null
}

trap cleanup EXIT

# 检查是否在 WSL2 环境中运行
if [[ ! -f "/etc/wsl.conf" ]] && ! grep -qi microsoft /proc/version 2>/dev/null; then
    err "此脚本只能在 WSL2 环境中运行"
    warn "请在 Windows Subsystem for Linux 2 (WSL2) 环境中执行此脚本"
    exit 1
fi

progress "准备环境变量 (.env)"

# 获取 Windows 用户名：优先使用环境变量，若不存在则通过 powershell.exe 读取
# 放在所有步骤之前，因为 .env 写入、私钥拷贝都依赖它
# 用单引号包裹命令，防止 bash 把 $env:USERNAME 当作自己的变量展开
# 强制 UTF-8 输出，否则中文用户名会以系统代码页（GBK）编码返回，拼出的路径无效
if [[ -z "$WINDOWS_USERNAME" ]]; then
    WINDOWS_USERNAME=$(powershell.exe -NoProfile -NonInteractive -Command '[Console]::OutputEncoding=[Text.Encoding]::UTF8; $env:USERNAME' 2>/dev/null | tr -d '\r\n')
fi

if [[ -z "$WINDOWS_USERNAME" ]]; then
    err "无法获取 Windows 用户名"
    warn "请确保 WSL2 与 Windows 的互操作功能正常"
    exit 1
fi
result "Windows 用户名: $WINDOWS_USERNAME"

# 获取 Windows 用户目录：账户名与用户目录名可能不一致（如目录名带 .000、.计算机名 后缀），
# 所以不拼接 /mnt/c/Users/$WINDOWS_USERNAME，而是读取 Windows 的 USERPROFILE 再转成 WSL 路径
# （C:\Users\xxx -> /mnt/c/Users/xxx，由 wslpath 完成）
if [[ -z "$WINDOWS_HOME" ]]; then
    userprofile=$(powershell.exe -NoProfile -NonInteractive -Command '[Console]::OutputEncoding=[Text.Encoding]::UTF8; $env:USERPROFILE' 2>/dev/null | tr -d '\r\n')
    [[ -n "$userprofile" ]] && WINDOWS_HOME="$(wslpath -u "$userprofile")"
fi

if [[ -z "$WINDOWS_HOME" || ! -d "$WINDOWS_HOME" ]]; then
    err "无法获取 Windows 用户目录"
    warn "请确保 WSL2 与 Windows 的互操作功能正常"
    exit 1
fi
result "Windows 用户目录: $WINDOWS_HOME"

# 把项目环境变量写入项目根目录的 .env（已被 git 忽略，属于本机配置）
# docker compose 会自动读取 .env 做插值，所以两条开发路径共用这一份变量：
#   trae         —— 本脚本随后直接执行 docker compose
#   devcontainer —— devcontainer.json 的 initializeCommand 以 --env-only 调用本脚本，
#                  之后由 IDE 执行 docker compose
# WSL_PROJECT_PATH 固化项目在 WSL 中的路径，供容器内使用，
# DOCKER_IMAGE_PROXY 用于拉取镜像（未设置时不写入，避免留下空值）
# 写入方式为先删旧值再追加（避免 sed 替换串中的转义问题），重复执行安全
# 容器以 root 身份写入挂载目录，项目内文件（含 .env）可能属于 root，当前用户无法写入
if [[ -e .env && ! -w .env ]]; then
    err "项目根目录的 .env 不可写（属主不是当前用户 $USER）"
    warn "通常是因为该文件由容器以 root 身份生成，请先执行：sudo chown $USER: .env"
    exit 1
fi
touch .env
upsert_env() {
    local key=$1 value=$2
    sed -i "/^${key}=/d" .env
    # 文件末尾缺少换行时补一个，避免新变量粘到上一行
    if [[ -n "$(tail -c1 .env)" ]]; then
        echo >> .env
    fi
    echo "${key}=${value}" >> .env
}
upsert_env WINDOWS_USERNAME "$WINDOWS_USERNAME"
upsert_env WSL_PROJECT_PATH "$PWD"
if [[ -n "$DOCKER_IMAGE_PROXY" ]]; then
    upsert_env DOCKER_IMAGE_PROXY "${DOCKER_IMAGE_PROXY%/}"
fi

# 确定 compose 项目名（容器组名）：默认取当前目录名（转小写、去掉非法字符）。
# 若同名容器组已存在且其容器未挂载当前目录（即属于其他目录的同名项目），追加 -2/-3… 序号。
# 不处理的话，两份同名目录的项目会共用同一容器组与命名卷（node_modules、mongo 数据互相覆盖）。
sanitize_name() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]//g'
}
compose_name_taken() {
    local name=$1 id
    local ids
    ids=$(docker ps -aq --filter "label=com.docker.compose.project=${name}" 2>/dev/null | tr '\n' ' ') || true
    [[ -z "$ids" ]] && return 1
    for id in $ids; do
        # 挂载了当前目录 → 是本项目自己的容器，不算冲突（支持脚本重复执行）
        if docker inspect --format '{{range .Mounts}}{{.Source}} {{end}}' "$id" 2>/dev/null | grep -qF "$PWD"; then
            return 1
        fi
    done
    return 0
}
BASE_NAME="$(sanitize_name "$(basename "$PWD")")"
[[ -z "$BASE_NAME" ]] && BASE_NAME="project"
COMPOSE_NAME="$BASE_NAME"
_name_seq=1
while compose_name_taken "$COMPOSE_NAME"; do
    _name_seq=$((_name_seq + 1))
    COMPOSE_NAME="${BASE_NAME}-${_name_seq}"
done
upsert_env COMPOSE_PROJECT_NAME "$COMPOSE_NAME"
# 同时 export：shell 环境变量优先级高于 .env，保证脚本自身的 docker compose 命令稳定使用同一项目名
export COMPOSE_PROJECT_NAME="$COMPOSE_NAME"
result "Compose 项目名: $COMPOSE_NAME"

# 宿主机端口策略：每个服务一个固定小窗口（PORT_WINDOWS，格式 变量:起点:终点），
# 首次从窗口起点分配写入 .env，重跑沿用旧值。两类占用者分开应对：
#   容器（含已停止）：分配时主动避让。已停止的容器组会直接从 Docker Desktop 启动、
#     夺回声明过的端口，全程不经过本脚本，所以它们声明的端口必须提前视为冲突
#   非容器进程（Windows 侧程序等）：无法可靠预知（WSL2 下 ss 有跨 netns 盲区），
#     由步骤 6 的绑定动作检测，冲突时从报错解析端口、窗口内 +1 重试
# docker-compose.yml 中 5 个宿主机端口都写成 ${VAR:-默认}，写进 .env 即可覆盖，无需改 compose 文件。
# 宿主机端口一律取 15000-49151：Windows 动态端口范围若被改成从 1024 起（默认 49152 起），
# Hyper-V 每次开机会在其中随机保留成块端口（Docker 绑定时报 ports are not available，并非被程序占用）；
# 留在该区间之外可同时兼容两种动态端口范围设置。容器内端口不受影响，无需改动。
PORT_WINDOWS=(
    "DEV_APP_PORT:23000:23009"
    "DEV_CONTAINER_SSH_PORT:22222:22231"
    "DEV_MONGO_PORT:27017:27026"
    "DEV_NGINX_HTTP_PORT:18080:18089"
    "DEV_NGINX_HTTPS_PORT:18443:18452"
)

# 收集其他项目容器（含已停止）声明的宿主机端口；本项目自己的容器除外（重跑时会重建）
collect_declared_ports() {
    local ids own_id
    ids=$(docker ps -aq 2>/dev/null) || return 0
    [[ -z "$ids" ]] && return 0
    for own_id in $(docker ps -aq --filter "label=com.docker.compose.project=${COMPOSE_NAME}" 2>/dev/null); do
        ids=$(grep -vx "$own_id" <<< "$ids") || true
    done
    [[ -z "$ids" ]] && return 0
    # 一次 inspect 批量取所有容器的端口绑定，输出统一为空格分隔
    docker inspect --format '{{range $k, $v := .HostConfig.PortBindings}}{{range $v}}{{.HostPort}} {{end}}{{end}}' $ids 2>/dev/null | tr '\n' ' ' || true
}
# 前后补空格，port_declared 按 " 端口 " 整词匹配（避免 300 误中 3000）
DECLARED_PORTS=" $(collect_declared_ports) "
port_declared() { [[ "$DECLARED_PORTS" == *" $1 "* ]]; }

# .env 已有值则优先沿用；若无值或值被其他容器组声明，在窗口内递增避让
ensure_env_port() {
    local key=$1 start=$2 end=$3 current had
    had=$(sed -n "s/^${key}=//p" .env | tail -1)
    current=${had:-$start}
    while port_declared "$current"; do
        current=$((current + 1))
    done
    if (( current > end )); then
        err "端口 ${key} 窗口（${start}-${end}）已被其他容器组占满"
        warn "请移除不再使用的容器组，或调大脚本中 ${key} 的窗口后重试"
        exit 1
    fi
    if [[ -z "$had" ]]; then
        upsert_env "$key" "$current"
        result "端口 ${key}=${current}（窗口分配）"
    elif [[ "$had" == "$current" ]]; then
        result "端口 ${key}=${current}（沿用 .env）"
    else
        warn "端口 ${key}=${had} 已被其他容器组声明，改用 ${current}"
        upsert_env "$key" "$current"
        result "端口 ${key}=${current}（避让容器组）"
    fi
}

for _pw in "${PORT_WINDOWS[@]}"; do
    IFS=: read -r _key _start _end <<< "$_pw"
    ensure_env_port "$_key" "$_start" "$_end"
done

# 解析命令行参数
# --env-only   仅写入 .env 后退出，供 devcontainer 的 initializeCommand 调用
# --no-cache   构建镜像时加 --no-cache，强制重跑所有层（含 JDK、Android SDK 下载），
#              用于测试各下载代理地址当前是否可用
# --verbose    成功时输出完整汇总（连接信息/环境配置/耗时）；默认只输出一行 UI 连接引导
ENV_ONLY=false
BUILD_NO_CACHE=""
VERBOSE=false
for arg in "$@"; do
    case "$arg" in
        --env-only)
            ENV_ONLY=true
            ;;
        --no-cache)
            BUILD_NO_CACHE="--no-cache"
            ;;
        --verbose)
            VERBOSE=true
            ;;
        *)
            err "未知参数 $arg"
            warn "用法：$0 [--env-only] [--no-cache] [--verbose]"
            exit 1
            ;;
    esac
done

if [[ "$ENV_ONLY" == true ]]; then
    printf '\r\033[K'
    echo -e "${GREEN}环境变量已写入 .env，当前生效值：${NC}"
    grep -E '^(WINDOWS_USERNAME|WSL_PROJECT_PATH|DOCKER_IMAGE_PROXY|COMPOSE_PROJECT_NAME|DEV_APP_PORT|DEV_CONTAINER_SSH_PORT|DEV_MONGO_PORT|DEV_NGINX_HTTP_PORT|DEV_NGINX_HTTPS_PORT)=' .env
    exit 0
fi

# 固定镜像名
IMAGE_NAME="node-with-ssh"

# 1. 生成 ssh 密钥对
progress "[1/9] 生成 SSH 密钥对"
# 删除现有的临时密钥文件（如果存在）
rm -f ./temp_ssh_key ./temp_ssh_key.pub
# 生成临时密钥对（-q 静默，避免输出干扰进度行）
ssh-keygen -q -t ed25519 -f ./temp_ssh_key -N "" -C "dev-container"

# 2. 确定用户目录并拷贝私钥到 .ssh 目录
progress "[2/9] 部署私钥到 Windows 用户目录"

# export 给后续 docker compose 插值用（docker-compose.yml 的容器环境变量
# 依赖 ${WINDOWS_USERNAME}；不 export 的话子进程 compose 看不到该变量）
# WSL_PROJECT_PATH 同理，使本脚本自身的 compose 调用不依赖 .env 中的值
export WINDOWS_USERNAME
export WSL_PROJECT_PATH="$PWD"

# Windows 用户目录（在脚本开头取得）
SSH_DIR="$WINDOWS_HOME/.ssh"
# 创建 .ssh 目录（如果不存在）
if [ ! -d "$SSH_DIR" ]; then
    mkdir -p "$SSH_DIR"
fi

# 拷贝私钥到 windows 用户目录
# KEY_FILE 是连接命令用的真实路径，KEY_PATH 是汇总展示用（兜底场景附带中文说明）
KEY_PATH="$SSH_DIR/dev_container_key"
KEY_FILE="$SSH_DIR/dev_container_key"
if [[ -f "$SSH_DIR/dev_container_key" ]]; then
    # 为保持与镜像内公钥配对，复用旧私钥，不再覆盖；
    # 用旧私钥覆盖临时密钥，保证后续 Dockerfile COPY 的公钥也是旧的
    cp "$SSH_DIR/dev_container_key" ./temp_ssh_key
    # cp 目标权限受 umask 影响（通常 0644，/mnt/c 上甚至 0777），
    # OpenSSH 拒绝读取他人可读的私钥，必须先收紧权限再派生公钥
    chmod 600 ./temp_ssh_key
    ssh-keygen -y -f ./temp_ssh_key > ./temp_ssh_key.pub
    action "私钥: $KEY_PATH（复用已有）"
elif cp ./temp_ssh_key "$SSH_DIR/dev_container_key"; then
    action "私钥: $KEY_PATH"
else
    KEY_PATH="./dev_container_key（当前目录，请自行下载到 Windows 使用）"
    KEY_FILE="./dev_container_key"
    warn "无法拷贝私钥到 $SSH_DIR/dev_container_key（文件系统只读？）"
    cp ./temp_ssh_key ./dev_container_key
    chmod 600 ./dev_container_key
    action "私钥: $KEY_PATH"
fi

# 确定 ssh config 的 Host 别名：Trae 远程开发列表可直接选择该入口，免记端口与私钥路径。
# 仅在私钥位于标准路径时启用（兜底到 ./dev_container_key 时跳过，
# 因为 config 里引用的 ~/.ssh/dev_container_key 并不存在）。
# 实际写入推迟到步骤 6 容器启动成功之后：端口冲突重试会在窗口内递增端口，
# 提前写入会把尚未确定的旧端口固化进 config
SSH_HOST_ALIAS=""
if [[ "$KEY_PATH" == "$SSH_DIR/dev_container_key" ]]; then
    SSH_HOST_ALIAS="dev_${COMPOSE_NAME}"
fi

# 3. 创建 Dockerfile
progress "[3/9] 生成 Dockerfile"
# 从环境变量读取 DOCKER_IMAGE_PROXY（仅代理 host，版本 24.14.1 受版本控制写死）
# 用户须在执行脚本前自行设置：export DOCKER_IMAGE_PROXY=proxy.vvvv.ee
# docker-compose 同样会读取该环境变量，保证脚本与 compose 用同一镜像
# 容错：去掉可能误写的末尾斜杠，由拼接处统一加 /
DOCKER_IMAGE_PROXY="${DOCKER_IMAGE_PROXY:-}"
DOCKER_IMAGE_PROXY="${DOCKER_IMAGE_PROXY%/}"
if [[ -z "$DOCKER_IMAGE_PROXY" ]]; then
    warn "未设置 DOCKER_IMAGE_PROXY，将直连 Docker Hub（国内可能拉取失败）"
fi
NODE_IMAGE="${DOCKER_IMAGE_PROXY:+${DOCKER_IMAGE_PROXY}/}node:24.14.1"
result "基础镜像: $NODE_IMAGE"

echo "FROM $NODE_IMAGE" > "$DEV_DOCKERFILE"
cat >> "$DEV_DOCKERFILE" << 'EOF'

# https://developer.android.google.cn/studio#command-line-tools-only
ARG ANDROID_SDK_VERSION=14742923
# See https://developer.android.com/tools/releases/build-tools
ARG ANDROID_BUILD_TOOLS_VERSION=36.0.0
# See https://developer.android.com/studio/releases/platforms
ARG ANDROID_PLATFORMS_VERSION=36

# 配置 npm 镜像
RUN npm config set registry https://registry.npmmirror.com

# 安装 SSH 服务（apt 层，体量小且不常变，放前面便于后续大下载层命中缓存）
# apt 源换为阿里云镜像（node 基础镜像默认的 deb.debian.org 在国内访问缓慢）
# 兼容 Debian 两种源文件格式：bookworm 的 /etc/apt/sources.list，trixie 的 /etc/apt/sources.list.d/debian.sources
RUN sed -i 's|deb.debian.org|mirrors.aliyun.com|g; s|security.debian.org|mirrors.aliyun.com|g' /etc/apt/sources.list.d/debian.sources 2>/dev/null || true \
    && sed -i 's|deb.debian.org|mirrors.aliyun.com|g; s|security.debian.org|mirrors.aliyun.com|g' /etc/apt/sources.list 2>/dev/null || true \
    && apt-get update && apt-get install -y openssh-server

# 创建 SSH 特权分离目录
RUN mkdir -p /run/sshd

# 配置 SSH 服务器
RUN echo "PermitRootLogin yes" >> /etc/ssh/sshd_config && \
    echo "PubkeyAuthentication yes" >> /etc/ssh/sshd_config && \
    echo "PasswordAuthentication no" >> /etc/ssh/sshd_config

# 安装 Docker CLI（静态二进制，仅客户端不含 daemon）
# 容器内经 /var/run/docker.sock 调用宿主机 Docker（见 docker-compose.yml node.volumes），
# 但 node 基础镜像不含 docker 客户端，不装则容器内 `docker` 命令不存在。
# CLI 会与宿主机引擎自动协商 API 版本，与服务端小版本差异不影响使用。
# 镜像源用阿里云（官方 download.docker.com 在部分网络下握手失败）
ARG DOCKER_CLI_VERSION=29.7.2
RUN curl -fsSL --retry 3 https://mirrors.aliyun.com/docker-ce/linux/static/stable/x86_64/docker-${DOCKER_CLI_VERSION}.tgz -o docker-cli.tgz \
    && tar -xzf docker-cli.tgz docker/docker --strip-components=1 \
    && mv docker /usr/local/bin/docker \
    && rm docker-cli.tgz

# 搭建 Android 环境
# 安装 jdk
ENV JAVA_HOME=/opt/java-21
RUN curl -L https://mirrors.aliyun.com/eclipse/temurin-compliance/temurin/21/jdk-21.0.12+8/OpenJDK21U-jdk_x64_linux_hotspot_21.0.12_8.tar.gz -o openjdk-21.tar.gz \
    && mkdir -p /opt/java-21 \
    && tar -xzf openjdk-21.tar.gz -C /opt/java-21 --strip-components=1
ENV PATH=$JAVA_HOME/bin:$PATH

# 安装 Android 命令行工具集
ENV ANDROID_HOME=/opt/android-sdk
RUN curl -sL https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_SDK_VERSION}_latest.zip -o commandlinetools-linux-${ANDROID_SDK_VERSION}_latest.zip \
    && unzip commandlinetools-linux-${ANDROID_SDK_VERSION}_latest.zip \
    && mkdir $ANDROID_HOME && mv cmdline-tools $ANDROID_HOME \
    && yes | $ANDROID_HOME/cmdline-tools/bin/sdkmanager --sdk_root=$ANDROID_HOME --licenses \
    && $ANDROID_HOME/cmdline-tools/bin/sdkmanager --sdk_root=$ANDROID_HOME "build-tools;${ANDROID_BUILD_TOOLS_VERSION}" "platforms;android-${ANDROID_PLATFORMS_VERSION}"
ENV PATH=$PATH:${ANDROID_HOME}/cmdline-tools

# Docker ENV 不会透传给 SSH 登录会话（sshd 出于安全会清空并重建子会话环境，
# 登录 shell 还会 source /etc/profile 重置 PATH），需把导出写入：
#   /etc/profile.d/dev-env.sh —— 登录 shell 经 /etc/profile 加载
#   /root/.bashrc             —— 非登录交互 shell（如编辑器内置终端）加载
# 否则 SSH 进来后 gradlew 会报 "JAVA_HOME is not set and no 'java' command could be found"
RUN printf '%s\n' \
        'export JAVA_HOME=/opt/java-21' \
        'export ANDROID_HOME=/opt/android-sdk' \
        'export PATH=$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/bin:$PATH' \
        > /etc/profile.d/dev-env.sh \
    && cat /etc/profile.d/dev-env.sh >> /root/.bashrc

# 暴露 SSH 端口
EXPOSE 22

# 创建 .ssh 目录
RUN mkdir -p /root/.ssh

# 复制公钥到 authorized_keys（最易变层，放最后，变更只影响自身和后续 chmod）
COPY temp_ssh_key.pub /root/.ssh/authorized_keys

# 设置权限
RUN chmod 700 /root/.ssh && chmod 600 /root/.ssh/authorized_keys

# 启动 SSH 服务
CMD ["/usr/sbin/sshd", "-D"]
EOF

# 4. 备份并修改 docker-compose.yml
progress "[4/9] 切换 docker-compose.yml 到自定义镜像"
# 备份原始文件（仅在无残留备份时创建，避免覆盖上次失败残留的「真正原始」备份）
if [[ -f docker-compose.yml.bak ]]; then
    err "检测到残留备份 docker-compose.yml.bak（上次脚本未正常完成）"
    warn "请人工确认后处理：恢复执行 mv docker-compose.yml.bak docker-compose.yml；确认当前文件为原始内容则 rm docker-compose.yml.bak 后重试"
    diff docker-compose.yml docker-compose.yml.bak || true
    exit 1
fi
cp docker-compose.yml docker-compose.yml.bak

# 修改 docker-compose.yml，使用新的 Dockerfile
sed -i 's|image:.*node.*|build: .|' docker-compose.yml
# 标记已修改，异常退出时由 trap 自动恢复
COMPOSE_MODIFIED=true

# 5. 构建镜像
progress "[5/9] 构建镜像 $IMAGE_NAME（首次需下载 JDK/Android SDK，请耐心等待）"
# 始终重新构建，确保公钥等变更能正确同步进镜像
# Docker 层缓存机制会跳过未变更的大下载层（JDK、Android SDK），重建成本低
if [[ -n "$BUILD_NO_CACHE" ]]; then
    warn "已指定 --no-cache：JDK、Android SDK 等下载层将真实走网络，可验证代理可用性"
fi
# 构建输出默认隐藏，失败时展示末尾日志并保留完整日志文件
BUILD_LOG=$(mktemp)
if ! docker build $BUILD_NO_CACHE -f "$DEV_DOCKERFILE" -t "$IMAGE_NAME" . > "$BUILD_LOG" 2>&1; then
    err "镜像构建失败，最近日志如下（完整日志: $BUILD_LOG）"
    tail -n 20 "$BUILD_LOG"
    exit 1
fi
rm -f "$BUILD_LOG"
result "开发镜像: $IMAGE_NAME 构建完成"

# 修改 docker-compose.yml 使用构建的镜像
sed -i 's|build: .|image: '"$IMAGE_NAME"'|' docker-compose.yml

# 6. 启动容器
progress "[6/9] 启动容器"
# up -d 会在镜像重建（image ID 变化）或配置变更时自动重建容器，
# 确保新公钥等镜像变更生效（否则旧容器里的 authorized_keys 对不上，无法 SSH）
#
# 绑定即检测：up 失败且报错为端口冲突时，从报错解析冲突端口，在对应服务的
# 窗口内 +1 写入 .env 后重试（镜像已构建，重试秒级；每次 +1 且窗口有界，循环必终止）。
# 非端口类报错（或报错中的端口不属于本项目的映射）原样输出并退出。输出默认隐藏。
UP_LOG=$(mktemp)
while true; do
    if docker compose up -d > "$UP_LOG" 2>&1; then
        rm -f "$UP_LOG"
        break
    fi
    # 报错措辞随引擎/平台不同：
    #   Linux 引擎:     Bind for 0.0.0.0:3000 failed: port is already allocated
    #   Docker Desktop: Ports are not available: exposing port TCP 0.0.0.0:3000 -> ...
    conflict_port=$(grep -oE 'Bind for [^ ]+:[0-9]+|exposing port TCP [0-9.]+:[0-9]+' "$UP_LOG" | grep -oE '[0-9]+$' | head -1)
    bumped=false
    for _pw in "${PORT_WINDOWS[@]}"; do
        IFS=: read -r _key _ _end <<< "$_pw"
        _cur=$(sed -n "s/^${_key}=//p" .env | tail -1)
        [[ "$_cur" == "$conflict_port" ]] || continue
        if (( _cur >= _end )); then
            err "端口 ${conflict_port} 被占用，且 ${_key} 已到窗口上界 ${_end}"
            warn "请释放占用该端口的程序，或调大脚本中 ${_key} 的窗口后重试"
            rm -f "$UP_LOG"
            exit 1
        fi
        warn "端口 ${conflict_port} 被占用，${_key} 改用 $((_cur + 1)) 重试"
        upsert_env "$_key" "$((_cur + 1))"
        bumped=true
        break
    done
    if [[ "$bumped" != true ]]; then
        err "容器启动失败，输出如下："
        cat "$UP_LOG"
        rm -f "$UP_LOG"
        exit 1
    fi
done

# 端口已最终确定（冲突重试可能递增过），写入/更新 Windows 侧 ssh config。
# 先删旧块再追加，标记行界定范围，重复执行幂等（端口变更也会被更新）
if [[ -n "$SSH_HOST_ALIAS" ]]; then
    SSH_PORT_CFG=$(sed -n 's/^DEV_CONTAINER_SSH_PORT=//p' .env | tail -1)
    touch "$SSH_DIR/config"
    sed -i "/^# >>> ${SSH_HOST_ALIAS} >>>$/,/^# <<< ${SSH_HOST_ALIAS} <<<$/d" "$SSH_DIR/config"
    # 文件末尾缺少换行时补一个，避免新块粘到上一行
    if [[ -s "$SSH_DIR/config" && -n "$(tail -c1 "$SSH_DIR/config")" ]]; then
        echo >> "$SSH_DIR/config"
    fi
    cat >> "$SSH_DIR/config" <<EOF
# >>> ${SSH_HOST_ALIAS} >>>
Host ${SSH_HOST_ALIAS}
    HostName localhost
    Port ${SSH_PORT_CFG:-22222}
    User root
    IdentityFile ~/.ssh/dev_container_key
# <<< ${SSH_HOST_ALIAS} <<<
EOF
    action "SSH config: 已写入 Windows ~/.ssh/config（Host ${SSH_HOST_ALIAS}）"
fi

# 7. 配置 Nuxt DevTools 跳转支持（在容器内创建 trae wrapper）
progress "[7/9] 配置 Nuxt DevTools 跳转支持（trae wrapper）"
# 背景：Nuxt DevTools 的 launch-editor 在容器内运行时，会通过 `ps x` 检测到
# Trae CN 远程开发进程 `trae-helper`，并依据 node_modules/launch-editor/editor-info/linux.js
# 中的映射 `trae: 'trae'` 决定 spawn `trae` 命令。但 Trae CN 实际的 CLI 二进制叫 `trae-cn`，
# 导致 spawn `trae` 时报 ENOENT。
#
# Trae CN 的终端集成已经把 bin/remote-cli 加进 PATH 并设好了 VSCODE_IPC_HOOK_CLI
# （与 VSCode 行为一致），所以这里只需要在 PATH 里补一个叫 `trae` 的 wrapper 转发到 `trae-cn`。
# 注意：init 脚本运行时用户还没用 Trae CN 连进来，/root/.trae-cn-server/ 尚未安装，
# 所以不能用 symlink（symlink 需要目标存在），必须用延迟执行的 sh wrapper。
# wrapper 放在容器内 /usr/local/bin/trae（容器是临时环境，每次 init 都重新写入），不动宿主机和项目内文件。
docker compose exec -T node sh -c 'cat > /usr/local/bin/trae && chmod +x /usr/local/bin/trae' << 'WRAPPER_EOF'
#!/usr/bin/env sh
# 让 launch-editor spawn 的 `trae` 转发到 Trae CN 的 `trae-cn` CLI。
# 通过 glob 查找最新 stable 安装目录来定位 trae-cn（保证 Trae CN 升级后仍可用）。
TRAE_CLI=$(ls -t /root/.trae-cn-server/bin/stable-*-debian10/bin/remote-cli/trae-cn 2>/dev/null | head -1)
[ -n "$TRAE_CLI" ] && [ -x "$TRAE_CLI" ] || { echo "trae: trae-cn not found" >&2; exit 127; }
exec "$TRAE_CLI" "$@"
WRAPPER_EOF

# 8. 固化 compose 注入的环境变量到 SSH 登录会话
# 背景：sshd 出于安全会为每个登录会话重建干净环境，容器主进程环境里的
# WINDOWS_USERNAME / WSL_PROJECT_PATH 不会透传给 SSH shell（与 Dockerfile 中
# JAVA_HOME 的处理同源，见 dev-env.sh 注释）。docker compose exec 能读到容器
# 配置中已注入的值，故在容器内自引用写入 /etc/profile.d，由登录 shell 加载。
# 注意：这里是每次部署的动态配置，与镜像固化的 dev-env.sh 分开成两个文件，
# 用 > 整体覆盖，保证脚本重复执行时幂等。
progress "[8/9] 固化项目环境变量到 SSH 登录会话"
docker compose exec -T node sh -c \
    'printf "%s\n" "export WINDOWS_USERNAME=$WINDOWS_USERNAME" "export WSL_PROJECT_PATH=$WSL_PROJECT_PATH" \
     > /etc/profile.d/project-env.sh'

# 9. 清理文件
progress "[9/9] 清理临时文件"
# 删除临时密钥对
rm -f ./temp_ssh_key ./temp_ssh_key.pub
# 删除临时 Dockerfile
rm -f ./"$DEV_DOCKERFILE"
# 恢复 docker-compose.yml 备份
if [ -f docker-compose.yml.bak ]; then
    mv docker-compose.yml.bak docker-compose.yml
fi

# 从 .env 读回实际生效的 SSH 端口（冲突重试可能已递增），避免多项目并行时提示错误端口
DEV_CONTAINER_SSH_PORT_VALUE=$(sed -n 's/^DEV_CONTAINER_SSH_PORT=//p' .env | tail -1)

# 最终引导：指向 UI 操作而非指令。ssh config 已让目标出现在编辑器的远程列表里，
# 用户只需在列表中点选；兜底场景（私钥未落到标准路径、未写 config）则给出手动连接要素
if [[ -n "$SSH_HOST_ALIAS" ]]; then
    FINAL_HINT="开发容器已开启，在编辑器的 SSH 远程连接中选择「${SSH_HOST_ALIAS}」即可进入开发"
else
    FINAL_HINT="开发容器已开启，请用编辑器的 SSH 远程连接 root@localhost:${DEV_CONTAINER_SSH_PORT_VALUE:-22222}（私钥 ${KEY_FILE}，需下载到 Windows 后配置）"
fi

# 关闭最后一步进度行，准备输出
printf '\r\033[K'

# --verbose 时输出完整汇总；默认只输出一行 UI 连接引导
if [[ "$VERBOSE" == true ]]; then
    # 视觉分层：行动信息（连接所需）加粗/亮色置顶，参考信息（端口、镜像等）普通样式在后
    echo -e "${GREEN}=== 初始化完成 ===${NC}"
    echo -e "${BOLD}  连接信息${NC}"
    if [[ -n "$SSH_HOST_ALIAS" ]]; then
        echo -e "    ${BOLD}SSH 入口: ${CYAN}${SSH_HOST_ALIAS}${NC}${BOLD}（localhost:${DEV_CONTAINER_SSH_PORT_VALUE:-22222}）${NC}"
    else
        echo -e "    ${BOLD}SSH 入口: ${CYAN}localhost:${DEV_CONTAINER_SSH_PORT_VALUE:-22222}${NC}"
    fi
    for line in "${ACTIONS[@]}"; do
        echo -e "    ${BOLD}$line${NC}"
    done

    echo "  环境配置"
    for line in "${RESULTS[@]}"; do
        echo "    $line"
    done
fi

echo -e "${FINAL_HINT}"