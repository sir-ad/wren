import path from "node:path";
import { wgslTurbopackRule } from "@vgpu/wgsl/next";

// A static site: `next build` writes plain files to out/. The reactor shader lives in ../shaders (shared with the
// notch app), so Turbopack's root is the repository.
const basePath = process.env.SITE_BASE_PATH ?? "";

const nextConfig = {
  output: "export" as const,
  basePath,
  env: { NEXT_PUBLIC_BASE_PATH: basePath },
  images: { unoptimized: true },
  trailingSlash: true,
  turbopack: {
    root: path.join(__dirname, ".."),
    rules: {
      "*.wgsl": wgslTurbopackRule({ minify: true }),
    },
  },
};

export default nextConfig;
