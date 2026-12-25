// Server configuration comes from the website environment only.
export default {
  poweredByHeader: false,
  async headers() {
    return [
      {
        source: "/motionswift/:path*",
        headers: [{ key: "Cache-Control", value: "public, max-age=31536000, immutable" }],
      },
    ];
  },
};
