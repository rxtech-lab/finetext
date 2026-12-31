// Server configuration comes from the website environment only.
export default {
  poweredByHeader: false,
  // The playground was replaced by the rewrite field on the landing page.
  async redirects() {
    return [{ source: "/:locale(en|zh-CN|zh-TW|zh-HK)/playground", destination: "/:locale", permanent: true }];
  },
  async headers() {
    return [
      {
        source: "/motionswift/:path*",
        headers: [{ key: "Cache-Control", value: "public, max-age=31536000, immutable" }],
      },
    ];
  },
};
