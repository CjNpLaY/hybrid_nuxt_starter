// https://nuxt.com/docs/api/configuration/nuxt-config
export default defineNuxtConfig({
  compatibilityDate: '2025-07-15',
  devtools: { enabled: true },
  modules: [
    "nuxt-mongoose",
  ],
  mongoose: {
    uri: "mongodb://mongo:27017/my-blogger",
  },
})
