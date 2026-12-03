import type { Metadata, Viewport } from "next";
import type { ReactNode } from "react";
import { Providers } from "./providers";
import "./globals.css";

const base = process.env.NEXT_PUBLIC_BASE_PATH ?? "";
// The share image needs an absolute URL, so it's only set once the site has a home (SITE_URL at build time).
const site = process.env.SITE_URL;

export const metadata: Metadata = {
  title: "Wren · Just say it",
  description:
    "A voice in your Mac's notch. Hold a key, ask out loud, and hear the answer. Speech stays on your Mac; Wren thinks with Claude Code and never acts without you.",
  ...(site ? { metadataBase: new URL(site) } : {}),
  openGraph: {
    title: "Wren · Just say it",
    description: "Your work, one key away.",
    ...(site ? { images: [`${base}/images/trailer.jpg`] } : {}),
  },
};

export const viewport: Viewport = { themeColor: "#000000", colorScheme: "dark" };

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <head>
        <link rel="preconnect" href="https://fonts.googleapis.com" />
        <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="" />
        <link
          rel="stylesheet"
          href="https://fonts.googleapis.com/css2?family=Instrument+Sans:wght@400;500;600;700&family=Instrument+Serif:ital@0;1&family=JetBrains+Mono:wght@400;500&display=swap"
        />
      </head>
      <body>
        <Providers>{children}</Providers>
      </body>
    </html>
  );
}
