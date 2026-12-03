"use client";

import { useEffect, useRef, useState, type CSSProperties } from "react";
import { Kbd } from "@astryxdesign/core/Kbd";
import { wren } from "../themes/wren/tokens.generated";
import { hexToRgb, startReactor, type ReactorHandle, type ReactorMode } from "./reactor-gpu";
import styles from "./Reactor.module.css";

const COLORS: Record<ReactorMode, string> = {
  idle: wren.ion,
  listening: wren.state.listening,
  thinking: wren.ion,
  speaking: wren.ion,
};
const LINES: Record<ReactorMode, string> = {
  idle: "Hold to talk to it",
  listening: "Listening…",
  thinking: "Thinking…",
  speaking: "“Standup in 7. Leo’s waiting on the import numbers.”",
};

/**
 * Wren's light, live. Hold the light (or the Option key) and it listens; let go and it thinks, then answers:
 * the same say, works, done the notch does. Without WebGPU it's a still CSS glow.
 */
export function Reactor() {
  const canvas = useRef<HTMLCanvasElement>(null);
  const handle = useRef<ReactorHandle | null>(null);
  const timers = useRef<number[]>([]);
  const voice = useRef<number | undefined>(undefined);
  const [mode, setMode] = useState<ReactorMode>("idle");
  const [live, setLive] = useState(false);

  useEffect(() => {
    const el = canvas.current;
    if (!el) return;
    let stopped = false;
    const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
    void startReactor(el, hexToRgb(wren.ion), reduce).then((h) => {
      if (stopped) return h?.stop();
      handle.current = h;
      setLive(h !== null);
    });
    return () => {
      stopped = true;
      handle.current?.stop();
      handle.current = null;
    };
  }, []);

  useEffect(() => {
    handle.current?.setMode(mode, hexToRgb(COLORS[mode]));
  }, [mode, live]);

  const clear = () => {
    timers.current.forEach((t) => clearTimeout(t));
    timers.current = [];
    if (voice.current) cancelAnimationFrame(voice.current);
    voice.current = undefined;
  };

  // A pretend voice: a level that rises and falls like speech, for as long as it's held or speaking.
  const speak = () => {
    const t0 = performance.now();
    const tick = () => {
      const t = (performance.now() - t0) / 1000;
      handle.current?.setLevel(0.35 + 0.3 * Math.sin(t * 9) * Math.sin(t * 2.3) + 0.15 * Math.sin(t * 23));
      voice.current = requestAnimationFrame(tick);
    };
    tick();
  };

  const press = () => {
    clear();
    setMode("listening");
    speak();
  };
  const release = () => {
    if (mode !== "listening") return;
    clear();
    handle.current?.setLevel(0);
    setMode("thinking");
    timers.current.push(window.setTimeout(() => { setMode("speaking"); speak(); }, 1400));
    timers.current.push(window.setTimeout(() => { clear(); handle.current?.setLevel(0); setMode("idle"); }, 5200));
  };

  useEffect(() => {
    const down = (e: KeyboardEvent) => { if (e.key === "Alt" && !e.repeat) press(); };
    const up = (e: KeyboardEvent) => { if (e.key === "Alt") release(); };
    addEventListener("keydown", down);
    addEventListener("keyup", up);
    return () => { removeEventListener("keydown", down); removeEventListener("keyup", up); };
  });

  useEffect(() => clear, []);

  return (
    <figure className={styles.figure} style={{ "--ion": wren.ion, "--listen": wren.state.listening } as CSSProperties}>
      <button
        type="button"
        className={styles.stage}
        data-live={live || undefined}
        data-mode={mode}
        aria-label="Wren's light. Hold to talk to it."
        onPointerDown={press}
        onPointerUp={release}
        onPointerLeave={release}
        onKeyDown={(e) => { if ((e.key === " " || e.key === "Enter") && !e.repeat) { e.preventDefault(); press(); } }}
        onKeyUp={(e) => { if (e.key === " " || e.key === "Enter") release(); }}
      >
        <span className={styles.fallback} aria-hidden="true" />
        <canvas ref={canvas} className={styles.canvas} aria-hidden="true" />
      </button>
      <figcaption className={styles.caption} aria-live="polite">
        {mode === "idle" ? (
          <>
            <Kbd keys="alt" /> <span>Hold the light or Option to talk to it</span>
          </>
        ) : (
          <span data-mode={mode}>{LINES[mode]}</span>
        )}
      </figcaption>
    </figure>
  );
}
