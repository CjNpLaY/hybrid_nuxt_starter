export default defineNuxtPlugin({
  name: "api",
  setup: () => {
    const {
      public: { apiBaseUrl },
    } = useRuntimeConfig();

    const api = $fetch.create({
      baseURL: apiBaseUrl,
      onRequest({ options }) {
        options.headers.set(
          "x-is-server-side-req",
          import.meta.server ? "true" : "false",
        );

        // SSR 时把浏览器 cookie 转发给后端 API（浏览器端会自动带 cookie，无需手动设置）
        if (import.meta.server) {
          const { cookie } = useRequestHeaders(["cookie"]);
          if (cookie) options.headers.set("Cookie", cookie);
        }
      },
    });

    return {
      provide: {
        api,
      },
    };
  },
});
