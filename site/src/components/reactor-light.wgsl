// The website's entry shader: Wren's light, from the same reactor() the notch app draws in Metal.
import { reactor } from "../../../shaders/reactor.wgsl";

struct Params {
  time: f32,
  level: f32,
  mode: f32,
  power: f32,
  color: vec3f,
  aspect: f32,
}
@group(0) @binding(0) var<uniform> params: Params;

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  var p = (uv - 0.5) * 2.0;
  p.y = -p.y;
  p.x = p.x * params.aspect;   // keep the light round on a non-square canvas
  return reactor(p, params.time, params.level, params.mode, params.power, params.color);
}
