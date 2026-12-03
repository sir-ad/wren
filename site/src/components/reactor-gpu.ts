// Starts Wren's light on a canvas with vgpu. Returns a handle to steer it and a function to tear it down.
// Calm by design: it renders only while on screen, once under Reduce Motion, and never without WebGPU.
import { clock, effect, frame, frameLoop, init, surface } from "vgpu";
import type { FrameLoopHandle } from "vgpu";
import shader from "./reactor-light.wgsl";

export type ReactorMode = "idle" | "listening" | "thinking" | "speaking";
const MODES: Record<ReactorMode, number> = { idle: 0, listening: 1, thinking: 2, speaking: 3 };

export interface ReactorHandle {
  setMode(mode: ReactorMode, color: [number, number, number]): void;
  setLevel(level: number): void;
  stop(): void;
}

export function hexToRgb(hex: string): [number, number, number] {
  const n = parseInt(hex.replace("#", ""), 16);
  return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
}

/** Resolves to null when this browser can't draw it (no WebGPU); the page keeps its CSS fallback. */
export async function startReactor(canvas: HTMLCanvasElement, color: [number, number, number],
  reduceMotion: boolean): Promise<ReactorHandle | null> {
  if (!("gpu" in navigator)) return null;
  let gpu: Awaited<ReturnType<typeof init>>;
  try {
    gpu = await init();
  } catch {
    return null;
  }

  const out = surface(gpu, canvas, { dpr: [1, 2] });
  const aspect = () => out.size[0] / Math.max(1, out.size[1]);
  const light = effect(gpu, shader, {
    label: "reactor",
    set: { params: { time: 0, level: 0, mode: 0, power: reduceMotion ? 1 : 0, color, aspect: aspect() } },
  });

  const time = clock(gpu);
  let level = 0;
  let target = 0;
  let loop: FrameLoopHandle | undefined;
  let visible = true;
  const born = performance.now();

  const drawOnce = () => frame(gpu, (f) => f.pass(out, light));
  const run = () => {
    if (loop || reduceMotion || !visible) return;
    loop = frameLoop(gpu, (frame) => {
      level += (target - level) * 0.12;   // ease the voice level, like the notch's meter
      const age = (performance.now() - born) / 1000;
      light.set({ params: { time: time.time, level, power: Math.min(1, age / 0.7) } });
      frame.pass(out, light);
    });
  };
  const pause = () => { loop?.stop(); loop = undefined; };

  // onResize runs inside a frame, so a still light redraws on the next one.
  out.onResize(() => { light.set({ params: { aspect: aspect() } }); if (!loop) requestAnimationFrame(drawOnce); });
  const seen = new IntersectionObserver(([e]) => { visible = e.isIntersecting; if (visible) run(); else pause(); });
  seen.observe(canvas);

  if (reduceMotion) drawOnce(); else run();

  return {
    setMode(mode, c) {
      light.set({ params: { mode: MODES[mode], color: c } });
      if (!loop) drawOnce();
    },
    setLevel(l) { target = Math.max(0, Math.min(1, l)); },
    stop() { seen.disconnect(); pause(); gpu.dispose(); },
  };
}
