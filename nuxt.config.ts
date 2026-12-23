// https://nuxt.com/docs/api/configuration/nuxt-config
export default defineNuxtConfig({
  compatibilityDate: '2025-07-15',
  devtools: { enabled: true },
  modules: [
    "nuxt-mongoose",
  ],
  mongoose: {
    uri: "mongodb://mongo:27017/data",
  },
  runtimeConfig: {
    // 公共配置，前端后端都能访问的配置
    public: {
      // 后端 api 地址，在生成安卓端 apk 文件时，变量会被注入其中，无法更改。
      apiBaseUrl: "",
    },
  }
})
