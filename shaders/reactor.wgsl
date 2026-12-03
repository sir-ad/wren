// reactor.wgsl — Wren's light: the reactor's core, its glow and the halo ring.
//
// One light, two renderers. The website draws this file with vgpu (WebGPU). The notch app draws the same math in
// Metal (`ReactorShader.msl` in app/macapp/Sources/Wren/ReactorLight.swift). Change both together; the function
// names, constants and order of operations match line for line.
//
// p      the pixel, -1…1 on both axes, y up, 0 at the centre
// t      seconds (frozen at 0 under Reduce Motion)
// level  the voice level, 0…1
// mode   0 idle · 1 listening · 2 thinking · 3 speaking · 4 done · 5 attention · 6 sleep
// power  0…1, the light igniting when it first appears (0.7 s)
// col    the accent, sRGB 0…1
// Returns premultiplied RGBA: transparent outside the light.
// `export` is vgpu's WGSL module syntax: the site imports this function from its own entry shader.

export fn reactor(p: vec2f, t: f32, level: f32, mode: f32, power: f32, col: vec3f) -> vec4f {
  let r = length(p);
  let a = atan2(p.y, p.x);
  let working = select(0.0, 1.0, mode >= 0.5 && mode < 3.5);   // listening, thinking, speaking
  let sleep = select(0.0, 1.0, mode > 5.5);
  let breathe = 0.5 + 0.5 * sin(t * 1.5708);                  // one breath every 4 s

  // The core: a disc lit from the top left, with faint bands that drift faster while Wren works.
  let core = smoothstep(0.44, 0.405, r);
  let h = p - vec2f(-0.12, 0.13);
  let hot = exp(-dot(h, h) * 14.0);
  let bands = 0.94 + 0.06 * sin(a * 3.0 + r * 16.0 - t * (0.6 + 1.4 * working));
  let coreCol = mix(col * bands, vec3f(1.0), clamp(hot, 0.0, 1.0) * 0.85);

  // The glow it emits: breathes at rest, swells with the voice, dims at night.
  let amt = (0.55 + 0.2 * breathe + 0.5 * level) * power * (1.0 - 0.6 * sleep);
  let glow = exp(-5.5 * max(r - 0.40, 0.0)) * smoothstep(1.0, 0.5, r) * amt;

  // The halo ring under the segmented ring: ripples with the voice, brighter while working.
  let rr = r - 0.72 - 0.035 * level * sin(a * 6.0 + t * 5.0);
  let halo = exp(-320.0 * rr * rr) * (0.18 + 0.42 * working) * power;

  let outer = (glow + halo) * (1.0 - core);
  let alpha = clamp(core + outer, 0.0, 1.0);
  let rgb = min(coreCol * core * (1.0 - 0.45 * sleep) + col * outer, vec3f(alpha));
  return vec4f(rgb, alpha);
}
