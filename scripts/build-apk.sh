#!/bin/bash
set -e

# 用法（推荐通过 npm scripts 调用）：
#   npm run apk:dev                              开发版：WebView 加载开发服务器 http://localhost:<.env 中的 DEV_APP_PORT>
#   npm run apk:prod-wrapper -- https://xxx      套壳生产版：WebView 直接加载线上服务器，需传入完整域名
#   npm run apk:prod-bundle                      打包生产版：前端资源打进 apk，API 域名读 .env.prerender
#
# 变体通过环境变量注入 capacitor.config.ts：
#   CAP_SERVER_URL：webview 加载的服务器地址（dev / prod-wrapper）
#   CAP_BUNDLE=1：不设置 server，WebView 加载打包进 apk 的静态资源（prod-bundle）
#
# 脚本会自动完成全部前置步骤，无需手动执行 generate / addandroid / capsync：
#   - prod-bundle 每次执行 npm run generate；dev / prod-wrapper 仅在 dist/ 缺失时生成一次
#   - android/ 不存在时自动执行 npm run addandroid 创建安卓工程
#   - 随后执行 npm run capsync 同步配置与插件

VARIANT="$1"
SERVER_URL="$2"

case "$VARIANT" in
    dev)
        # 宿主机端口由 setup-dc.sh 按空闲情况分配并写入 .env（可能因避让其他项目而递增），
        # 所以从 .env 读取；没有该值时退回 docker-compose.yml 中的默认端口
        DEV_PORT=$(sed -n 's/^DEV_APP_PORT=//p' .env 2>/dev/null | tail -1)
        export CAP_SERVER_URL="http://localhost:${DEV_PORT:-23000}"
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

# 生成 dist：
# - prod-bundle 必须每次生成（前端资源要打进 apk，npm run generate 会通过 --dotenv .env.prerender 注入 API 域名）
# - dev / wrapper 版 WebView 直接加载远程页面，不使用 dist，已有 dist 时跳过 generate；
#   但 cap add / cap sync 在 dist 不存在时不会创建 android/app/src/main/assets 目录，导致同步失败，
#   所以 dist 缺失时先生成一次
if [[ "$VARIANT" == "prod-bundle" ]]; then
    echo "Running npm run generate..."
    npm run generate
elif [[ ! -d dist ]]; then
    echo "dist/ 不存在，先执行一次 npm run generate（dev / prod-wrapper 版的 WebView 不使用 dist，之后无需再生成）..."
    npm run generate
fi

# 首次构建时 android 工程尚不存在，先创建
if [[ ! -d android ]]; then
    echo "android/ 不存在，Running npm run addandroid..."
    npm run addandroid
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

# 按变体重命名产物并复制到项目根目录，由使用者自行下载到 Windows
APK_DIR="app/build/outputs/apk/debug"
APK_NAME="app-$VARIANT.apk"
cp "$APK_DIR/app-debug.apk" "../$APK_NAME"

echo "$APK_NAME 已生成，位置在项目根目录"

echo "Build completed!"
