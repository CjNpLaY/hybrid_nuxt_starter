#!/bin/bash
set -e

# 用法（推荐通过 npm scripts 调用）：
#   npm run apk:dev                              开发版：WebView 加载开发服务器 http://localhost:3000
#   npm run apk:prod-wrapper -- https://xxx      套壳生产版：WebView 直接加载线上服务器，需传入完整域名
#   npm run apk:prod-bundle                      打包生产版：前端资源打进 apk，API 域名读 .env.prerender
#
# 变体通过环境变量注入 capacitor.config.ts：
#   CAP_SERVER_URL：webview 加载的服务器地址（dev / prod-wrapper）
#   CAP_BUNDLE=1：不设置 server，WebView 加载打包进 apk 的静态资源（prod-bundle）

VARIANT="$1"
SERVER_URL="$2"

case "$VARIANT" in
    dev)
        export CAP_SERVER_URL="http://localhost:3000"
        echo "构建开发版，server.url = $CAP_SERVER_URL"
        ;;
    prod-wrapper)
        if [[ -z "$SERVER_URL" ]]; then
            echo "错误：prod-wrapper 需要传入服务器域名，例如：npm run apk:prod-wrapper -- https://www.example.com" >&2
            exit 1
        fi
        # 未带协议时默认补 https://
        if [[ "$SERVER_URL" != http://* && "$SERVER_URL" != https://* ]]; then
            SERVER_URL="https://$SERVER_URL"
        fi
        export CAP_SERVER_URL="${SERVER_URL%/}"
        echo "构建套壳生产版，server.url = $CAP_SERVER_URL"
        ;;
    prod-bundle)
        # 从 .env.prerender 读取 API 域名并校验（兼容行内注释和引号）
        ENV_LINE=$(grep -E '^NUXT_PUBLIC_API_BASE_URL=' .env.prerender | head -n 1 || true)
        API_BASE_URL="${ENV_LINE#NUXT_PUBLIC_API_BASE_URL=}"
        API_BASE_URL="${API_BASE_URL%%#*}"
        API_BASE_URL="${API_BASE_URL//\"/}"
        API_BASE_URL="${API_BASE_URL//\'/}"
        API_BASE_URL="$(echo "$API_BASE_URL" | xargs)"
        if [[ -z "$API_BASE_URL" ]]; then
            echo "错误：请先在 .env.prerender 中填写 NUXT_PUBLIC_API_BASE_URL（服务器 API 域名）" >&2
            exit 1
        fi
        if [[ "$API_BASE_URL" != http://* && "$API_BASE_URL" != https://* ]]; then
            echo "错误：NUXT_PUBLIC_API_BASE_URL 需要包含协议，例如 https://www.example.com，当前值：$API_BASE_URL" >&2
            exit 1
        fi
        export CAP_BUNDLE=1
        echo "构建打包生产版，API 域名 = $API_BASE_URL"
        ;;
    *)
        echo "用法：npm run apk:dev | npm run apk:prod-wrapper -- <服务器域名> | npm run apk:prod-bundle" >&2
        exit 1
        ;;
esac

# 打包生产版需要先把前端资源生成到 dist（npm run generate 会通过 --dotenv .env.prerender 注入 API 域名）；
# dev / wrapper 版 WebView 直接加载远程页面，无需 generate（设置 server.url 后 cap sync 允许 dist 不存在）
if [[ "$VARIANT" == "prod-bundle" ]]; then
    echo "Running npm run generate..."
    npm run generate
fi

echo "Running npm run capsync..."
npm run capsync

echo "Writing android/build.gradle..."
cat > android/build.gradle << 'EOF'
// Top-level build file where you can add configuration options common to all sub-projects/modules.

buildscript {
    
    repositories {
        maven { url 'https://maven.aliyun.com/repository/google' }
        maven { url 'https://maven.aliyun.com/repository/central' }
        maven { url 'https://maven.aliyun.com/repository/gradle-plugin' }
    }
    dependencies {
        classpath 'com.android.tools.build:gradle:8.13.0'
        classpath 'com.google.gms:google-services:4.4.4'

        // NOTE: Do not place your application dependencies here; they belong
        // in the individual module build.gradle files
    }
}

apply from: "variables.gradle"

allprojects {
    repositories {
        maven { url 'https://maven.aliyun.com/repository/google' }
        maven { url 'https://maven.aliyun.com/repository/central' }
    }
}

task clean(type: Delete) {
    delete rootProject.buildDir
}
EOF

echo "Writing gradle-wrapper.properties..."
cat > android/gradle/wrapper/gradle-wrapper.properties << 'EOF'
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://mirrors.cloud.tencent.com/gradle/gradle-8.14.3-all.zip
networkTimeout=10000
validateDistributionUrl=true
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
EOF

echo "Running cd android/ && ./gradlew assembleDebug --no-daemon..."
cd android/ && ./gradlew assembleDebug --no-daemon

# 按变体重命名产物，避免不同版本混淆
APK_DIR="app/build/outputs/apk/debug"
APK_NAME="app-$VARIANT.apk"
cp "$APK_DIR/app-debug.apk" "$APK_DIR/$APK_NAME"

# 容器经 docker-compose 挂载了宿主机 /mnt/c（Windows C 盘），直接 cp 即可到达 Windows 桌面。
# 注意不能用 `docker cp $HOSTNAME:...`：docker cp 的目的端路径由 CLI 进程所在的文件系统解析，
# CLI 在容器内执行时 /mnt/c 不在容器文件系统里（挂载前），会报目录不存在。
if [[ -n "$WSL_PROJECT_PATH" && -n "$WINDOWS_USERNAME" && -d "/mnt/c/Users/$WINDOWS_USERNAME/Desktop" ]]; then
    cp "$APK_DIR/$APK_NAME" "/mnt/c/Users/$WINDOWS_USERNAME/Desktop/"
    echo "$APK_NAME 已生成，位置在 windows 桌面上"
else
    echo "$APK_NAME 已生成，位置在 android/$APK_DIR"
fi

echo "Build completed!"
