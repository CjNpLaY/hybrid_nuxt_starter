import type { CapacitorConfig } from "@capacitor/cli";

// 由 scripts/build-apk.sh 按构建变体注入环境变量：
// - CAP_BUNDLE=1：bundle 生产版，不设置 server，WebView 加载打包进 apk 的 dist 静态资源
// - CAP_SERVER_URL：webview 直接加载的服务器地址（dev 版为开发服务器，wrapper 版为线上域名）
// 两者都未设置时默认指向开发服务器，保证手动执行 npm run capsync 时行为不变
const serverUrl = process.env.CAP_SERVER_URL?.trim() || "http://localhost:3000";
const isBundle = process.env.CAP_BUNDLE === "1";

const config: CapacitorConfig = {
  appId: "com.myblogger.app",
  appName: "myblogger",
  webDir: "dist",
  // bundle 版不设置 server；dev/wrapper 版 WebView 直接加载 serverUrl
  ...(isBundle ? {} : { server: { url: serverUrl, cleartext: true } }),
};

export default config;
