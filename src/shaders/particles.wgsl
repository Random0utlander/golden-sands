
struct Uniforms {
    view_proj: mat4x4<f32>,
    time: f32,
    width: f32,
    height: f32,
    padding: f32,
};

@group(0) @binding(0)
var<uniform> u: Uniforms;


// Deterministic pseudo-random number.
fn hash(n: f32) -> f32 {
    return fract(sin(n * 127.1) * 43758.5453);
}


// Halton radical inverse.
fn radical_inverse(index: u32, base: u32) -> f32 {
    var i = index;
    var result = 0.0;
    var fraction = 1.0 / f32(base);

    loop {
        if (i == 0u) {
            break;
        }

        let digit = i % base;
        result += f32(digit) * fraction;

        i = i / base;
        fraction /= f32(base);
    }

    return result;
}


struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) local: vec2<f32>,
    @location(1) color: vec3<f32>,
    @location(2) alpha: f32,
    @location(3) view_depth: f32,
    @location(4) radius_px: f32,
    @location(5) blur_mix: f32,
};

const STREAM_COUNT: u32 = 3u;

struct Stream {
    p0: vec3<f32>,  // start
    p1: vec3<f32>,  // pulls the first half
    p2: vec3<f32>,  // pulls the second half
    p3: vec3<f32>,  // end
    width: f32,     // thickness
    speed: f32,     // trips along the curve per second
    twist: f32,     // turns around its own axis
    wave: f32,      // ripple size
    swirl: f32,     // corkscrew radius (0 = off)
};

// EDIT SHAPES HERE. x: left/right, y: down/up, z: far/near.
fn get_stream(i: u32) -> Stream {
    var streams = array<Stream, 3>(
        Stream(vec3(-20.0, -4.0, -6.0), vec3(-7.0, 6.0, -3.0),
               vec3(5.0, -6.0, -7.0), vec3(20.0, 3.0, -5.0),
               0.25, 0.030, 3.0, 0.2, 1.8),
        Stream(vec3(-20.0, 5.0, -10.0), vec3(-6.0, 1.0, -8.0),
               vec3(6.0, 8.0, -9.0), vec3(20.0, 6.0, -11.0),
               0.20, 0.022, 2.0, 0.1, 1.0),
        Stream(vec3(-20.0, -7.0, -5.0), vec3(-8.0, -3.0, -6.0),
               vec3(8.0, -8.0, -4.0), vec3(20.0, -4.0, -6.0),
               0.20, 0.038, 4.0, 0.1, 0.8),
    );
    return streams[i];
}

// Integer hash, returns 0..1.
fn rnd(n: u32) -> f32 {
    let s = n * 747796405u + 2891336453u;
    let w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return f32((w >> 22u) ^ w) / 4294967295.0;
}


@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32,
    @builtin(instance_index) instance_index: u32
) -> VertexOutput {

    let corners = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 1.0, -1.0),
        vec2<f32>( 1.0,  1.0),

        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 1.0,  1.0),
        vec2<f32>(-1.0,  1.0)
    );
    let id = f32(instance_index);
let i = instance_index + 1u;
let seed = instance_index * 8u;
let h1 = radical_inverse(i, 2u);
let h2 = radical_inverse(i, 3u);
let h3 = radical_inverse(i, 7u);

// SHAPE SETTINGS
let ARMS = 3u;
let HOLE = 2.0;     // radius of the dark centre
let SIZE = 17.0;    // outer radius
let TWIST = 2.6;    // how tightly the arms wind
let SPREAD = 1.3;   // arm width, in radians
let TILT = 0.43;    // higher = seen more from above

var population = 1u;
var depth_layer = 1u;
var end_fade = 1.0;
var grain_scale = 0.6;
var light = 0.5;
var world_position: vec3<f32>;

if (rnd(seed + 6u) < 0.125) {
    // Loose dust around the scene.
    population = 0u;
    depth_layer = 2u;
    grain_scale = 1.0;
    light = 1.0;
    world_position = vec3<f32>(
        (h1 - 0.5) * 40.0, (h2 - 0.5) * 20.0, -18.0 + h3 * 24.0
    );
} else {
    // Grains flow inwards, looping.
        // ONE VALUE PER ARM
    var arm_angle = array<f32, 3>(0.0, 1.6, 3.9);    // direction
    var arm_start = array<f32, 3>(HOLE, 3.5, 5.0);   // inner end
    var arm_end   = array<f32, 3>(17.0, 12.0, 20.0); // outer end
    var arm_twist = array<f32, 3>(2.6, 3.5, 1.8);    // winding
    var arm_light = array<f32, 3>(0.7, 0.5, 0.45);   // brightness
    let TURBULENCE = 0.7;                            // 0 = smooth

    let arm = min(u32(rnd(seed) * f32(ARMS)), ARMS - 1u);
    let t = fract(h1 - u.time * 0.025);
    let r = mix(arm_start[arm], arm_end[arm], pow(t, 1.4));

    let lane = min(u32(rnd(seed + 1u) * 24.0), 23u);
    let lane_offset = (rnd(lane + arm * 31u + 9000u) - 0.5) * SPREAD;
    let gauss = sqrt(-2.0 * log(max(rnd(seed + 2u), 0.0001)))
        * cos(rnd(seed + 3u) * 6.283);
    var jitter = gauss * 0.05;
    if (rnd(seed + 4u) > 0.85) {
        jitter = gauss * 0.6;
    }

    let angle = arm_angle[arm]
        + arm_twist[arm] * log(r / HOLE)
        + u.time * 0.12
        + lane_offset + jitter;

    var height = (rnd(seed + 5u) - 0.5) * (0.2 + r * 0.06)
        - 2.0 * exp(-(r - HOLE) * 0.6);
    var x = cos(angle) * r;
    var z = sin(angle) * r;

    // Turbulence: calm near the hole, rougher further out.
    let tt = u.time * 0.25;
    let strength = TURBULENCE * smoothstep(HOLE, HOLE + 5.0, r);
    let wx = sin(z * 0.55 + tt) + 0.5 * sin(z * 1.3 - x * 0.7 - tt * 1.7);
    let wz = cos(x * 0.5 - tt) + 0.5 * sin(x * 1.2 + z * 0.8 + tt * 1.4);
    x += wx * strength;
    z += wz * strength;
    height += sin(x * 0.9 + z * 0.7 + tt * 2.0) * strength * 0.4;

    world_position = vec3<f32>(
        x,
        height * cos(TILT) - z * sin(TILT),
        -7.0 + z * cos(TILT) + height * sin(TILT)
    );

    // Twinkling grains.
    let twinkle = pow(max(sin(u.time * 1.5 + rnd(seed + 7u) * 6.283), 0.0), 20.0);
    light = arm_light[arm] * (1.0 + 3.0 * twinkle);

    end_fade = smoothstep(0.0, 0.15, t) * (1.0 - smoothstep(0.75, 1.0, t));
}
    
    // ------------------------------------------------
    // 3. PERSPECTIVE PROJECTION
    // ------------------------------------------------

    var clip_position =
        u.view_proj * vec4<f32>(world_position, 1.0);

    // Keep particles facing the camera.
    // Particle size decreases with distance.
    let depth = max(clip_position.w, 0.5);

    

    let size_random = hash(id + 3.0);

    // Base size varies between grains.
    var size_multiplier = 1.0;

    // Ambient dust.
    if (population == 0u) {
        size_multiplier = 0.45;
    }

    // Main sand formations.
    else {
        size_multiplier = 0.75 + size_random * 0.8;
    }

    // Depth-specific particle sizes.
    if (depth_layer == 0u) {
        // Foreground grains.
        size_multiplier *= 0.85;
    }
    else if (depth_layer == 2u) {
        // Distant dust and grains.
        size_multiplier *= 0.55;
    }

    // Occasional larger grains in the main formations.
    let large_grain = hash(id + 44.0);

    if (population != 0u && large_grain > 0.985) {
        size_multiplier *= 1.8;
    }

    let particle_size =
        (0.55 + pow(size_random, 2.5) * 2.5)
        * size_multiplier
        * (9.0 / depth);

    
    let pixel_scale = u.height / 1080.0;
    let focus_distance = 16.0;

    let grain_radius = max(particle_size * grain_scale, 0.5) * pixel_scale;
    let blur_radius = min(abs(depth - focus_distance) / depth * 5.0, 10.0) * pixel_scale;
    let radius = max(grain_radius + blur_radius, 1.25);
    let coverage = pow(grain_radius / radius, 2.0);

    let corner = corners[vertex_index];
    let pixel_offset = corner * radius * vec2<f32>(2.0 / u.width, 2.0 / u.height);

    clip_position.x += pixel_offset.x * clip_position.w;
    clip_position.y += pixel_offset.y * clip_position.w;

    var out: VertexOutput;
    out.position = clip_position;
    out.local = corner;
    out.view_depth = depth;
    out.radius_px = radius;
    out.blur_mix = blur_radius / radius;

    // ------------------------------------------------
    // 4. GOLDEN PARTICLE APPEARANCE
    // ------------------------------------------------

    let variation = hash(id + 17.0);
    let sparkle = pow(hash(id + 91.0), 8.0);

    let gold = vec3<f32>(
        0.75 + variation * 0.25,
        0.40 + variation * 0.32,
        0.08 + variation * 0.16
    );

    
    // ------------------------------------------------
    // 4. ATMOSPHERIC DEPTH
    // ------------------------------------------------

    // Normalize camera distance.
    // Our particle volume is approximately 9-28 units away.
    let depth_factor = clamp(
        (depth - 8.0) / 22.0,
        0.0,
        1.0
    );

    // Foreground particles are brighter.
    let foreground_glow = mix(
        1.35,
        0.55,
        depth_factor
    );

    // Background particles shift towards darker amber.
    let deep_gold = vec3<f32>(
        0.48,
        0.22,
        0.045
    );

    let atmospheric_gold = mix(
        gold,
        deep_gold,
        depth_factor * 0.65
    );

    // Preserve occasional bright sparkles.
    let sparkle_strength = mix(
        1.7,
        0.65,
        depth_factor
    );

    

    var population_brightness = 1.0;
    var population_alpha = 1.0;

    // Ambient dust.
    if (population == 0u) {
        population_brightness = 0.38;
        population_alpha = 0.45;
    }
    // Main sand streams.
    else {
        population_brightness = 1.15;
        population_alpha = 1.0;
    }

    // Depth-specific appearance.
    if (depth_layer == 0u) {
        // Foreground grains.
        population_brightness *= 0.85;
        population_alpha *= 0.65;
    }
    else if (depth_layer == 2u) {
        // Distant grains are dimmer and more atmospheric.
        population_brightness *= 0.48;
        population_alpha *= 0.55;
    }

    // Rare bright sparkles.
    let sparkle_roll = hash(id + 203.0);

    var sparkle_boost = 1.0;

    if (population != 0u && sparkle_roll > 0.985) {
        sparkle_boost = 2.8;
    }

    out.color = atmospheric_gold
        * (0.8 + sparkle * sparkle_strength)
        * foreground_glow
        * population_brightness
        * sparkle_boost * coverage * light;

    out.alpha = mix(
        0.9,
        0.35,
        depth_factor
    ) * population_alpha * end_fade;

    return out;
}


struct ParticleFragmentOutput {
    @location(0) color: vec4<f32>,
    @location(1) depth: vec4<f32>,
};

@fragment
fn fs_main(in: VertexOutput) -> ParticleFragmentOutput {

    let distance = length(in.local);
    let feather = clamp(max(1.5 / in.radius_px, in.blur_mix * 0.7), 0.0, 1.0);
    let edge = 1.0 - smoothstep(1.0 - feather, 1.0, distance);
    let core = exp(-distance * distance * 12.0) * (1.0 - in.blur_mix);
    let color = in.color * (0.75 + core);
    let alpha = edge * in.alpha;

    var out: ParticleFragmentOutput;

    out.color = vec4<f32>(color, alpha);

    // Ignore nearly transparent particle edges.
    if (alpha < 0.01) {
        discard;
    }

    // Store camera-space depth.
    out.depth = vec4<f32>(
        in.view_depth,
        in.view_depth,
        in.view_depth,
        1.0
    );

    return out;
}