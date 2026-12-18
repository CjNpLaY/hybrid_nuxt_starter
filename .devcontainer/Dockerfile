# 仅代理 host（如 proxy.vvvv.ee），为空时直接使用 Docker Hub 官方镜像
# 由 .devcontainer/docker-compose.yml 的 build.args 传入（compose 从 shell 环境变量或项目根目录 .env 插值）
ARG DOCKER_IMAGE_PROXY=
FROM ${DOCKER_IMAGE_PROXY:+${DOCKER_IMAGE_PROXY}/}node:24.14.1

# https://developer.android.google.cn/studio#command-line-tools-only
ARG ANDROID_SDK_VERSION=14742923
# See https://developer.android.com/tools/releases/build-tools
ARG ANDROID_BUILD_TOOLS_VERSION=36.0.0
# See https://developer.android.com/studio/releases/platforms
ARG ANDROID_PLATFORMS_VERSION=36

# 配置 npm 镜像
RUN npm config set registry https://registry.npmmirror.com

# apt 源换为阿里云镜像（node 基础镜像默认的 deb.debian.org 在国内访问缓慢）
# 兼容 Debian 两种源文件格式：bookworm 的 /etc/apt/sources.list，trixie 的 /etc/apt/sources.list.d/debian.sources
RUN sed -i 's|deb.debian.org|mirrors.aliyun.com|g; s|security.debian.org|mirrors.aliyun.com|g' /etc/apt/sources.list.d/debian.sources 2>/dev/null || true \
    && sed -i 's|deb.debian.org|mirrors.aliyun.com|g; s|security.debian.org|mirrors.aliyun.com|g' /etc/apt/sources.list 2>/dev/null || true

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

# devcontainer 下 VS Code 进程直接继承上面的 ENV，此处的导出并非必需，
# 保留是为了与 scripts/setup-dev-container.sh 内嵌的 Dockerfile 保持一致
RUN printf '%s\n' \
        'export JAVA_HOME=/opt/java-21' \
        'export ANDROID_HOME=/opt/android-sdk' \
        'export PATH=$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/bin:$PATH' \
        > /etc/profile.d/dev-env.sh \
    && cat /etc/profile.d/dev-env.sh >> /root/.bashrc
