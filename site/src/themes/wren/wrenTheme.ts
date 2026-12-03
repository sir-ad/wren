// The Wren theme for Astryx: Neutral, re-tuned to the notch app. Colours come from DESIGN.md through
// src/themes/wren/tokens.generated.ts (bin/wren-design-tokens), so the site and the app share one source.
// Rebuild after changing it: `npm run theme`. The fonts load in src/app/layout.tsx.
import { defineTheme } from "@astryxdesign/core/theme";
import { themePalette } from "@astryxdesign/core/palette";
import { neutralTheme } from "@astryxdesign/theme-neutral";
import { wren } from "./tokens.generated";

export const wrenTheme = defineTheme({
  name: "wren",
  extends: neutralTheme,
  palette: themePalette({
    accent: wren.ion,
    neutral: "#8C867E",
    success: wren.mint,
    warning: wren.amber,
    danger: wren.coral,
    vibrancy: 40,
    recipe: "astryx-oklch-v2",
  }),
  typography: {
    body: {
      family: "Instrument Sans",
      fallbacks: "-apple-system, BlinkMacSystemFont, system-ui, sans-serif",
    },
    heading: {
      family: "Instrument Serif",
      fallbacks: "ui-serif, 'New York', Georgia, serif",
    },
    code: {
      family: "JetBrains Mono",
      fallbacks: "ui-monospace, SFMono-Regular, Menlo, monospace",
    },
  },
  radius: { base: 10, multiplier: 1 },
  tokens: {
    // The notch is black, and so is the page. Ink is the app's warm off-white.
    "--color-background-body": ["#FAF8F5", "#000000"],
    "--color-background-surface": ["#FFFFFF", "#0C0C0C"],
    "--color-text-primary": ["#141311", wren.ink.primary],
    "--color-text-secondary": ["#5E5A55", wren.ink.secondary],
    "--color-border": ["rgba(20, 19, 17, 0.12)", wren.line.strong],
    "--color-on-accent": ["#000000", "#000000"],
  },
});
