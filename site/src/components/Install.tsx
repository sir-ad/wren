"use client";

import { useState } from "react";
import { CodeBlock } from "@astryxdesign/core/CodeBlock";
import { SegmentedControl, SegmentedControlItem } from "@astryxdesign/core/SegmentedControl";
import styles from "./Install.module.css";

const WAYS = {
  terminal: {
    label: "Terminal",
    language: "bash",
    code: "git clone https://github.com/sir-ad/wren.git\ncd wren && ./install",
  },
  agent: {
    label: "Ask your agent",
    language: "plaintext",
    code: "Set up Wren on this Mac: clone github.com/sir-ad/wren, run ./install,\nand tell me anything it says is missing.",
  },
} as const;

type Way = keyof typeof WAYS;

/** Two ways in, like a prompt: paste it into a terminal, or hand it to your coding agent. */
export function Install() {
  const [way, setWay] = useState<Way>("terminal");
  const w = WAYS[way];
  return (
    <div className={styles.install}>
      <SegmentedControl label="How to install" value={way} onChange={(v) => setWay(v as Way)} size="sm">
        {(Object.keys(WAYS) as Way[]).map((k) => (
          <SegmentedControlItem key={k} value={k} label={WAYS[k].label} />
        ))}
      </SegmentedControl>
      <CodeBlock code={w.code} language={w.language} hasLanguageLabel={false} isWrapped />
    </div>
  );
}
