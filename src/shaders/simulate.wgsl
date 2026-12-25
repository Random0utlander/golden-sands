struct Uniforms {
    view_proj: mat4x4<f32>,
    time: f32, width: f32, height: f32, dt: f32,
    attractor: vec4<f32>,
    attractor_b: vec4<f32>,
    tint: vec4<f32>,
    audio: vec4<f32>,
};
struct Particle {
    pos: vec4<f32>,   // xyz, remaining life
    vel: vec4<f32>,   // xyz, age
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> particles: array<Particle>;

const ATTRACT: f32 = 45.0;  // pull towards the cursor
const SWIRL: f32 = 14.0;    // 0 = pure attraction

fn rnd(n: u32) -> f32 {
    let s = n * 747796405u + 2891336453u;
    let w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return f32((w >> 22u) ^ w) / 4294967295.0;
}

// Swirling field that doesn't bunch up or thin out.
fn abc(p: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(sin(p.z) + cos(p.y), sin(p.x) + cos(p.z), sin(p.y) + cos(p.x));
}

fn respawn(i: u32) -> Particle {
    let seed = i * 8u + u32(u.time * 60.0) * 2654435761u;
    let w = i % 48u;   // grains are born in wisps
    let origin = vec3<f32>(
        rnd(w + 10u) * 44.0 - 22.0,
        rnd(w + 90u) * 18.0 - 9.0 + sin(u.time * 0.2 + f32(w)) * 2.0,
        -7.0 + rnd(w + 170u) * 12.0 - 6.0
    );
    let dir = normalize(vec3<f32>(rnd(seed), rnd(seed + 1u), rnd(seed + 2u)) - 0.5);
    let radius = pow(rnd(seed + 3u), 2.0) * 2.5;
    return Particle(
        vec4<f32>(origin + dir * radius, 4.0 + rnd(seed + 4u) * 14.0),
        vec4<f32>(0.0)
    );
}
fn gravity(p: vec3<f32>, a: vec4<f32>, spin: f32) -> vec3<f32> {
    let d = a.xyz - p;
    let dist = max(length(d), 0.001);
    let dir = d / dist;
    let axis = normalize(vec3<f32>(0.0, 0.5, 1.0));
    let inward = dir * ATTRACT / (1.0 + dist * 0.25) * smoothstep(0.0, 2.0, dist);
    let around = cross(axis, dir) * SWIRL * spin / (1.0 + dist * 0.4);
    return (inward + around) * a.w;
}

@compute @workgroup_size(256)
fn cs_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= arrayLength(&particles)) { return; }

    var g = particles[i];
    if (g.pos.w <= 0.0 || abs(g.pos.x) > 32.0) {
        g = respawn(i);
    }

    let dt = u.dt;
    let s = max(u.attractor.w, u.attractor_b.w);
    var p = g.pos.xyz;
    var v = g.vel.xyz;

    // Turbulence: heavier grains follow it more slowly.
    let t = u.time * 0.2;
    let flow = vec3<f32>(1.2, 0.0, 0.0)
        + abc(p * 0.25 + vec3<f32>(t)) * 1.1
        + abc(p * 0.8 - vec3<f32>(t * 1.7)) * 0.45;
    let drag = mix(0.6, 2.5, rnd(i + 77u)) * (1.0 - 0.8 * s);
    v += (flow - v) * (1.0 - exp(-drag * dt));

    // Cursor gravity.
    v += (gravity(p, u.attractor, 1.0) + gravity(p, u.attractor_b, -1.0)) * dt;
    v *= exp(-0.9 * s * dt);

    // The overall level speeds up the existing current.
    v.x += u.audio.w * 1.2 * dt;

    p += v * dt;

    particles[i] = Particle(
        vec4<f32>(p, g.pos.w - dt * (1.0 - 0.9 * s)),
        vec4<f32>(v, g.vel.w + dt)
    );
}