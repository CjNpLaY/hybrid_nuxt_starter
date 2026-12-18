## 前置条件

1. 安装了 [docker desktop](https://docs.docker.com/desktop/setup/install/windows-install/)
2. 安装了 WSL，可通过[命令行](https://docs.microsoft.com/en-us/windows/wsl/install-win10)安装，也可通过 Microsoft Store 或 [WSL UI](https://wsl-ui.octasoft.co.uk/) 安装。linux 发行版建议选和你的服务器一样的版本。

## 开发环境准备

### 准备环境变量

国内通常需要代理（文末有可用的代理列表），才能正常拉取 docker 镜像，你可以用下面的命令设置环境变量 `DOCKER_IMAGE_PROXY` ：

```Shell
export DOCKER_IMAGE_PROXY=<host>
```

或者直接在根目录中创建 `.env` 文件，并在其中添加变量 `DOCKER_IMAGE_PROXY`。

## 实现容器内开发

### 使用 vscode 等支持 devcontainer 的 IDE 开发

待补充

### 使用 trae 等不支持 devcontainer 的 IDE 开发

你需要在 WSL 运行`./scripts/setup-dc.sh`，来初始化开发环境。该脚本，会为你创建 compose 容器组，并自动为宿主机端口（SSH/应用/数据库/nginx）分配当前空闲的端口，多份项目可并行开发。脚本运行成功后，请使用 IDE 的 ssh 连接到开发容器，连接地址以脚本结束时提示的为准（单份项目默认`localhost:2222`），密钥保存在 windows 的`~/.ssh/dev_container_key`。未来，每次开始开发前，要先在 docker desktop 中启动 compose 容器组，才能连接。

## 关于安卓端的开发

开始安卓端开发前，你需要做一些准备：

1. 生成开发版 apk 文件：`npm run apk:dev`，一个 app-dev.apk 将会生成在 windows 桌面上。
2. 手机开启无线调试，能够看到一个连接地址和一个配对地址
3. 将项目中的`scripts/setup-adb.ps1`脚本文件下载到 windows 上
4. 右键脚本，选择使用 powershell 运行，然后按提示操作。（首次使用时，脚本会下载一个文件夹到脚本所在目录）

使用脚本成功与手机配对，并安装应用后，准备工作就完成了。

接着开启应用，然后在电脑浏览器输入`chrome://inspect`，稍等片刻会看到手机设备，点击 inspect 即可开始安卓端的开发。

注：开发安卓端时，都要保持手机开启无线调试，并且在电脑上启动一次脚本`adb-setup.ps1`连接手机，否则应用会显示"网页无法打开"。

## 生产部署

### 移动端

生产 apk 分两种，按需选择：

1. 打包版（前端资源打进 apk，只有 API 请求发往服务器）：将`.env.prerender`中的`NUXT_PUBLIC_API_BASE_URL`替换为实际的服务器域名或公网 ip（需带协议），然后运行`npm run apk:prod-bundle`
2. 套壳版（WebView 直接加载线上站点）：运行`npm run apk:prod-wrapper -- https://www.example.com`，传入完整的服务器域名

### 网页端

待补充

## docker 镜像代理列表

目前国内可用的 Docker Hub 镜像代理（截至 2026 年 12 月，可用性会随时变化，建议多试几个）：

| 代理         | 地址                           | 说明                                                                               |
| ---------- | ---------------------------- | -------------------------------------------------------------------------------- |
| 1Panel     | `docker.1panel.live`         | 稳定，速度较快                                                                          |
| DaoCloud   | `docker.m.daocloud.io`       | 稳定，还提供 `gcr.m.daocloud.io`、`ghcr.m.daocloud.io`、`k8s-gcr.m.daocloud.io` 等其他仓库的代理 |
| 南京大学       | `docker.nju.edu.cn`          | 高校镜像，较稳定                                                                         |
| 中科大        | `docker.mirrors.ustc.edu.cn` | 时断时续                                                                             |
| 阿里云        | `<专属ID>.mirror.aliyuncs.com` | 需登录阿里云控制台，在「容器镜像服务 ACR → 镜像工具 → 镜像加速器」获取账号专属地址                                   |
| 腾讯云        | `mirror.ccs.tencentyun.com`  | 仅腾讯云内网服务器可用                                                                      |
| 轩辕镜像（免费节点） | `docker.xuanyuan.me`         | 不承诺速度与可用性，高峰期限流（100 次/小时），生产环境不建议依赖                                              |
| 毫秒镜像（免费）   | `docker.1ms.run`             | 基础服务永久免费，另有付费流量包                                                                 |

## 最佳实践

- 如果希望某段代码只在一端运行一次，尽量不要使用`import.meta.server`或`import.meta.client`来排除某一端，而使用`callOnce`，这样能确保总有一端会运行这段代码

```ts
// × 错误示例
if (import.meta.server) {
  // ...
}

// √ 正确示例
callOne(() => {
  // ...
});
```

- 所有 api 的响应数据类型如果是数据库文档，那么引用字段都需要加`?`，这是为了预防被引用的文档丢失，导致字段为空的情况。

```ts
// × 错误示例
export type Response = {
  creator: {
    ...
  }
}
// √ 正确示例
export type Response = {
  creator?: {
    ...
  };
};
```
